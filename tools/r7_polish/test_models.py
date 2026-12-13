"""Model selection, resource integrity and template regression checks."""
import hashlib
from pathlib import Path

import pytest

from tools.r7_polish import models
from tools.r7_polish.engine import TechnicalQwen
from tools.r7_polish.test_engine import LocalReplies


def test_selection(monkeypatch, tmp_path):
    folder = tmp_path / "qwen"
    monkeypatch.delenv("FZ3B_POLISH_MODEL", raising=False)
    assert TechnicalQwen(folder).legacy
    (tmp_path / "polish-model").mkdir()
    default = TechnicalQwen(folder)
    assert not default.legacy
    assert default.model_path == tmp_path / "polish-model" / models.NEW_FILE
    monkeypatch.setenv("FZ3B_POLISH_MODEL", "legacy")
    legacy = TechnicalQwen(folder)
    assert legacy.legacy and legacy.model_path == folder / models.MODEL
    with pytest.raises(ValueError, match="FZ3B_POLISH_MODEL"):
        TechnicalQwen(folder, "unknown").start()


def test_bad_assets_rejected_before_process_start(monkeypatch, tmp_path):
    folder = tmp_path / "qwen"
    folder.mkdir()
    model = TechnicalQwen(folder, "dictation")
    manifest = folder / "manifest.json"
    manifest.write_bytes(b'{"runtime":{}}')
    with pytest.raises(ValueError, match="manifest.json"):
        model.start()
    monkeypatch.setattr(models, "MANIFEST_SHA", hashlib.sha256(manifest.read_bytes()).hexdigest())
    with pytest.raises(ValueError, match="缺少"):
        model.start()
    model.assets.mkdir()
    model.model_path.write_bytes(b"wrong")
    with pytest.raises(ValueError, match="校验失败"):
        model.start()
    monkeypatch.setattr(models, "NEW_SHA", hashlib.sha256(b"wrong").hexdigest())
    (model.assets / "system_prompt.txt").write_bytes(b"wrong")
    with pytest.raises(ValueError, match="system_prompt.txt"):
        model.start()
    assert model.process is None


def test_no_thinking_prefix(monkeypatch):
    monkeypatch.setenv("FZ3B_POLISH_MODEL", "dictation")

    class Template(LocalReplies):
        def request(self, path, data=None, timeout=20):
            if path == "/apply-template":
                assert data["chat_template_kwargs"]["enable_thinking"] is False
                assert data["messages"][0]["content"] == self.prompt
                prompt = super().request(path, data)["prompt"]
                return {"prompt": prompt + "<|im_start|>assistant\n<think>\n"}
            if path == "/tokenize":
                assert data["content"] == "测试<|im_start|>assistant\n<think>\n\n</think>\n\n"
            return super().request(path, data, timeout)

    engine = Template()
    engine.prompt = "系统"
    assert engine.polish("测试")[0] == "测试"
