"""Optional first-install and on-demand download of the pinned GGUF."""
import hashlib
from pathlib import Path
import shutil
import sys
from threading import Event
from urllib.request import Request, urlopen

from PySide6.QtCore import QLockFile, QThread, Signal
from PySide6.QtWidgets import (QApplication, QComboBox, QDialog, QHBoxLayout,
                               QLabel, QProgressBar, QPushButton, QVBoxLayout)
from .models import NEW_FILE, NEW_SHA

SIZE = 1417754496
REVISION = "cb88e5c04aa523699d26231276bc8c14653b893d"
SOURCES = ("hf-mirror.com", "huggingface.co")


def valid(path):
    if not path.is_file() or path.stat().st_size != SIZE:
        return False
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest() == NEW_SHA


def fetch(folder, host, cancel, progress):
    if host not in SOURCES:
        raise ValueError("下载来源无效")
    folder.mkdir(parents=True, exist_ok=True)
    target = folder / NEW_FILE
    part = target.with_suffix(".gguf.part")
    lock = QLockFile(str(part) + ".lock")
    lock.setStaleLockTime(0)
    if not lock.tryLock(0):
        raise RuntimeError("另一个窗口正在下载模型。")
    try:
        if valid(target):
            return True
        if part.is_symlink() or target.is_symlink():
            raise ValueError("模型文件路径不安全")
        offset = part.stat().st_size if part.exists() else 0
        if offset > SIZE:
            raise ValueError("临时文件过大，请检查 " + str(part))
        if shutil.disk_usage(folder).free < SIZE - offset:
            raise OSError("磁盘空间不足，请腾出约 1.42 GB。")
        url = (f"https://{host}/liangyue36/qwen3-1.7b-dictation-polish-GGUF/"
               f"resolve/{REVISION}/{NEW_FILE}")
        while offset < SIZE:
            if cancel.is_set():
                return False
            request = Request(url, headers={"User-Agent": "FZ3B-Transcribe/3.0",
                                           "Range": f"bytes={offset}-", "Accept-Encoding": "identity"})
            with urlopen(request, timeout=25) as response:
                if not response.geturl().startswith("https://"):
                    raise ValueError("需要 HTTPS 下载地址")
                if response.status == 200:
                    offset = 0
                elif response.status != 206 or not response.headers.get("Content-Range", "").startswith(
                        f"bytes {offset}-"):
                    raise ValueError("服务器返回的分段位置不正确")
                start = offset
                with part.open("ab" if offset else "wb") as out:
                    while not cancel.is_set():
                        chunk = response.read(256 * 1024)
                        if not chunk:
                            break
                        if offset + len(chunk) > SIZE:
                            raise ValueError("下载长度超出预期")
                        out.write(chunk)
                        offset += len(chunk)
                        progress(offset)
                if cancel.is_set():
                    return False
                if offset == start or (response.status == 200 and offset != SIZE):
                    raise IOError("下载中断，请重试")
        if not valid(part):
            part.unlink()
            raise ValueError("SHA-256 校验失败，未启用该文件。请更换来源重试。")
        if cancel.is_set():
            return False
        part.replace(target)
        return True
    finally:
        lock.unlock()


class Transfer(QThread):
    progress = Signal(int)

    def __init__(self, folder, host):
        super().__init__()
        self.folder, self.host = folder, host
        self.cancel = Event()
        self.ok = False
        self.error = ""

    def run(self):
        try:
            self.ok = fetch(self.folder, self.host, self.cancel, self.progress.emit)
        except Exception as exc:
            self.error = str(exc)


class ModelDialog(QDialog):
    def __init__(self, folder, parent=None):
        super().__init__(parent)
        self.folder = folder
        self.task = None
        self.setWindowTitle("FZ3B V3.0 · 下载本地整理模型")
        self.setMinimumWidth(500)
        layout = QVBoxLayout(self)
        layout.addWidget(QLabel("是否联网下载 Qwen3-1.7B 听写整理模型？"))
        layout.addWidget(QLabel("约 1.42 GB（1.32 GiB），下载后可离线整理。不会上传录音或文字。\n"
                               "跳过后仍可转写，以后可在客户端点击「下载整理模型」。"))
        self.sources = QComboBox()
        self.sources.addItems(["第三方镜像 · hf-mirror.com", "Hugging Face 原站 · huggingface.co"])
        layout.addWidget(self.sources)
        self.status = QLabel("保存位置  " + str(folder))
        self.status.setWordWrap(True)
        layout.addWidget(self.status)
        self.bar = QProgressBar()
        self.bar.setRange(0, 1000)
        layout.addWidget(self.bar)
        row = QHBoxLayout()
        layout.addLayout(row)
        self.skip = QPushButton("暂不下载")
        self.skip.setDefault(True)
        self.skip.clicked.connect(self.reject)
        self.start = QPushButton("同意并下载")
        self.start.setAutoDefault(False)
        self.start.clicked.connect(self.download)
        row.addWidget(self.skip)
        row.addWidget(self.start)

    def download(self):
        self.start.setEnabled(False)
        self.sources.setEnabled(False)
        self.skip.setText("暂停并退出")
        self.status.setText("正在连接下载源…")
        self.task = Transfer(self.folder, SOURCES[self.sources.currentIndex()])
        self.task.progress.connect(self.update_progress)
        self.task.finished.connect(self.done_transfer)
        self.task.start()

    def update_progress(self, size):
        self.bar.setValue(size * 1000 // SIZE)
        self.status.setText("正在校验 SHA-256…" if size == SIZE else
                            f"已下载 {size/1e6:.1f} / {SIZE/1e6:.1f} MB")

    def done_transfer(self):
        if self.task.ok:
            self.accept()
        elif self.task.cancel.is_set():
            super().reject()
        else:
            self.status.setText("暂未下载成功。可切换来源或稍后重试。\n" + self.task.error)
            self.start.setText("重试下载")
            self.start.setEnabled(True)
            self.sources.setEnabled(True)
            self.skip.setText("暂不下载")

    def reject(self):
        if self.task and self.task.isRunning():
            self.task.cancel.set()
            self.status.setText("正在暂停，已下载的部分将保留…")
            return
        super().reject()


if __name__ == "__main__":
    folder = Path(__file__).resolve().parents[2] / "polish-model"
    if not valid(folder / NEW_FILE):
        app = QApplication(sys.argv)
        ModelDialog(folder).exec()
