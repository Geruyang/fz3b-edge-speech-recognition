"""Pinned R7 inference assets. Never install over the 0.5B rollback model."""
import hashlib
import json
import os
import secrets
import socket
import subprocess
from time import monotonic
from urllib.error import URLError
from urllib.request import HTTPRedirectHandler, ProxyHandler, build_opener

from host.edge_speech.local_qwen import MODEL, MODEL_SHA, Qwen


NEW_FILE = "qwen3-1.7b-lora-v2_1-dpo-q6_k.gguf"
NEW_SHA = "b9cfc99f576437a231fb7c7b35821b1a6d3b5d9d90188db542a323c15bc4cd7f"
PROMPT_SHA = "8ee9ddc2469227f1981f1a34ada77520249febefdb3203f05e399c39ac898f0e"
MANIFEST_SHA = "2838987da4c15897198e7b4031c1ad55af5e5f63d7aacc6786aae9f3c3bd1b61"
LEGACY_PROMPT = ("整理中文语音转写，添加必要的标点，删除口吃、无意义的语气词，纠正明确的同音错字。"
                 "不改写，不翻译，不回答，不解释。保留原意、专名、数字、否定词和符号。只输出整理后的原文。")


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


class LocalModel(Qwen):
    def __init__(self, folder, model=None):
        super().__init__(folder)
        self.opener = build_opener(ProxyHandler({}), NoRedirect())
        default = "dictation" if (folder.parent / "polish-model").is_dir() else "legacy"
        self.model = model or os.environ.get("FZ3B_POLISH_MODEL", default)
        self.legacy = self.model == "legacy"
        self.label = "Qwen2.5-0.5B" if self.legacy else "Qwen3-1.7B DPO"
        self.assets = folder if self.legacy else folder.parent / "polish-model"
        self.model_path = self.assets / (MODEL if self.legacy else NEW_FILE)
        self.prompt = LEGACY_PROMPT if self.legacy else ""

    def verified_file(self, root, name, digest):
        path = root / name
        if root.resolve() not in path.resolve().parents or not path.is_file():
            raise ValueError(f"缺少本地整理资源或目录无效 · {path}")
        with path.open("rb") as stream:
            checksum = hashlib.file_digest(stream, "sha256").hexdigest()
        if checksum != digest:
            raise ValueError(f"整理资源校验失败 · {name}")
        if self.cancel.is_set():
            raise RuntimeError("已取消整理")
        return path

    def validate(self):
        if self.model not in ("dictation", "legacy"):
            raise ValueError("FZ3B_POLISH_MODEL 只能设为 dictation 或 legacy")
        manifest = self.verified_file(self.folder, "manifest.json", MANIFEST_SHA)
        runtime = json.loads(manifest.read_bytes())["runtime"]
        for name, digest in runtime.items():
            self.verified_file(self.folder, name, digest)
        self.verified_file(self.assets, self.model_path.name, MODEL_SHA if self.legacy else NEW_SHA)
        if not self.legacy:
            prompt = self.verified_file(self.assets, "system_prompt.txt", PROMPT_SHA)
            self.prompt = prompt.read_text(encoding="utf-8-sig").strip()

    def start(self):
        if self.process is not None and self.process.poll() is None:
            return
        self.validate()
        with socket.socket() as reservation:
            reservation.bind(("127.0.0.1", 0))
            port = reservation.getsockname()[1]
        self.key = secrets.token_hex(24)
        self.base = f"http://127.0.0.1:{port}"
        args = [
            str(self.folder / "runtime/llama-server.exe"), "-m", str(self.model_path),
            "--host", "127.0.0.1", "--port", str(port), "--api-key", self.key,
            "-c", "2048", "-np", "1", "-t", str(min(8, os.cpu_count() or 4)),
            "--jinja", "--no-webui", "--no-context-shift",
        ]
        if not self.legacy:
            args.extend(["--chat-template-kwargs", '{"enable_thinking":false}'])
        self.process = subprocess.Popen(
            args, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        limit = monotonic() + 30
        while monotonic() < limit and self.process.poll() is None and not self.cancel.is_set():
            try:
                if self.request("/health", timeout=1)["status"] == "ok":
                    return
            except (URLError, TimeoutError):
                pass
            self.cancel.wait(.2)
        # close() sets the cancellation flag. Preserve the actual failure reason.
        if self.process.poll() is None:
            self.process.terminate()
        raise RuntimeError("已取消整理" if self.cancel.is_set() else f"{self.label} 启动未完成")
