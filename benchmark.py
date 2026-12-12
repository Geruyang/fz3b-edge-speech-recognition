"""Run one developer-supplied 16 kHz mono WAV repeatedly in a verified session."""
import argparse
from getpass import getpass
import hashlib
import json
from pathlib import Path
from statistics import median
import sys

from host.edge_speech.local_capture import wav_blocks
from host.edge_speech.r7_transport import connect, host_pin
from host.edge_speech.sanm_r7 import R7Session, pcm_requests


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("host")
    parser.add_argument("wav", type=Path)
    parser.add_argument("--user", default="root")
    parser.add_argument("--agent", action="store_true", help="Use local SSH agent instead of a password")
    parser.add_argument("--engine", choices=["r7-pl","r7-cpu","r7-cpu-fast"], default="r7-pl")
    parser.add_argument("--runs", type=int, default=8)
    args = parser.parse_args()
    if not 2 <= args.runs <= 100:
        parser.error("Choose 2 to 100 runs")
    data = pcm_requests([wav_blocks(args.wav)])
    pcm = next(data, b"")
    if not pcm or next(data, None) is not None:
        parser.error("Choose one nonempty clip of at most 10.5 seconds")
    pin = host_pin()
    if not pin:
        parser.error("Set FZ3B_HOST_PIN or board-pin.txt with the verified SSH host key fingerprint")
    elapsed = []
    results = []
    with connect(args.host, args.user, None if args.agent else getpass(), pin) as ssh:
        with R7Session(ssh, args.engine, usage=True) as session:
            for _ in range(args.runs):
                reply = session.request(pcm)
                output = reply.board["result"]
                results.append((output["text"],output["tokens"]))
                elapsed.append(reply.elapsed_ms)
                print(json.dumps(dict(run=len(elapsed), host_ms=elapsed[-1],
                    board_ms=reply.board["wav_to_result_ms"], count=len(output["tokens"]))))
    if any(r != results[0] for r in results):
        sys.exit("Different transcripts or tokens across runs")
    print(json.dumps(dict(engine=args.engine, samples=len(pcm)//2,
        audio_sha256=hashlib.sha256(args.wav.read_bytes()).hexdigest(),
        ready_ms=session.ready_ms, hot_median_ms=median(elapsed[1:]),
        hot_min_ms=min(elapsed[1:]),hot_max_ms=max(elapsed[1:]))))


if __name__=="__main__":
    main()
