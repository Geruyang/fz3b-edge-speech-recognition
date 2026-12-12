import io
from contextlib import contextmanager
import json
import struct
import wave

import pytest

from host.edge_speech.sanm_r7 import MAX_PCM_BYTES, R7Connection, R7Session, framed_pcm, pcm_requests


def ready(backend="cpu"):
    return {"event": "ready", "backend": backend, "serve_wav": 1}


def result(request, *, samples=8, backend="cpu"):
    return {"event": "result", "request": request, "samples": samples, "backend": backend,
            "offloaded_layers": 70 if backend == "pl" else 0, "result": {"text": "今天是 Tuesday"}}


class Channel:
    def __init__(self, events):
        self.out = io.BytesIO(b"".join((json.dumps(e).encode("ascii") + b"\n") for e in events))
        self.sent = []
        self.command = None
        self.closed = self.fin = False

    def open_session(self, timeout):
        return self

    def settimeout(self, timeout):
        self.timeout = timeout

    def exec_command(self, command):
        assert self.command is None
        self.command = command

    def makefile(self, mode):
        return self.out

    def sendall(self, data):
        self.sent.append(data)

    def shutdown_write(self):
        self.fin = True

    def recv_exit_status(self):
        return 0

    def close(self):
        self.closed = True


def test_r7_pcm_bound_preserves_samples_across_boundaries():
    a = b"\x01\x00" * (MAX_PCM_BYTES // 2 + 2)
    b = b"\x03\x00" * 9
    packets = list(pcm_requests([[a[:18], a[18:], b], [], [b]]))
    assert b"".join(packets) == a + b + b
    assert [len(x) for x in packets] == [MAX_PCM_BYTES, 22, 18]
    encoded = framed_pcm(packets[1])
    assert struct.unpack("<I", encoded[:4])[0] == len(encoded[4:])
    with wave.open(io.BytesIO(encoded[4:])) as source:
        assert source.getnframes() == 11 and source.getframerate() == 16000
        assert source.readframes(11) == packets[1]


def test_warmup_has_no_audio_and_reuses_connection():
    server = Channel([ready(), result(1)])
    connections = []
    @contextmanager
    def connector(*args):
        connections.append(True)
        yield server
    pool = R7Connection(connector)
    try:
        pool.prepare("host", "user", "", "pin", "r7-cpu")
        assert not server.sent
        assert pool.run("host", "user", "", "pin", "r7-cpu", [[bytes(16)]])[1] == 8
        assert connections == [True] and len(server.sent) == 1
    finally:
        pool.close()


def test_pin_is_mandatory_and_verified():
    from host.edge_speech.r7_transport import verify_host
    from types import SimpleNamespace
    import base64
    import hashlib
    key = SimpleNamespace(asbytes=lambda:b"sample")
    pin = "SHA256:" + base64.b64encode(hashlib.sha256(b"sample").digest()).decode().rstrip("=")
    verify_host(key, pin)
    for invalid in ("", "SHA256:" + "a"*43):
        with pytest.raises(ConnectionError):
            verify_host(key, invalid)


def test_r7_reuses_one_cpu_process_and_checks_shutdown():
    server = Channel([ready(), result(1), result(2)])
    with R7Session(server, "r7-cpu") as session:
        assert session.request(bytes(16)).text.endswith("Tuesday")
        assert session.request(bytes(16)).samples == 8
    assert server.closed and server.fin and len(server.sent) == 2
    assert "package 0 4 1" in server.command and "--serve-wav" in server.command
    assert "--no-spin" in server.command


def test_latency_policy_is_opt_in_and_confirmed():
    server = Channel([dict(ready(), no_spin=0), result(1)])
    with R7Session(server, "r7-cpu-fast") as session:
        assert session.request(bytes(16)).samples == 8
    assert "--no-spin" not in server.command
    with pytest.raises(ConnectionError):
        with R7Session(Channel([dict(ready(), no_spin=0)]), "r7-pl"):
            pass


def test_pl_requires_repaired_hardware_and_sleeping_workers():
    server = Channel([dict(ready("pl"), no_spin=1)])
    with R7Session(server, "r7-pl"):
        pass
    assert "0dcdd9952cfbc23104ed1734" in server.command
    assert "package 70 4 1" in server.command and "--tail-threads 2" in server.command
    assert "--no-spin" in server.command


@pytest.mark.parametrize("bad", [result(2), result(1, samples=7), result(1, backend="pl")])
def test_r7_refuses_unmatched_result(bad):
    server = Channel([ready(), bad])
    with pytest.raises(ConnectionError, match="不匹配"), R7Session(server, "r7-cpu") as session:
        session.request(bytes(16))
    assert server.closed


def test_r7_fpga_requires_successful_ctc():
    server = Channel([ready("pl"), result(1, backend="pl")])
    with pytest.raises(ConnectionError, match="词表"), R7Session(server, "r7-pl") as session:
        session.request(bytes(16))
    assert server.closed


def test_r7_model_is_kept_across_files_and_expired_safely():
    server = Channel([ready(), result(1), result(2)])
    starts = []

    @contextmanager
    def link(*fields):
        starts.append(fields)
        yield server

    pool = R7Connection(link)
    try:
        assert pool.run("board", "user", "pw", "pin", "r7-cpu", [[bytes(16)]])[1] == 8
        old = pool.timer
        assert pool.run("board", "user", "pw", "pin", "r7-cpu", [[bytes(16)]])[1] == 8
        pool._expire(old)
        assert not server.closed
        pool._expire(pool.timer)
        assert len(starts) == 1 and server.closed and server.fin
    finally:
        pool.close()
