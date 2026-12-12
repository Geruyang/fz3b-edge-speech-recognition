"""Cross-build the R7 user process, probe and optional factory-kernel module offline.

No target connection, automatic loading, privilege changes, package downloads or
silent substitutions. The reference build pins binary inputs and checks its outputs.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess

ROOT = Path(__file__).resolve().parent
REF = json.loads((ROOT / "reference.json").read_text(encoding="utf8"))
REF["files"].update(json.loads((ROOT / "model/sha256.json").read_text(encoding="utf8")))
DRIVER = ROOT / "driver/candidates/sensevoice_sanm"
PL = ROOT / "board/pl/sensevoice_sanm"
KERNEL = ROOT / "hardware/candidates/sensevoice_sanm/kernel"
APP = "sensevoice_sanm_r7_serve"
ARCH = "aarch64-linux-gnu"
FEATURES = """
FRAME_CACHE_ROWS=96 INTERLEAVE_REDUCTIONS ORDERED_FLOAT_KEY PARALLEL_BRANCHES
FUSE_RESTORE BLOCKED_FILTER ATTENTION_STREAM ATTENTION_WIDE DUAL_FRAME_GROUP
PACKED_DSP_MAC PACK_ON_LOAD ACCUMULATE_ON_PROBABILITY_READ
""".split()


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def check_input(path, expected):
    if digest(path) != expected:
        raise ValueError("Unexpected R7 input: " + str(path))


def run(*args, cwd=None):
    subprocess.run([str(a) for a in args], cwd=cwd, check=True)


def capture(*args):
    return subprocess.check_output([str(a) for a in args], text=True).strip()


def application(args, output):
    sysroot = args.sysroot.resolve(strict=True)
    usr = sysroot / "usr"
    gcc8 = usr / "lib/gcc" / ARCH / "8"
    system = usr / "lib" / ARCH
    libs = args.lib.resolve(strict=True)
    generated = args.generated.resolve(strict=True)
    build = output / "objects"
    build.mkdir()
    for name, sha in REF["files"].items():
        if name.startswith("include/"):
            check_input(generated / Path(name).name, sha)
        if name.startswith("lib/"):
            check_input(libs / Path(name).name, sha)
    for header, name in [(args.sherpa_header, "sherpa_c_api.h"),
                         (args.ort_header, "onnxruntime_c_api.h")]:
        check_input(header, REF["inputs"][name])
        shutil.copyfile(header, build / name)

    cc, cxx = args.cross + "gcc", args.cross + "g++"
    base = ["--sysroot=" + str(sysroot), "-march=armv8-a", "-mtune=cortex-a53",
            "-mno-outline-atomics"]
    paths = ["-B" + str(gcc8) + "/", "-B" + str(system) + "/"]
    includes = ["-isystem", usr / "include" / ARCH]
    flags = [*includes, "-O3", "-ffp-contract=off", "-I" + str(ROOT),
             "-I" + str(build), "-I" + str(generated)]
    cflags = ["-std=gnu11", "-Wall", "-Wextra", "-Werror", "-c"]
    run(cc, *base, *paths[1:], *flags, *cflags, "-pthread", ROOT / "app/vflow_next.c",
        "-o", build / "vflow_next.o")
    run(cc, *base, *paths, *flags, *cflags, PL / "sanm_device.c", "-o", build / "sanm_device.o")
    cxxflags = ["-std=c++17", "-fno-exceptions", "-fno-rtti", "-Wno-unknown-pragmas",
                "-nostdinc++", "-D__remove_cv=__bionic_remove_cv",
                "-isystem", usr / "include/c++/8", "-isystem", usr / "include" / ARCH / "c++/8",
                *("-DSANM_" + name for name in FEATURES)]
    for source in [ROOT / "board/asr/sensevoice_sanm/native_layer.cpp",
                   KERNEL / "layer.cpp", KERNEL / "matrix.cpp"]:
        run(cxx, *base, *paths, *flags, *cxxflags, "-c", source, "-o", build / (source.stem + ".o"))
    objects = [build / (name + ".o") for name in ("vflow_next", "sanm_device",
                                                "native_layer", "layer", "matrix")]
    search = [gcc8, system, sysroot / "lib" / ARCH]
    run(cc, *base, *paths, *flags, *objects, "-o", output / APP,
        *("-L" + str(p) for p in [libs, *search]),
        "-Wl," + ",".join("-rpath-link," + str(p) for p in [libs, *search[1:]]),
        "-Wl,--export-dynamic", "-lsherpa-onnx-c-api", "-lstdc++", "-ldl", "-lm", "-pthread")
    run(cc, *base, "-std=c11", "-O2", "-Wall", "-Wextra", "-Werror", "-I", ROOT,
        *includes, *paths, *("-L" + str(p) for p in search), PL / "sanm_device.c",
        PL / "sanm_probe.c", "-o", output / "sanm_probe")
    for name in (APP, "sanm_probe"):
        elf = capture(args.cross + "readelf", "-hldV", output / name)
        versions = [tuple(map(int, v.split("."))) for v in re.findall(r"GLIBC_(\d+\.\d+)", elf)]
        if ("AArch64" not in elf or "/lib/ld-linux-aarch64.so.1" not in elf
                or not versions or max(versions) > (2, 27)):
            raise ValueError("Incompatible ARM64 executable: " + name)
    return {**{p: REF["objects"][p.name] for p in objects},
            **{output / f: REF["files"][f] for f in (APP, "sanm_probe")}}


def factory_module(args, output):
    """Reproduce the header-only, CONFIG_MODVERSIONS=n factory build."""
    headers = args.kernel.resolve(strict=True)
    modpost = args.modpost.resolve(strict=True)
    if "4.14.0-xilinx-v2018.3" not in (headers / "include/generated/utsrelease.h").read_text():
        raise ValueError("Unexpected kernel release")
    if re.search(r"^#define CONFIG_MODVERSIONS\b", (headers / "include/generated/autoconf.h").read_text(), re.M):
        raise ValueError("Module CRCs require a complete Kbuild tree and matching Module.symvers")
    name = "fz_sanm_live"
    cc = args.cross + "gcc"
    shutil.copytree(DRIVER, output / "source")
    flags = ["-nostdinc", "-isystem", capture(cc, "-print-file-name=include"),
             *(ROOT / "driver/factory.flags").read_text().splitlines(),
             "-include", output / "defines.h"]
    flags += [f"-ffile-prefix-map={p}=t016-first-embedding-kmod" for p in (str(output), output.as_posix())]
    (output / "empty.symvers").write_bytes(b"")
    for base, src in [(name, output / "source"), (name + ".mod", output)]:
        (output / "defines.h").write_text(
            f'#define KBUILD_MODNAME "{name}"\n#define KBUILD_BASENAME "{base}"\n', encoding="ascii")
        run(cc, *flags, "-Werror", "-Wno-error=missing-attributes",
            "-c", src / (base + ".c"), "-o", output / (base + ".o"), cwd=headers)
        if base == name:
            run(modpost, "-I", "empty.symvers", "-E", "-o", "symbols", name + ".o", cwd=output)
    module = output / (name + ".ko")
    run(args.cross + "ld", "-EL", "-r", "-maarch64linux", "-T", headers / "scripts/module-common.lds",
        "--build-id", "-o", module, output / (name + ".o"), output / (name + ".mod.o"), cwd=output)
    imports = sorted(line.split()[-1] for line in capture(args.cross + "nm", "-u", module).splitlines())
    if imports != REF["imports"]:
        raise ValueError("Module imports differ from the 71 verified factory exports")
    run(args.dtc, "-I", "dts", "-O", "dtb", "-o", output / "sanm-maintenance.dtbo",
        ROOT / "driver/sanm-maintenance.dtso")
    return {output / f: REF["files"][f] for f in (module.name, "sanm-maintenance.dtbo")}


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--cross", default=ARCH + "-", help="compiler prefix including the trailing hyphen")
    cli.add_argument("--dtc", default="dtc")
    cli.add_argument("--kernel", type=Path, help="prepared factory kernel headers")
    cli.add_argument("--modpost", type=Path, help="matching host modpost executable")
    cli.add_argument("--module-only", action="store_true")
    cli.add_argument("--require-identical", action="store_true", help="fail on any byte drift in outputs")
    for field in ("lib", "sysroot", "generated", "ort-header", "sherpa-header"):
        cli.add_argument("--" + field, type=Path)
    cli.add_argument("out", type=Path, help="new directory")
    args = cli.parse_args()
    if (args.module_only and not args.kernel) or bool(args.kernel) != bool(args.modpost):
        cli.error("--kernel and --modpost are both required for the factory module")
    if not args.module_only and not all([args.lib, args.sysroot, args.generated,
                                         args.ort_header, args.sherpa_header]):
        cli.error("supply --lib --sysroot --generated --ort-header --sherpa-header for the application")
    output = args.out.resolve()
    output.mkdir(parents=True)
    outputs = {} if args.module_only else application(args, output)
    if args.kernel:
        outputs.update(factory_module(args, output))
    hashes = {file.name: digest(file) for file in outputs}
    (output / "built.json").write_text(json.dumps(hashes, indent=2) + "\n", encoding="ascii")
    changed = [p.name for p, expected in outputs.items() if hashes[p.name] != expected]
    print(f"{len(outputs)-len(changed)} of {len(outputs)} artifacts match the board build")
    if changed:
        print("Different builds need separate validation: " + ", ".join(changed))
        if args.require_identical:
            raise SystemExit(1)


if __name__ == "__main__":
    main()
