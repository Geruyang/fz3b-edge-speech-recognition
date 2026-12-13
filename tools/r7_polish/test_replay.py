from pathlib import Path

import pytest

from tools.r7_polish.replay import archive_text, polish_file
from tools.r7_polish.test_engine import LocalReplies


def test_replay_discards_only_isolated_tail_pair(tmp_path):
    base = "I have finished the project."
    for nl in ("\n", "\r\n"):
        raw = nl.join((base, "I.", "Oh.", ""))
        assert archive_text(raw) == base + nl
    for text in ("I.\nOh.", base + "\nI.", base + "\nOh.", base + "\nI.\nOh.\nNext.",
                 "请原样记录以下单词。\nI.\nOh.", "Oh, I see.", "I. Introduction\nOh."):
        assert archive_text(text) == text
    source = tmp_path/"input.txt"
    source.write_text(base + "\nI.\nOh.", encoding="utf8")
    target, info = polish_file(LocalReplies(), source)
    assert target.read_text(encoding="utf8") == base and info["rules"] == 1


def test_replay_only_writes_a_fresh_sibling_and_leaves_input_intact(tmp_path):
    source = tmp_path / "年会笔记.txt"
    original = "采用CPU和GPU这。\r\n方案。\r\n".encode("utf-8-sig")
    source.write_bytes(original)
    existing = tmp_path / "年会笔记.试整理.txt"
    existing.write_text("保留此文件", encoding="utf-8")
    target, stats = polish_file(LocalReplies(), source)
    assert source.read_bytes() == original and existing.read_text(encoding="utf-8") == "保留此文件"
    assert target == tmp_path / "年会笔记.试整理-2.txt"
    assert target.read_text(encoding="utf-8") == "采用CPU和GPU这两个方案。\n"
    assert stats["rules"] == 1


def test_no_duplicate_on_echo_and_only_txt_accepted(tmp_path):
    source = tmp_path / "已校对.txt"
    source.write_text("已经整理好了。", encoding="utf-8")
    assert polish_file(LocalReplies(), source)[0] is None
    assert list(tmp_path.iterdir()) == [source]
    with pytest.raises(ValueError):
        polish_file(LocalReplies(), Path("不可导入.wav"))
