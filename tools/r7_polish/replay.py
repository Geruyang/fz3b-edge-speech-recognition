"""Rerun local postprocessing on a UTF-8 transcript without connecting to a board."""
from contextlib import closing
from itertools import count
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[2]
if __name__ == "__main__":
    sys.path.append(str(ROOT))

from host.edge_speech.local_qwen import Qwen
from tools.r7_polish.engine import TechnicalQwen


def archive_text(text):
    """Old TXT files lack the per-batch audio evidence available to the live client."""
    if re.search(r"原样|逐行|单词|字母|罗马数字|编号|原话", text):
        return text
    return re.sub(r"(?<=[.!?。！？])\r?\n[ \t]*i[.。][ \t]*\r?\n[ \t]*oh[.。][ \t]*(?=(?:\r?\n)?\Z)",
                  "", text, flags=re.I)


def polish_file(model, source):
    if source.suffix.lower() != ".txt":
        raise ValueError("请拖入一份 UTF-8 编码的原稿 TXT。")
    original = source.read_text(encoding="utf-8-sig")
    prepared = archive_text(original)
    text, info = model.polish(prepared)
    info["rules"] += int(prepared != original)
    if text == original:
        return None, info
    for i in count(1):
        suffix = "" if i == 1 else f"-{i}"
        target = source.with_suffix(f".试整理{suffix}.txt")
        try:
            with target.open("x", encoding="utf-8") as stream:
                stream.write(text)
            return target, info
        except FileExistsError:
            continue


def main(filename):
    folder = ROOT / "qwen"
    if not filename:
        from tools.r7_polish.example import RAW, TARGET
        print("未选择 TXT，使用固定样例对比两个版本。可将一份原稿 TXT 拖到此入口。")
        print("\n板端原稿\n" + RAW)
        with closing(Qwen(folder)) as baseline:
            old, info = baseline.polish(RAW)
            print(f"\n原版整理（拦截 {info['rejected']} 段）\n{old}")
    with closing(TechnicalQwen(folder)) as model:
        print(f"本地整理模型 · {model.label}")
        if filename:
            target, info = polish_file(model, Path(filename))
            print(f"已另存至 {target}" if target else "本次无改动，未另存。")
        else:
            new, info = model.polish(RAW)
            print("\n本地整理\n" + new)
            print("\n与目标逐字一致" if new == TARGET else "\n与目标有差异，请复核。")
    print(f"规则修复 {info['rules']} 段 · Qwen 改动 {info['changed']} 段，"
          f"其中部分采纳 {info['partial']} 段，未改 {info['unchanged']} 段，整段保留 {info['rejected']} 段 · {info['total_s']:.2f} 秒")
    for reason, n in info["reasons"].items():
        print(f"{reason} {n} 段")
    if filename and info.get("suggestion"):
        print("\n以下是模型建议，可能漏句或改错事实，未自动另存。\n" + info["suggestion"])
    return 0 if filename or new == TARGET else 1


if __name__ == "__main__":
    try:
        raise SystemExit(main(sys.argv[1] if len(sys.argv) > 1 else ""))
    except (OSError, RuntimeError, ValueError) as error:
        print(f"整理失败，原稿未修改。{error}", file=sys.stderr)
        raise SystemExit(1)
