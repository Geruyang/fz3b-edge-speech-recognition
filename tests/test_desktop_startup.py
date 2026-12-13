"""Exercise the public launch path without touching the user's settings or network."""
import os

import pytest

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
pytest.importorskip("PySide6")
from host.edge_speech import desktop


@pytest.fixture
def settings(tmp_path, monkeypatch):
    app = desktop.QApplication.instance() or desktop.QApplication([])
    store = desktop.QSettings(str(tmp_path / "test.ini"), desktop.QSettings.IniFormat)
    monkeypatch.setattr(desktop, "QSettings", lambda *_: store)
    monkeypatch.setattr(desktop, "host_pin", lambda: "test-pin")
    for name in ("FZ3B_AUTOCONNECT", "FZ3B_ADDRESS", "FZ3B_USER"):
        monkeypatch.delenv(name, raising=False)
    yield store
    app.processEvents()


def test_upgrade_once_and_keep_later_choice(settings, tmp_path):
    settings.setValue("segmentation", "adaptive")
    first = desktop.Desktop(qwen_folder=tmp_path)
    assert first.engine.currentData() == "r7-pl"
    assert first.engine.currentText() == "SenseVoice R7 · ZYNQ UltraScale+"
    assert first.segmentation.currentText() == "连续识别（推荐）"
    assert first.segmentation.currentData() == "continuous"
    first.close()
    settings.setValue("segmentation", "adaptive")
    second = desktop.Desktop(qwen_folder=tmp_path)
    assert second.segmentation.currentData() == "adaptive"
    second.close()


def test_autoconnect_is_opt_in_and_stops_on_identity_error(settings, tmp_path, monkeypatch):
    window = desktop.Desktop(qwen_folder=tmp_path)
    window.show()
    calls = []
    monkeypatch.setattr(window, "prepare_engine", lambda *, automatic: calls.append(automatic))
    monkeypatch.setenv("FZ3B_ADDRESS", "192.0.2.10")
    window.start_connection()
    assert not calls
    monkeypatch.setenv("FZ3B_AUTOCONNECT", "1")
    monkeypatch.setenv("FZ3B_USER", "tester")
    with monkeypatch.context() as no_pin:
        no_pin.setattr(desktop, "host_pin", lambda: "")
        window.start_connection()
        assert not calls
    window.start_connection()
    assert calls == [True]
    assert window.host.text() == "192.0.2.10" and window.user.text() == "tester"
    assert not window.password.text()
    window.finish_prepare(ConnectionError("SSH 主机指纹不符"))
    assert not window.retry.isActive()
    assert "指纹不符" in window.status.text()
    window.close()


def test_retry_cannot_follow_changed_target(settings, tmp_path, monkeypatch):
    window = desktop.Desktop(qwen_folder=tmp_path)
    window.show()
    calls = []
    monkeypatch.setenv("FZ3B_AUTOCONNECT", "1")
    monkeypatch.setenv("FZ3B_ADDRESS", "192.0.2.10")
    monkeypatch.setattr(window, "prepare_engine", lambda *, automatic: calls.append(automatic))
    window.start_connection()
    window.finish_prepare(ConnectionRefusedError())
    assert window.retry.isActive()
    window.retry.stop()
    window.host.setText("192.0.2.11")
    window.try_startup()
    assert calls == [True]
    window.close()
