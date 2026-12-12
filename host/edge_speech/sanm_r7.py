"""Persistent R7 SenseVoice sessions over the existing pinned SSH connection."""
from contextlib import ExitStack
from dataclasses import dataclass
import json
import struct
import sys
from threading import Lock, Timer
from time import perf_counter_ns

from .r7_transport import SAMPLE_RATE

REPAIRED_DEVICE_ID = bytes.fromhex("3417ed0431c2fb2c95d9cd0d")[::-1].hex()
MAX_PCM_BYTES = 168_000 * 2
MAX_REPLY = 64 * 1024
WD = "/run/fzspeech-sanm"
SETUP = f"cd {WD} && export LD_LIBRARY_PATH=./lib"
RUN = "exec ./sensevoice_sanm_r7_serve"
# Only the revision with the V-row scheduling repair passed full-board replay.
SELECT_DEVICE = ('device_id=$(cat .r7-device-id) && '
                 f'test "$device_id" = "{REPAIRED_DEVICE_ID}"')
COMMANDS = {
    "r7-pl": (f'{SETUP} && {SELECT_DEVICE} && {RUN} pl - tokens.txt - package 70 4 1 --device-id "$device_id" '
              "--pl-ctc --tail-threads 2 --bound-norm"),
    "r7-cpu": f"{SETUP} && {RUN} cpu model.int8.onnx tokens.txt - package 0 4 1",
}


@dataclass(frozen=True)
class Reply:
    text: str
    samples: int
    elapsed_ms: float
    board: dict


def pcm_requests(segments):
    """Bound the 192-row hardware tensor. Preserve every PCM sample in order."""
    for segment in segments:
        capture = bytearray()
        for block in segment:
            if len(block) % 2:
                raise ValueError("PCM 样本不完整")
            at = 0
            while at < len(block):
                count = min(MAX_PCM_BYTES - len(capture), len(block) - at)
                capture.extend(block[at:at + count])
                at += count
                if len(capture) == MAX_PCM_BYTES:
                    yield bytes(capture)
                    capture.clear()
        if capture:
            yield bytes(capture)


def framed_pcm(pcm):
    riff = struct.pack("<4sI4s4sIHHIIHH4sI", b"RIFF", len(pcm) + 36, b"WAVE",
                       b"fmt ", 16, 1, 1, SAMPLE_RATE, SAMPLE_RATE * 2, 2, 16, b"data", len(pcm))
    return struct.pack("<I", len(pcm) + len(riff)) + riff + pcm


def receive(channel, stream, name):
    line = stream.readline(MAX_REPLY + 1)
    if not line:
        message = channel.recv_stderr(4096).decode(errors="replace").strip() if channel.recv_stderr_ready() else ""
        raise ConnectionError(message or f"FZ3B 在 {name} 前关闭了 R7 会话")
    if len(line) > MAX_REPLY or not line.endswith(b"\n"):
        raise ConnectionError("R7 返回了不完整的消息")
    try:
        value = json.loads(line)
    except (ValueError, UnicodeError) as exc:
        raise ConnectionError("R7 返回了无法解析的消息") from exc
    if not isinstance(value, dict) or value.get("event") != name:
        raise ConnectionError(f"R7 会话缺少 {name} 回执")
    return value


class R7Session:
    def __init__(self, ssh, engine, usage=False):
        self.ssh = ssh
        self.engine = engine
        self.backend = "r7-cpu" if engine == "r7-cpu-fast" else engine
        self.usage = usage
        self.sequence = 0

    def __enter__(self):
        command = COMMANDS[self.backend]
        self.channel = self.ssh.open_session(timeout=8)
        try:
            self.channel.settimeout(40)
            mark = perf_counter_ns()
            # Busy waiting is opt-in on A53. PL always allows the PS workers to sleep.
            wait_policy = "" if self.engine == "r7-cpu-fast" else " --no-spin"
            self.channel.exec_command(command + " --serve-wav" + wait_policy +
                                      (" --request-usage" if self.usage else ""))
            self.stream = self.channel.makefile("rb")
            hello = receive(self.channel, self.stream, "ready")
            self.ready_ms = (perf_counter_ns() - mark) / 1e6
            if (hello.get("serve_wav") != 1 or hello.get("backend") != self.backend[3:] or
                    ("no_spin" in hello and hello["no_spin"] != int(bool(wait_policy)))):
                raise ConnectionError("FZ3B 上的 R7 服务版本或推理模式不匹配")
        except BaseException:
            self.channel.close()
            raise
        return self

    def __exit__(self, exc_type, exc, trace):
        try:
            if exc_type is None and not self.channel.closed:
                self.channel.shutdown_write()
                if self.stream.read(1) or self.channel.recv_exit_status() != 0:
                    raise ConnectionError("R7 会话未正常结束")
        finally:
            self.channel.close()

    def request(self, pcm):
        if not pcm or len(pcm) % 2 or len(pcm) > MAX_PCM_BYTES:
            raise ValueError("R7 请求必须含有完整 PCM 样本，且长度不能超过 10.5 秒")
        self.sequence += 1
        mark = perf_counter_ns()
        self.channel.sendall(framed_pcm(pcm))
        reply = receive(self.channel, self.stream, "result")
        elapsed = (perf_counter_ns() - mark) / 1e6
        result = reply.get("result")
        layers = 70 if self.engine == "r7-pl" else 0
        if (reply.get("request") != self.sequence or reply.get("samples") != len(pcm) // 2 or
                reply.get("offloaded_layers") != layers or reply.get("backend") != self.backend[3:] or
                not isinstance(result, dict) or not isinstance(result.get("text"), str)):
            raise ConnectionError("R7 回执中的序号、音频长度或推理路径不匹配")
        if layers and (not isinstance(reply.get("pl_ctc"), dict) or reply["pl_ctc"].get("status") != 12 or
                       reply["pl_ctc"].get("result") != 0):
            raise ConnectionError("R7 词表作业没有正常完成")
        return Reply(result["text"], len(pcm) // 2, elapsed, reply)


def transcribe_r7(session, segments, partial=None, ready=None):
    texts = []
    samples = 0
    if ready:
        ready()
    for pcm in pcm_requests(segments):
        reply = session.request(pcm)
        samples += reply.samples
        if reply.text:
            texts.append(reply.text)
            if partial:
                partial("\n".join(texts))
    return "\n".join(texts), samples


class R7Connection:
    """Reuse one checked session across files and recordings in the same window."""
    def __init__(self, connector, idle_seconds=60):
        self.connector = connector
        self.lock = Lock()
        self.idle_seconds = idle_seconds
        self.timer = None
        self.stack = ExitStack()
        self.identity = None
        self.session = None

    def _cancel_expiry(self):
        if self.timer:
            self.timer.cancel()
            self.timer = None

    def _detach(self):
        self._cancel_expiry()
        old = self.stack
        self.stack = ExitStack()
        self.identity = self.session = None
        return old

    def close(self):
        with self.lock:
            self._detach().close()

    def _expire(self, timer):
        with self.lock:
            if self.timer is timer:
                try:
                    self._detach().close()
                except (OSError, EOFError):
                    pass

    def _set_expiry(self):
        timer = Timer(self.idle_seconds, lambda: self._expire(timer))
        timer.daemon = True
        self.timer = timer
        timer.start()

    def prepare(self, host, username, password, pin, engine):
        """Open and validate the selected engine without submitting artificial PCM."""
        self.run(host, username, password, pin, engine, ())

    def run(self, host, username, password, pin, engine, segments, partial=None, ready=None):
        with self.lock:
            self._cancel_expiry()
            identity = (host, username, password, pin, engine)
            if self.identity != identity or self.session.channel.closed:
                self._detach().close()
                with ExitStack() as pending:
                    link = pending.enter_context(self.connector(host, username, password, pin))
                    session = pending.enter_context(R7Session(link, engine))
                    self.stack = pending.pop_all()
                    self.identity = identity
                    self.session = session
            try:
                result = transcribe_r7(self.session, segments, partial, ready)
            except BaseException:
                self._detach().__exit__(*sys.exc_info())
                raise
            self._set_expiry()
            return result
