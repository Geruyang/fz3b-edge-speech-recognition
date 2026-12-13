from hashlib import sha256
from io import BytesIO
from threading import Event

import pytest

pytest.importorskip("PySide6")
from tools.r7_polish import download as model


def test_pause_resume_and_reuse(tmp_path, monkeypatch):
    data = b"a" * 300000
    monkeypatch.setattr(model, "SIZE", len(data))
    monkeypatch.setattr(model, "NEW_SHA", sha256(data).hexdigest())
    starts = []

    def respond(request, timeout):
        offset = int(request.get_header("Range")[6:-1])
        starts.append(offset)
        response = BytesIO(data[offset:])
        response.geturl = lambda: request.full_url
        response.status = 206
        response.headers = {"Content-Range": f"bytes {offset}-299999/300000"}
        return response

    monkeypatch.setattr(model, "urlopen", respond)
    target = tmp_path / model.NEW_FILE
    stop = Event()
    args = tmp_path, model.SOURCES[0], stop
    assert not model.fetch(*args, lambda n: stop.set())
    assert not target.exists()
    stop.clear()
    assert model.fetch(*args, lambda n: None)
    assert target.read_bytes() == data
    assert model.fetch(*args, lambda n: None)
    assert starts == [0, 262144]
    monkeypatch.setattr(model, "NEW_SHA", "invalid")
    with pytest.raises(ValueError, match="SHA-256"):
        model.fetch(*args, lambda n: None)
    assert target.read_bytes() == data
    assert not list(tmp_path.glob("*.part"))
