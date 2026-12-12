"""Offline validation of one R7 sanm_probe info JSON and a corresponding dmesg log."""
import argparse
import binascii
import json
from pathlib import Path
import re
import struct

RELEASE = json.loads(Path(__file__).with_name("reference.json").read_text(encoding="utf8"))


def check(condition, message):
    if not condition:
        raise ValueError(message)


def check_idle(device):
    expected = dict(abi=1, layers=70, max_rows=192, flags=41, chain=0, next_layer=0,
                    cached_bank_bytes=225010432, dma_bytes=23469248)
    expected.update({name: RELEASE[name] for name in
                     ("build_id_le", "model_sha256", "bank_manifest_sha256")})
    for key, value in expected.items():
        check(device.get(key) == value, "Unexpected device property: " + key)
    check(type(device.get("last_sequence")) is int and device["last_sequence"] >= 0,
          "Missing sequence counter")


def clocks(logs):
    frames = []
    for line in logs:
        match = re.search(r"D4 frame (\d+) (\d+) (\d+) ([a-fA-F0-9]{96})\s*$", line)
        if match:
            idx, lo, hi = (int(v) for v in match.groups()[:3])
            wire = bytes.fromhex(match.group(4))
            seq, ref, core, ctl, sample, reset_count, status = struct.unpack_from("<7I", wire, 4)
            check(wire[:4] == bytes((0xd4, 2, 0x1f, 18)) and idx == len(frames) and idx < 4 and
                  wire[32:44].hex() == RELEASE["build_id_le"] and status == (0, 0, 1, 0xbf)[idx] and
                  struct.unpack_from("<I", wire, 44)[0] == (binascii.crc32(wire[:44]) & 0xffffffff) and 0 < lo <= hi,
                  "bad SANM D4 frame")
            if frames:
                prev = frames[-1]
                check(seq == prev["sequence"] + 1 and reset_count == prev["reset_count"] and lo > prev["hi_ns"],
                      "nonconsecutive SANM D4 frames")
            check(seq > 0, "invalid SANM clock sequence")
            frames.append({"sequence": seq, "lo_ns": lo, "hi_ns": hi, "counts": [ref, core, ctl, sample],
                           "status": status, "reset_count": reset_count, "raw": wire.hex()})
    check(len(frames) == 4, "missing D4 qualification frames")
    first, second = frames[:2]
    span_min = second["lo_ns"] - first["hi_ns"]
    span_max = second["hi_ns"] - first["lo_ns"]
    check(900000000 <= span_min <= span_max <= 1500000000 and span_max - span_min <= 2000000,
          "D4 measurement interval outside driver contract")
    frequencies = []
    for prior, later, expected in zip(first["counts"], second["counts"], (25000000, 200000000, 100000000, 200000000)):
        delta = (later - prior) & 0xffffffff
        low, high = delta * 1e9 / span_max, delta * 1e9 / span_min
        check(.99 * expected <= low <= high <= 1.01 * expected, "SANM measured clock outside qualification tolerance")
        frequencies.append({"nominal_hz": expected, "min_hz": low, "max_hz": high})
    return {"frames": frames, "frequencies": frequencies}


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("probe", type=Path)
    cli.add_argument("dmesg", type=Path)
    args = cli.parse_args()
    device = json.loads(args.probe.read_text(encoding="utf-8-sig"))
    check_idle(device)
    lines = args.dmesg.read_text(encoding="utf-8-sig", errors="replace").splitlines()
    result = clocks([line for line in lines if "fz-sanm-live" in line or "fz_sanm_live" in line])
    print(json.dumps({"last_sequence": device["last_sequence"], "build_id_le": device["build_id_le"],
                      "clocks": result["frequencies"]}, indent=2))


if __name__ == "__main__":
    main()
