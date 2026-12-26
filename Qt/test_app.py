"""Uses the real window without showing it. Run with: python build.py test"""
import os
import sys
import tempfile
import time
from pathlib import Path

os.environ["QT_QPA_PLATFORM"] = "offscreen"
temporary = tempfile.TemporaryDirectory(prefix="localTex-app-tests-", ignore_cleanup_errors=True) if sys.version_info >= (3, 10) else tempfile.TemporaryDirectory()
os.environ["LOCALTEX_CACHE"] = str(Path(temporary.name, "cache"))

from PySide6.QtCore import QSettings, Qt, QUrl
from PySide6.QtGui import QImage, QTextCursor
from PySide6.QtTest import QTest
from PySide6.QtWidgets import QApplication

import app as localtex
import core

failures = 0


def check(condition, name):
    global failures
    print("ok   " if condition else "FAIL ", name, flush=True)
    failures += not condition


def wait(condition, seconds=20):
    end = time.monotonic() + seconds
    while not condition() and time.monotonic() < end:
        QTest.qWait(20)
    return condition()


folder = Path(temporary.name, "project")
(folder / "parts").mkdir(parents=True)
PAGE = "\\documentclass{article}\n\\begin{document}\nHello\n\\input{parts/a}\n\\newpage More\\newpage End\n\\end{document}\n"
main, part = folder / "main.tex", folder / "parts" / "a.tex"
main.write_bytes(PAGE.replace("\n", "\r\n").encode())
part.write_bytes("a\u00a0b\n".encode())
QImage(40, 30, QImage.Format_RGB32).save(str(folder / "p.png"))

qt = QApplication(sys.argv)
answers = []
localtex.Window.ask = lambda self, text, detail, buttons: answers.pop(0)
window = localtex.Window(QSettings(str(Path(temporary.name, "settings.ini")), QSettings.IniFormat))
window.show()
check(window.preview.currentWidget() is window.empty, "shows the logo when there is no PDF")
if len(sys.argv) > 1:
    window.grab().save(sys.argv[1] + "-empty.png")
window.open(folder)
editor = window.editor
check(window.main == main and editor.document_.path == main, "opens the folder's main file")
# The first compile on a new computer downloads LaTeX packages.
check(wait(lambda: window.pdf.has_pdf and not window.process, 300) and window.pdf.pdf.pageCount() == 3, "compiles and shows the PDF")
check(window.status.text().startswith("Compiled in"), "says how long it took")
QTest.qWait(500)
check(not window.process, "compiling doesn't set off another compile")

window.pdf.verticalScrollBar().setValue(300)
window.show_file(part)
editor.moveCursor(QTextCursor.End)
QTest.keyClicks(editor, "\\badcommand")
check(window.isWindowModified() and window.files.edited == {core.path_key(part)}, "marks unsaved edits")
QTest.keyClick(editor, Qt.Key_S, Qt.ControlModifier)
if not window.process:
    window.save()  # shortcuts need an active window, which some test systems don't have
check(part.read_bytes() == "a\u00a0b\n\\badcommand".encode() and not window.isWindowModified(), "saves, keeping special spaces")
check(wait(lambda: window.issues and not window.process) and not window.log.isHidden(), "saving compiles, and errors open the messages")
check(window.pdf.has_pdf and "last PDF" in window.status.text(), "keeps showing the last PDF")
window.show_file(main)
window.log.anchorClicked.emit(QUrl("0"))
check(editor.document_.path == part and editor.textCursor().selectedText() == "\\badcommand", "clicking an error goes to its line")

editor.toggle_comment()
check(editor.document_.text == "a\u00a0b\n% \\badcommand", "comments a line")
editor.undo()
check(editor.document_.text == "a\u00a0b\n\\badcommand" and not window.isWindowModified(), "undo")
part.write_bytes(b"Changed elsewhere.\n")
check(wait(lambda: editor.document_.text == "Changed elsewhere.\n"), "reloads a file another app changed")
check(wait(lambda: not window.process and window.log.isHidden() and window.status.text().startswith("Compiled")), "and compiles it")
check(window.pdf.verticalScrollBar().value() == 300, "a new PDF keeps the scroll position")

QTest.keyClicks(editor, "mine ")
part.write_bytes(b"Theirs.\n")
os.utime(part, (1, 1))
QTest.qWait(600)
check("mine " in editor.document_.text and "Theirs" not in editor.document_.text, "never replaces unsaved edits")
answers.append("Cancel")
window.save()
check(part.read_bytes() == b"Theirs.\n", "asks before replacing another app's changes")
answers.append("Reload")
window.save()
check(editor.document_.text == "Theirs.\n" and not answers, "can take the other app's version")

window.show_file(main)
window.find_bar.find_text.setText("hello")
window.find_bar.replace_text.setText("Hello hello")
window.find_bar.replace_all()
check(editor.document_.text == PAGE.replace("Hello", "Hello hello"), "replaces all, once each")
window.save()
check(main.read_bytes() == PAGE.replace("Hello", "Hello hello").replace("\n", "\r\n").encode(), "keeps Windows line ends")
wait(lambda: not window.process)

# Uses a harmless program in place of a terminal, which writes down the folder it was started in.
note = Path(temporary.name, "note.txt")
core.terminal_command = lambda where: (sys.executable, ["-c", "import os, sys; open(sys.argv[1], 'w').write(os.getcwd())", str(note)])
window.open_terminal(folder / "parts")
check(wait(lambda: note.exists() and note.read_text()) and core.path_key(note.read_text()) == core.path_key(folder / "parts"), "opens a terminal in the right folder")

window.show_file(folder / "p.png")
check(not window.picture.pixmap().isNull() and editor.document_ is None, "shows a picture")
window.show_file(core.pdf_for(main))
check(window.other_pdf.has_pdf, "shows a PDF from the file list")
window.show_file(main)
before = window.pdf.horizontalScrollBar().maximum()
window.pdf.zoom(2)
check(window.pdf.horizontalScrollBar().maximum() > before, "zooms the PDF")
if len(sys.argv) > 1:
    window.pdf.setZoomMode(localtex.QPdfView.ZoomMode.FitToWidth)
    QTest.qWait(500)
    window.grab().save(sys.argv[1])

window.compile()
window.stop()
QTest.qWait(200)
check(not window.process and window.status.text() == "Stopped", "stops a compile")
QTest.keyClicks(editor, "x")
answers.append("Cancel")
check(not window.close() and window.isVisible(), "closing asks about unsaved edits")
answers.append("Don't Save")
check(window.close() and main.read_bytes().startswith(b"\\doc"), "can close without saving")

print("All window tests passed." if not failures else f"{failures} failed.", flush=True)
sys.stdout.flush()
os._exit(bool(failures))  # skips Qt's teardown order, which isn't what is being tested
