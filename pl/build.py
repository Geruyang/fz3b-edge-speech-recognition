"""Recreate the FZ3B R7 SANM platform without access to development build caches."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from xml.etree import ElementTree

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT / "platform"))
from handoff import digest, hwh_identity, platform_identity, require

BUILD = "3417ed0431c2fb2c95d9cd0d"
REFERENCE = json.loads((ROOT / "reference.json").read_bytes())


def verify():
    """Recompute the identity of the original datapath, including the job module."""
    manifest = ROOT / "manifest.json"
    require(digest(manifest) == REFERENCE["manifest_sha256"], "Manifest changed")
    data = json.loads(manifest.read_bytes())
    derived = {"build_id", "identity_sha256", "operators", "modules",
               "changed_or_added", "release_parent_file_count"}
    spec = {k: v for k, v in data.items() if k not in derived}
    ident = sha256(json.dumps(spec, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
    require(ident[:24] == BUILD == data["build_id"] == REFERENCE["build_id"]
            and ident == data["identity_sha256"], "Build ID mismatch")
    rtl = data["files_sha256"]
    require(set(data["sources"]) | {"shell/fz_sanm_job.sv"} == set(rtl)
            and len(data["sources"]) == len(rtl) - 1, "Incomplete kernel")
    for tree, files in (("rtl", rtl), ("platform", REFERENCE["platform_sha256"]),
                        ("tests", REFERENCE["tests_sha256"])):
        for name, expected in files.items():
            require(digest(ROOT / tree / name) == expected, f"Changed input {tree}/{name}")
    tcl = (ROOT / "platform/platform-inputs.tcl").read_text(encoding="utf8")
    names = re.findall(r"rtl_snapshot \{([^}]+)\}", tcl)
    require(names == data["sources"] + data["include_dirs"]
            and f"set native_identity 0x{BUILD}" in tcl
            and rtl["shell/fz_sanm_job.sv"] in tcl, "Incorrect IP inputs")
    require(digest(ROOT / "platform/strict-implementation.tcl") == REFERENCE["strict_recipe_sha256"]
            and digest(ROOT / "platform/export.tcl") == REFERENCE["export_script_sha256"],
            "Unexpected routing or export recipe")
    print(f"Verified {len(rtl)} RTL files and the platform inputs for {BUILD}", flush=True)
    return data


def invoke(work, tool, *args, log, marker=None):
    executable = shutil.which(tool)
    require(executable is not None, f"Missing {tool}. Set up Vivado 2026.1 in this shell.")
    command = [executable, *map(str, args)]
    console = work / (log + "-console.log")
    print(f"{tool} -> {console}", flush=True)
    with console.open("xb") as output:
        result = subprocess.run(command, cwd=work, env={**os.environ, "FZ_PYTHON": sys.executable},
                                stdout=output, stderr=subprocess.STDOUT)
    transcript = console.read_text(errors="replace")
    require(result.returncode == 0 and (not marker or marker in transcript),
            f"{tool} failed or its completion marker is missing. See {console}")
    return transcript


def simulate(work):
    sources = [ROOT / "rtl/bus" / name for name in
               ("sanm_native_axi_issue.sv", "sanm_native_axi_port.sv", "sanm_native_row_write.sv")]
    invoke(work, "xvlog", "--sv", *sources, ROOT / "tests/tb_row_write.sv", log="compile")
    invoke(work, "xelab", "tb_row_write", "-s", "row_batch", log="elaborate")
    output = invoke(work, "xsim", "row_batch", "-runall", log="simulate",
                    marker="SANM_NATIVE_ROW_WRITE_PASS")
    cases = [line for line in output.splitlines()
             if line.startswith(("ROW_OK", "ROW_REJECT", "ROW_FAULT_OK", "ROW_SAME_RESET"))]
    require(not re.search(r"(?mi)^fatal:", output) and
            cases == json.loads((ROOT / "tests/row-cases.json").read_bytes()),
            "Row writer results differ from the reference")
    print(f"Verified all {len(cases)} row cases, including V stalls and abort")


def vivado(work, script, marker, *args):
    log = Path(script).stem
    invoke(work, "vivado", "-mode", "batch", "-notrace", "-log", log + ".log",
           "-journal", log + ".jou", "-source", script, *args, log=log, marker=marker)


def handoff(folder, exact):
    identity, payload, xsa_hash = platform_identity(folder / "sanm.bit", folder / "sanm.xsa")
    require(identity[::-1].hex() == BUILD, "Unexpected hardware identity")
    pcap = folder / "sanm.pcap.bin"
    if not exact:
        with pcap.open("xb") as f:
            f.write(payload)
    require(pcap.read_bytes() == payload, "PCAP image differs from the BIT/XSA pair")
    hashes = {name: digest(folder / name) for name in REFERENCE["files"]}
    require(hashes["sanm.xsa"] == xsa_hash, "XSA changed during verification")
    if exact:
        require(hashes == REFERENCE["files"], "Different from the original exported artifacts")
    else:
        record = dict(build_id=BUILD, files=hashes, manifest_sha256=REFERENCE["manifest_sha256"],
                      routed_sha256=digest(folder.parent / "r/routed.dcp"))
        (folder / "build.json").write_text(json.dumps(record, indent=2) + "\n", encoding="utf8")
    print(json.dumps(hashes, indent=2))


def generated_hashes(work):
    bd = work / "p/top.gen/sources_1/bd/platform"
    xml = ElementTree.fromstring((bd / "hw_handoff/platform.hwh").read_bytes())
    require(hwh_identity(xml)[::-1].hex() == BUILD, "Bad control bus, IRQ or hardware ID")
    xml.attrib.pop("TIMESTAMP", None)
    netlist = (bd / "synth/platform.v").read_text(encoding="utf-8-sig")
    netlist = re.sub(r"\A(?://[^\n]*\n)+", "", netlist)  # Vivado host/date header
    return {"platform.v": sha256(netlist.encode()).hexdigest(),
            "platform.hwh": sha256(ElementTree.tostring(xml, encoding="utf8")).hexdigest(),
            "axi-endpoints.tsv": sha256((work / "axi-endpoints.tsv").read_text(
                encoding="utf8").encode()).hexdigest()}


def create_platform(work, data, generate_only):
    for name in REFERENCE["platform_sha256"]:
        shutil.copyfile(ROOT / "platform" / name, work / name)
    for name in data["files_sha256"]:
        target = work / "rtl_snapshot" / name
        target.parent.mkdir(exist_ok=True, parents=True)
        shutil.copyfile(ROOT / "rtl" / name, target)
    shutil.copyfile(ROOT / "manifest.json", work / "integrated-manifest.json")
    stage = "generate" if generate_only else "synth"
    marker = "INTEGRATED_PACKED_SOURCES_VERIFIED" if generate_only else "SANM_PLATFORM_SYNTH_COMPLETE"
    vivado(work, "build.tcl", marker, "-tclargs", ".", "0x" + BUILD, stage)
    audit = json.loads((work / "generated-source-audit.json").read_bytes())
    require(audit["build_id"] == BUILD and set(audit["verified_packed_and_bd_sources"])
            == set(data["files_sha256"]), "Incomplete packaged IP check")
    require(generated_hashes(work) == REFERENCE["normalized_topology_sha256"],
            "Generated hardware handoff or platform wiring differs from R7")
    if generate_only:
        print("Block design, AXI taps and packaged HDL verified. Synthesis not requested.")
        return
    vivado(work, "strict-implementation.tcl", "SANM_NATIVE_PHYSICAL_REPORTS_COMPLETE")
    destination = work / "export"
    destination.mkdir()
    vivado(destination, (work / "export.tcl").as_posix(), "VFLOW_EXPORT_COMPLETE " + BUILD,
           "-tclargs", work.as_posix(), (work / "r/routed.dcp").as_posix(), "0x" + BUILD)
    handoff(destination, exact=False)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("verify", "simulate", "generate", "build", "check-export"))
    parser.add_argument("directory", nargs="?", type=Path)
    args = parser.parse_args()
    if (args.action == "verify") != (args.directory is None):
        parser.error("All commands except verify take exactly one directory")
    data = verify()
    if args.action == "verify":
        return
    work = args.directory.resolve()
    if args.action == "check-export":
        handoff(work, exact=True)
        return
    work.mkdir(parents=True, exist_ok=False)
    if args.action == "simulate":
        simulate(work)
    else:
        create_platform(work, data, args.action == "generate")


if __name__ == "__main__":
    main()
