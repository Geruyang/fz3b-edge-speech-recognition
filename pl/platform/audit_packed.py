"""Verify the Vivado packaged and BD-delivered HDL against the same RTL manifest."""
import hashlib
import json
from pathlib import Path
import sys


def verify(build):
    manifest = json.loads((build / "integrated-manifest.json").read_bytes())
    delivered = build / "p/top.gen/sources_1/bd/platform/ipshared"
    kernel = list(delivered.glob("*/src/sanm_native_kernel.sv"))
    job = list(delivered.glob("*/src/fz_sanm_job.sv"))
    if len(kernel) != 1 or len(job) != 1:
        raise ValueError("Expected exactly one generated kernel and one generated job IP")
    seen = set()
    bound = {}
    for name, expected in manifest["files_sha256"].items():
        if name == "shell/fz_sanm_job.sv":
            dirs = (build / "j/ip/src", job[0].parent)
        elif name.endswith((".sv", ".svh")) and not name.startswith("shell/"):
            dirs = (build / "kernel_ip/src", kernel[0].parent)
        else:
            raise ValueError(f"Unrecognised source {name}")
        packed = [d / Path(name).name for d in dirs]
        if packed[0] in seen:
            raise ValueError(f"IP packager filename collision: {name}")
        seen.add(packed[0])
        for path in packed:
            if hashlib.sha256(path.read_bytes()).hexdigest() != expected:
                raise ValueError(f"Packaged source digest mismatch: {path}")
        bound[name] = [p.relative_to(build).as_posix() for p in packed]
    (build / "generated-source-audit.json").write_text(json.dumps({
        "build_id": manifest["build_id"], "checked_source_count": len(bound),
        "verified_packed_and_bd_sources": bound,
    }, indent=2) + "\n")
    print(f'INTEGRATED_PACKED_SOURCES_VERIFIED {manifest["build_id"]} {len(bound)}')


if __name__ == "__main__":
    verify(Path(sys.argv[1]).resolve())
