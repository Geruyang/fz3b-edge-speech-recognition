"""Offscreen checks for the paired trial window. No board, audio capture or model server."""
from time import monotonic, sleep

import pytest

pytest.importorskip("PySide6")
from PySide6.QtCore import QSettings
from PySide6.QtWidgets import QApplication

from host.edge_speech import desktop
from tools.r7_polish.engine import TechnicalQwen
from host.edge_speech.desktop import Desktop as PolishDesktop


@pytest.fixture
def window(tmp_path, monkeypatch):
    monkeypatch.setenv("QT_QPA_PLATFORM", "offscreen")
    app = QApplication.instance() or QApplication([])
    settings = QSettings(str(tmp_path/"test.ini"), QSettings.IniFormat)
    monkeypatch.setattr(desktop, "QSettings", lambda *args: settings)
    (tmp_path/"manifest.json").touch()
    w = PolishDesktop(archive=tmp_path, qwen_folder=tmp_path)
    w.retry.stop()
    w.text_path = tmp_path/"record.txt"
    try:
        yield w
    finally:
        w.close()
        app.processEvents()


def wait_for_result(window):
    end = monotonic() + 5
    while window.polishing:
        assert monotonic() < end, window.status.text()
        QApplication.processEvents()
        sleep(.005)


def test_auto_polish_preserves_original_and_explains_retry(window, monkeypatch):
    draft = "模型输出token。"
    stats = dict(total_s=.1, rules=1, changed=0, unchanged=1, rejected=0, reasons={})
    monkeypatch.setattr(window.qwen, "polish", lambda text: (draft, stats))
    window.finish_result("模型输出。\nTalker.", 16000)
    wait_for_result(window)
    assert window.text.toPlainText() == draft and window.polish_button.text() == "整理"
    assert window.copy.text() == "复制结果"
    assert window.text_path.read_text(encoding="utf-8") == "模型输出。\nTalker.\n"
    saved = window.text_path.with_suffix(".整理.txt")
    assert saved.read_text(encoding="utf-8") == draft + "\n"
    assert window.compare.isEnabled() and window.polished_text == draft
    assert "第 1 次" in window.status.text()
    assert "规则" in window.status.text() and "未改" in window.status.text()
    assert isinstance(window.qwen, TechnicalQwen)

    blocked = dict(total_s=.2, rules=0, changed=0, unchanged=0, rejected=1, reasons={"数字变化": 1})
    monkeypatch.setattr(window.qwen, "polish", lambda text: (text, blocked))
    window.polish_button.click()
    wait_for_result(window)
    assert window.compare.isEnabled() and window.polished_text == draft
    assert window.text.toPlainText() == draft and "第 2 次" in window.status.text()
    assert saved.read_text(encoding="utf-8") == draft + "\n"
    assert "数字变化" in window.status.text() and "另存" not in window.status.text()


def test_repeat_uses_last_successful_pass_and_resets(window, monkeypatch):
    window.auto_polish.setChecked(False)
    inputs = []
    def polish(source):
        inputs.append(source)
        if len(inputs) == 2:
            raise RuntimeError("模拟失败")
        return source + "改", dict(total_s=.2, rules=0, changed=1, unchanged=0, rejected=0, reasons={})
    monkeypatch.setattr(window.qwen, "polish", polish)
    window.finish_result("原文", 16000)
    for expected in ("原文改", "原文改", "原文改改"):
        window.polish_button.click()
        wait_for_result(window)
        assert window.text.toPlainText() == expected
        assert window.final_text == "原文" and window.polish_button.text() == "整理"
    assert inputs == ["原文", "原文改", "原文改"]
    assert window.text_path.with_suffix(".整理.txt").read_text(encoding="utf8") == "原文改改\n"
    window.text_path = window.text_path.with_name("next.txt")
    window.finish_result("新录音", 16000)
    window.polish_button.click()
    wait_for_result(window)
    assert inputs[-1] == "新录音" and "第 1 次" in window.status.text()


def test_write_failure_does_not_claim_success(window):
    window.auto_polish.setChecked(False)
    window.finish_result("今天开会", 16000)
    window.text_path.with_suffix(".整理.txt").mkdir()
    window.polished.emit("今天开会。", dict(total_s=.1, rules=0, changed=1, unchanged=0,
                                         rejected=0, reasons={}))
    assert window.compare.isEnabled()
    assert window.status.property("error") and "另存" not in window.status.text()


def test_review_even_when_nothing_accepted(window, monkeypatch):
    from PySide6.QtWidgets import QDialog, QTextEdit, QPushButton
    source = "不要改为 50 ms。"
    stats = dict(total_s=.2, rules=0, changed=0, unchanged=0, partial=0, rejected=1,
                 reasons={"原文保护": 1}, suggestion="改为 10 ms。")
    monkeypatch.setattr(window.qwen, "polish", lambda text: (text, stats))
    window.finish_result(source, 16000)
    wait_for_result(window)
    assert not window.compare.isEnabled() and window.review.isEnabled()
    assert not window.text_path.with_suffix(".整理.txt").exists()
    assert window.review.text() in window.status.text()
    def inspect(dialog):
        editor, = [f for f in dialog.findChildren(QTextEdit) if not f.isReadOnly()]
        assert editor.toPlainText() == stats["suggestion"]
        editor.setPlainText("不要改为 50 毫秒。")
        save, = [b for b in dialog.findChildren(QPushButton) if "另存" in b.text()]
        save.click()
    monkeypatch.setattr(QDialog, "exec", inspect)
    window.review.click()
    assert window.text_path.with_suffix(".复核.txt").read_text(encoding="utf8").strip() == "不要改为 50 毫秒。"
    assert window.text_path.read_text(encoding="utf8").strip() == source
    window.auto_polish.setChecked(False)
    window.text_path = window.text_path.with_name("other.txt")
    window.finish_result("下一次", 16000)
    assert not window.review.isEnabled() and not window.suggestion


def test_optional_model_skip_and_retry(window, monkeypatch):
    from tools.r7_polish.desktop import ModelDialog
    window.set_download_mode(True)
    assert window.polish_button.isEnabled()
    assert not window.auto_polish.isChecked()
    monkeypatch.setattr(ModelDialog, "exec", lambda self: 0)
    window.polish_button.click()
    assert window.needs_model
    monkeypatch.setattr(ModelDialog, "exec", lambda self: 1)
    window.polish_button.click()
    assert window.auto_polish.isChecked()
    assert window.polish_button.text() == "整理"
