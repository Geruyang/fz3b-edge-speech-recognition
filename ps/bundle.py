"""Assemble or verify a local R7 runtime tree, without connecting to hardware."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import tempfile

ROOT = Path(__file__).resolve().parent
REF = json.loads((ROOT / "reference.json").read_text(encoding="utf8"))
MODEL = json.loads((ROOT / "model/sha256.json").read_text(encoding="utf8"))
PCAP = "firmware/fzspeech/sensevoice-sanm/sanm.pcap.bin"
CPU = "model.int8.onnx"


def required(mode):
    files = {**REF["files"], **MODEL}
    for name, expected in sorted(files.items()):
        if name.startswith("include/") or name == "package/manifest.json":
            continue
        if mode == "pl" and name == CPU:
            continue
        if mode == "cpu" and not (name.startswith("lib/") or name in
                                 {CPU, "tokens.txt", "sensevoice_sanm_r7_serve"}):
            continue
        yield name, expected


def verify(root, mode):
    manifest = []
    for name, sha in required(mode):
        path = root / name
        if not path.is_file() or path.resolve() != path:
            raise ValueError("Missing file or unexpected link: " + name)
        with path.open("rb") as stream:
            h = hashlib.sha256()
            for block in iter(lambda: stream.read(1024 * 1024), b""):
                h.update(block)
        if h.hexdigest() != sha:
            raise ValueError("The file differs from the validated R7 build: " + name)
        manifest.append(f"{sha}  {name}\n")
    return "".join(manifest).encode("ascii")


def assemble(args):
    if args.out.exists():
        raise FileExistsError("Use a new output directory for a bundle")
    args.out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=args.out.parent) as tmp:
        root = Path(tmp) / "runtime"
        for name, _ in required(args.mode):
            if name == PCAP:
                src = args.pcap
            elif name.startswith("lib/"):
                src = args.lib / Path(name).name
            elif name in MODEL:
                src = args.assets / name
            else:
                src = args.build / name
            dest = root / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(src, dest)
            if name in {"sensevoice_sanm_r7_serve", "sanm_probe"}:
                dest.chmod(0o755)
        (root / "SHA256SUMS").write_bytes(verify(root, args.mode))
        root.rename(args.out)


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    for field in ("assets", "build", "lib", "pcap"):
        cli.add_argument("--" + field, type=Path)
    cli.add_argument("--mode", choices=["both", "cpu", "pl"], default="both")
    cli.add_argument("--verify", action="store_true", help="verify an existing bundle")
    cli.add_argument("out", type=Path)
    args = cli.parse_args()
    args.out = args.out.absolute()
    if not args.verify:
        if not all([args.assets, args.build, args.lib]) or (args.mode != "cpu" and not args.pcap):
            cli.error("supply --assets, --build, --lib and (except CPU mode) --pcap")
        assemble(args)
    manifest = verify(args.out, args.mode)
    if (args.out / "SHA256SUMS").read_bytes() != manifest:
        raise ValueError("Unexpected SHA256SUMS list")
    print(f"Verified {len(manifest.splitlines())} runtime files ({args.mode}). No board actions.")


if __name__ == "__main__":
    main()
