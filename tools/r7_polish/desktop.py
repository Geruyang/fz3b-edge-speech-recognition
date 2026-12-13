from itertools import count
from threading import Thread
from PySide6.QtWidgets import (QApplication, QDialog, QHBoxLayout, QLabel,
                               QPushButton, QTextEdit, QVBoxLayout)
from .download import ModelDialog, SIZE
from tools.r7_polish.engine import TechnicalQwen
from tools.r7_polish.audio import SpeechConnection


class PolishMixin:
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.r7_connection = SpeechConnection(self.r7_connection.connector)
        self.pass_count = 0
        if self.qwen:
            self.qwen = TechnicalQwen(self.qwen.folder)
            self.copy.setText("复制结果")
            self.text.setAccessibleName("语音转写结果")
            self.polish_button.setText("整理")
            self.polish_button.setToolTip("对当前结果再整理一次，原稿单独保留")
            self.compare.setText("对照原稿")
            self.auto_polish.setText(f"转写后用本地 {self.qwen.label} 整理")
            self.review = QPushButton("查看模型建议")
            self.review.clicked.connect(self.view_suggestion)
            row = self.layout().itemAt(self.layout().count() - 1).layout()
            row.insertWidget(row.indexOf(self.compare) + 1, self.review)
            self.clear_review()

            path = self.qwen.model_path
            if not self.qwen.legacy and (not path.is_file() or path.stat().st_size != SIZE):
                self.set_download_mode(True)

    def set_download_mode(self, needed):
        self.needs_model = needed
        self.auto_polish.setChecked(not needed)
        self.auto_polish.setEnabled(not needed)
        self.polish_button.setText("下载整理模型" if needed else "整理")
        self.polish_button.setToolTip("选择来源并确认下载" if needed else "对当前结果再整理一次，原稿单独保留")
        self.controls()

    def controls(self):
        super().controls()
        if getattr(self, "needs_model", False):
            self.polish_button.setEnabled(not self.busy and not self.polishing and self.spool is None)

    def show_polish_error(self, message):
        super().show_polish_error(message)
        if not self.qwen.legacy and self.qwen.model_path.name in message:
            self.set_download_mode(True)

    def clear_review(self):
        self.suggestion = ""
        if self.qwen:
            self.review.setEnabled(False)

    def start_worker(self, blocks):
        self.clear_review()
        super().start_worker(blocks)

    def finish_result(self, text, samples):
        self.clear_review()
        self.pass_count = 0
        self.polished_text = ""
        super().finish_result(text, samples)

    def request_polish(self):
        if getattr(self, "needs_model", False):
            if not ModelDialog(self.qwen.assets, self).exec():
                return
            self.set_download_mode(False)
            self.set_status("模型已就绪，已启用本地整理")
        if self.polishing:
            self.qwen.close()
            self.set_status("正在取消整理，当前结果保留")
            return
        source = self.polished_text or self.final_text
        if self.busy or not source:
            return
        self.clear_review()
        self.qwen.cancel.clear()
        self.polishing = True
        self.polish_button.setText("取消整理")
        self.set_status(f"正在对当前结果进行第 {self.pass_count+1} 次整理")
        self.controls()

        def run():
            try:
                result, info = self.qwen.polish(source)
                self.polished.emit(result, info)
            except Exception as exc:
                self.polish_error.emit("已取消整理" if self.qwen.cancel.is_set() else str(exc))

        Thread(target=run, daemon=True).start()

    def polishing_finished(self):
        self.polishing = False
        self.polish_button.setText("整理")
        self.controls()

    def save_polished(self, text, info):
        if self.qwen.cancel.is_set():
            self.show_polish_error("已取消整理")
            return
        previous = self.polished_text or self.final_text
        if not text.strip():
            self.show_polish_error("整理结果为空，已保留当前文字")
            return
        self.pass_count += 1
        self.polished_text = text if text != self.final_text else ""
        self.text.setPlainText(text)
        self.polishing_finished()
        self.suggestion = info.get("suggestion", "")
        self.review.setEnabled(bool(self.suggestion))
        outcome = f"第 {self.pass_count} 次整理完成"
        if previous != text:
            try:
                self.text_path.with_suffix(".整理.txt").write_text(text+"\n", encoding="utf-8")
            except OSError as exc:
                self.set_status(f"主框已更新，保存失败，请复制结果。{exc}", True)
                return
            outcome += " · 已更新主框和整理稿"
        else:
            outcome += " · 本轮无改动"
        counts = (f"规则修复 {info['rules']} 段 · {self.qwen.label} 改动 {info['changed']} 段，"
                  f"其中部分采纳 {info.get('partial', 0)} 段，未改 {info['unchanged']} 段，整段保留 {info['rejected']} 段")
        if self.suggestion:
            outcome += " · 可点「查看模型建议」复核"
        if info["reasons"]:
            counts += "（" + "、".join(f"{k} {n}" for k, n in info["reasons"].items()) + "）"
        self.set_status(f"{outcome}（{info['total_s']:.2f} 秒）\n{counts}")

    def view_suggestion(self):
        if not self.suggestion:
            return
        dialog = QDialog(self)
        dialog.setWindowTitle("复核模型建议")
        dialog.resize(940, 540)
        layout = QVBoxLayout(dialog)
        layout.addWidget(QLabel("右侧包含未经采纳的改动，可能漏句或改错数字、姓名。请核对后复制或另存。"))
        panes = QHBoxLayout()
        layout.addLayout(panes)
        def pane(title, value, editable=False):
            column = QVBoxLayout()
            column.addWidget(QLabel(title))
            field = QTextEdit()
            field.setAcceptRichText(False)
            field.setPlainText(value)
            field.setReadOnly(not editable)
            column.addWidget(field)
            panes.addLayout(column)
            return field

        pane("自动整理稿" if self.polished_text else "原稿", self.polished_text or self.final_text)
        editor = pane("模型建议（可编辑）", self.suggestion, True)
        actions = QHBoxLayout()
        layout.addLayout(actions)
        message = QLabel()
        message.setWordWrap(True)
        actions.addWidget(message, 1)
        copy = QPushButton("复制右侧文字")
        copy.clicked.connect(lambda: QApplication.clipboard().setText(editor.toPlainText()))
        actions.addWidget(copy)
        save = QPushButton("另存复核稿")
        actions.addWidget(save)

        def save_review():
            draft = editor.toPlainText().strip()
            if not draft:
                message.setText("请先输入文字。")
                return
            for i in count(1):
                suffix = "" if i == 1 else f"-{i}"
                dest = self.text_path.with_suffix(f".复核{suffix}.txt")
                try:
                    with dest.open("x", encoding="utf-8") as stream:
                        stream.write(draft + "\n")
                except FileExistsError:
                    continue
                except OSError as exc:
                    message.setText(f"另存失败，请复制文字。{exc}")
                else:
                    message.setText(f"已保存到原稿旁的 {dest.name}")
                return

        save.clicked.connect(save_review)
        dialog.exec()
        dialog.deleteLater()
