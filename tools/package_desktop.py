"""Build a relocatable, offline Windows client using the pinned local dependencies."""
import argparse
from pathlib import Path
import shutil
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "host/edge_speech"
WINDOWS_MODULES = ("desktop.py", "local_capture.py", "r7_transport.py", "sanm_r7.py",
                   "local_qwen.py")
POLISH = ("download.py", "audio.py", "desktop.py", "engine.py", "models.py", "replay.py", "example.py")
NOTICES = ("LICENSES/llama-LICENSE.txt", "LICENSE", "THIRD_PARTY.md", "LICENSES/LGPL-3.0-only.txt", "LICENSES/GPL-3.0-only.txt",
           "LICENSES/GPL-2.0-only.txt", "LICENSES/Linux-syscall-note.txt", "LICENSES/MIT.txt")
PRIVATE_PATTERNS = ("*.gguf", "*.onnx", "*.safetensors", "*.pt", "*.bin", "*.part",
                    "board-pin.txt", "paired.py", "direct.py", ".env*", "*.pfx", "*.p12",
                    "*.pem", "*.key", "*.wav", "*.pcm", "*.log", "__pycache__", "*.pyc")


def copy(source, dest):
    if source.is_dir():
        shutil.copytree(source, dest, dirs_exist_ok=True,
                        ignore=shutil.ignore_patterns(*PRIVATE_PATTERNS))
    else:
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, dest)


def package(output, qt, ssh, qwen=None, polish=None):
    output.mkdir(parents=True, exist_ok=False)
    runtime = output / "runtime"
    python = Path(sys.base_prefix)
    for name in ("pythonw.exe", "python.exe", "python3.dll", "python312.dll",
                 "vcruntime140.dll", "vcruntime140_1.dll", "LICENSE.txt", "DLLs"):
        copy(python / name, runtime / name)
    shutil.copytree(python / "Lib", runtime / "Lib", ignore=shutil.ignore_patterns(
        "site-packages", *PRIVATE_PATTERNS, "test", "tests", "idlelib", "turtledemo", "tkinter"
    ))
    deps = runtime / "Lib/site-packages"
    for p in ssh.iterdir():
        if p.name != "bin" and not any(p.match(pattern) for pattern in PRIVATE_PATTERNS):
            copy(p, deps / p.name)
    for p in qt.iterdir():
        if p.name == "shiboken6" or p.name.endswith(".dist-info"):
            copy(p, deps / p.name)
    pyside = qt / "PySide6"
    modules = ("QtCore", "QtGui", "QtWidgets", "QtMultimedia", "QtNetwork")
    selected = {"__init__.py", "_config.py", "_git_pyside_version.py", "pyside6.abi3.dll", "qt.conf"}
    selected.update(m+".pyd" for m in modules)
    selected.update("Qt6"+m[2:]+".dll" for m in modules)
    selected.update({"Qt6OpenGL.dll", "d3dcompiler_47.dll", "opengl32sw.dll",
                     "avcodec-61.dll", "avformat-61.dll", "avutil-59.dll", "swresample-5.dll", "swscale-8.dll"})
    for p in pyside.iterdir():
        if p.name in selected or p.name.startswith(("msvcp140", "vcruntime140")):
            copy(p, deps / "PySide6" / p.name)
    for name in ("platforms", "multimedia", "styles"):
        copy(pyside / "plugins" / name, deps / "PySide6/plugins" / name)
    copy_client(output)
    if qwen:
        copy(qwen/"manifest.json", output/"qwen/manifest.json")
        for path in [qwen/"runtime/llama-server.exe", *(qwen/"runtime").glob("*.dll")]:
            copy(path, output/"qwen/runtime"/path.name)
    if polish:
        if not qwen:
            raise ValueError("--polish needs --qwen for llama.cpp")
        for name in ("system_prompt.txt", "LICENSE.txt", "NOTICE.md"):
            copy(polish/name, output/"polish-model"/name)
    # Keep Python isolated from globally installed packages and PATH.
    (runtime / "python312._pth").write_text(".\nDLLs\nLib\nLib/site-packages\n..\n", encoding="ascii")
    (output / "launch.pyw").write_text("from host.edge_speech.desktop import main\nraise SystemExit(main())\n", encoding="ascii")
    (output / "FZ3B-Transcribe.cmd").write_text(
        '@echo off\nstart "" "%~dp0runtime\\pythonw.exe" "%~dp0launch.pyw"\n', encoding="ascii"
    )
    write_archive(output, output.parent / (output.name + ".zip"))


def copy_client(output):
    for name in POLISH:
        copy(ROOT/"tools/r7_polish"/name, output/"tools/r7_polish"/name)
    for name in WINDOWS_MODULES:
        copy(APP / name, output / "host/edge_speech" / name)
    for name in NOTICES:
        copy(ROOT / name, output / name)
    copy(ROOT / "host/README.md", output / "README.md")


def write_archive(output, archive):
    # An existing portable directory may already have been paired or used for recording.
    files = [output / name for name in ("launch.pyw", "FZ3B-Transcribe.cmd", "README.md", *NOTICES)]
    files.extend(output / "host/edge_speech" / name for name in WINDOWS_MODULES)
    files.extend(output/"tools/r7_polish"/name for name in POLISH)
    for folder in ("runtime", "qwen", "polish-model"):
        for path in (output / folder).rglob("*"):
            if (path.is_file() and "__pycache__" not in path.parts
                    and not any(path.match(pattern, case_sensitive=False) for pattern in PRIVATE_PATTERNS)):
                files.append(path)
    with zipfile.ZipFile(archive, "x", zipfile.ZIP_DEFLATED, compresslevel=4) as z:
        for file in sorted(files):
            z.write(file, output.name + "/" + file.relative_to(output).as_posix())
    print(archive, archive.stat().st_size)


def refresh(output):
    launcher = output/"launch.pyw"
    if not launcher.is_file() or not (output/"runtime/python.exe").is_file():
        raise ValueError("Expected an existing Windows client")
    copy_client(output)
    staged = output.parent/(output.name+".new.zip")
    write_archive(output, staged)
    staged.replace(output.parent/(output.name+".zip"))


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("output", type=Path)
    cli.add_argument("--qt", type=Path, default=ROOT/"build/phase3-qt-deps")
    cli.add_argument("--ssh", type=Path)
    cli.add_argument("--refresh", action="store_true")
    cli.add_argument("--qwen", type=Path)
    cli.add_argument("--polish", type=Path)
    config = cli.parse_args()
    if config.refresh:
        refresh(config.output.resolve())
    elif config.ssh:
        package(config.output.resolve(), config.qt, config.ssh, config.qwen, config.polish)
    else:
        cli.error("--ssh is required to build a new package")
