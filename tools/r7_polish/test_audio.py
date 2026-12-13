from array import array
from types import SimpleNamespace

import pytest

from host.edge_speech.sanm_r7 import MAX_PCM_BYTES, R7Connection, transcribe_r7
from tools.r7_polish.audio import SpeechConnection, speech_requests, clean_reply


def pcm(frames, volume):
    return array("h", [volume, -volume] * (160 * frames)).tobytes()


@pytest.mark.parametrize("word", [".", "。", "Yeah.", "一夜。", "OK!", "Okay.", "the.", "THE", "嗯。",
                                  "I.", "i", "Oh.", "OH！", "oh"])
def test_only_suppress_isolated_weak_replies(word):
    assert clean_reply(word, pcm(80, 35)) == ""
    if word not in (".", "。"):
        assert clean_reply(word, pcm(80, 850)) == word
    for normal in ("熬了一夜。", "The microphone.", "OK，开始吧。", "没有问题。", "I like the book.",
                   "I have finished.", "Oh, really?", "I. Introduction"):
        assert clean_reply(normal, pcm(60, 28)) == normal


def test_trailing_impulses_are_not_spoken_words(monkeypatch):
    replies = iter(["I have finished the project.", "I.", "Oh."])
    mock = SimpleNamespace(request=lambda p: SimpleNamespace(samples=len(p)//2, text=next(replies)))
    def run(self, host, username, password, pin, engine, segments, partial=None, ready=None):
        return transcribe_r7(mock, segments, partial, ready)
    monkeypatch.setattr(R7Connection, "run", run)
    partials = []
    segments = [[pcm(200, 2500)], [pcm(310, 30), pcm(1, 242)], [pcm(40, 10), pcm(1, 267)]]
    text, count = SpeechConnection(None).run("", "", "", "", "", segments, partials.append)
    assert partials == [text] == ["I have finished the project."]
    assert count == 552 * 320


@pytest.mark.parametrize("fragment", ["Oh.", "I.", "The.", "Okay."])
def test_impulse_cannot_validate_a_reply(fragment):
    for peak in (451, 3100, 9600):
        click = pcm(8, 0) + pcm(1, 47) + pcm(1, peak) + pcm(1, 102) + pcm(80, 8)
        assert clean_reply(fragment, click) == ""
    voice = pcm(8, 0) + pcm(3, 450) + pcm(2, 240) + pcm(80, 8)
    assert clean_reply(fragment, voice) == fragment
    assert clean_reply("Oh, I have an idea.", click) == "Oh, I have an idea."


def test_unseen_single_word_during_near_silence():
    click = pcm(70, 0) + pcm(1, 451) + pcm(1, 102) + pcm(90, 0)
    assert clean_reply("Well.", click) == ""
    assert clean_reply("Well.", pcm(9, 200) + pcm(100, 0)) == "Well."
    assert clean_reply("R7.", click) == "R7."


def test_pause_before_10s_limit_preserves_every_sample():
    source = pcm(325, 920) + pcm(45, 18) + pcm(240, 820) + b"\x01\x00"
    parts = list(speech_requests([[source[:6000], source[6000:]]]))
    assert b"".join(parts) == source and all(0 < len(p) <= MAX_PCM_BYTES for p in parts)
    assert 325 * 640 < len(parts[0]) < 370 * 640
    assert list(speech_requests([[pcm(525, 870)]])) == [pcm(525, 870)]


def test_live_partial_and_final_filter_use_same_pcm(monkeypatch):
    replies = iter(["Yeah.", "开会。", "", "Okay.", "The.", "OK."])
    mock = SimpleNamespace(request=lambda p: SimpleNamespace(samples=len(p)//2, text=next(replies)))
    def run(self, host, username, password, pin, engine, segments, partial=None, ready=None):
        return transcribe_r7(mock, segments, partial, ready)
    monkeypatch.setattr(R7Connection, "run", run)
    partials = []
    samples = [[pcm(50, x)] for x in (15, 550, 2000, 19, 22, 980)]
    text, count = SpeechConnection(None).run("", "", "", "", "", samples, partials.append)
    assert partials == ["开会。", "开会。\nOK."] and text == partials[-1] and count == 96000
