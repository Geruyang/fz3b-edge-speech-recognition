from zipfile import ZipFile

from tools.package_desktop import POLISH, WINDOWS_MODULES, copy_client, write_archive


def test_refresh_does_not_publish_workstation_files(tmp_path):
    output = tmp_path / "client"
    copy_client(output)
    expected = {"README.md", "launch.pyw", "FZ3B-Transcribe.cmd", "runtime/python.exe",
                "LICENSE", "THIRD_PARTY.md", "LICENSES/LGPL-3.0-only.txt", "LICENSES/GPL-3.0-only.txt",
                "LICENSES/GPL-2.0-only.txt", "LICENSES/Linux-syscall-note.txt", "LICENSES/MIT.txt",
                "qwen/manifest.json", *("host/edge_speech/" + name for name in WINDOWS_MODULES)}
    expected.add("LICENSES/llama-LICENSE.txt")
    expected.update("tools/r7_polish/" + name for name in POLISH)
    private = {"board-pin.txt", "paired.py", "host/edge_speech/direct.py", "runtime/.env",
               "runtime/Lib/local.pem", "runtime/identity.PFX", "qwen/sample.wav",
               "qwen/legacy.gguf", "polish-model/new.GGUF", "polish-model/new.gguf.part"}
    for name in expected | private:
        path = output / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.touch()
    archive = tmp_path / "client.zip"
    write_archive(output, archive)
    with ZipFile(archive) as bundle:
        assert set(bundle.namelist()) == {"client/" + name for name in expected}
