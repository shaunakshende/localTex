"""localTex for Ubuntu and Windows: files on the left, text in the middle, PDF on the right."""
import html
import os
import re
import sys
import time
from pathlib import Path

from PySide6.QtCore import QBuffer, QByteArray, QDir, QEvent, QFileSystemWatcher, QProcess, QRect, QSettings, QSize, Qt, QTimer, QUrl, Signal
from PySide6.QtGui import (QAction, QColor, QDesktopServices, QFont, QFontDatabase, QIcon, QKeySequence, QPainter, QPixmap,
                           QSyntaxHighlighter, QTextCharFormat, QTextCursor, QTextDocument)
from PySide6.QtPdf import QPdfDocument
from PySide6.QtPdfWidgets import QPdfView
from PySide6.QtWidgets import (QApplication, QCheckBox, QComboBox, QFileDialog, QFileSystemModel, QHBoxLayout, QLabel, QLineEdit,
                               QMainWindow, QMenu, QMessageBox, QPlainTextDocumentLayout, QPlainTextEdit, QPushButton, QSizePolicy,
                               QSplitter, QStackedWidget, QTextBrowser, QToolButton, QTreeView, QVBoxLayout, QWidget)

import core

ICON = str(Path(__file__).with_name("icon.png"))


class Colors(QSyntaxHighlighter):
    # Later rules win. The colors are readable on both light and dark backgrounds.
    RULES = [(re.compile(pattern), group, QColor(color)) for pattern, group, color in [
        (r"(?<!\\)\$[^$\n]+\$", 0, "#2e9e4f"),
        (r"[{}\[\]]", 0, "#8a8a8a"),
        (r"\\(?:[A-Za-z@]+\*?|[^A-Za-z@\s])", 0, "#3b82f6"),
        (r"\\(?:begin|end)\{([^}\n]*)\}", 1, "#a855f7"),
        (r"(?<!\\)(?:\\\\)*(%.*)", 1, "#8a8a8a"),
    ]]

    def highlightBlock(self, text):
        text = re.sub(r"[\U00010000-\U0010ffff]", "xx", text)  # Qt counts these as two characters
        for pattern, group, color in self.RULES:
            for match in pattern.finditer(text):
                style = QTextCharFormat()
                style.setForeground(color)
                self.setFormat(match.start(group), match.end(group) - match.start(group), style)


class Document:
    """An open file. Its text, undo history and position are kept while another file is showing."""

    def __init__(self, path, font):
        self.path = Path(path)
        self.date = core.modified(path)
        file = core.TextFile.read(path)
        self.encoding, self.newline = file.encoding, file.newline
        self.qt = QTextDocument()
        self.qt.setDocumentLayout(QPlainTextDocumentLayout(self.qt))
        self.qt.setDefaultFont(font)
        self.qt.setPlainText(file.text)
        self.qt.setModified(False)
        self.colors = Colors(self.qt) if self.path.suffix.lower() in core.LATEX else None
        self.position = (0, 0, 0)  # selection start, selection end, scroll

    @property
    def text(self):
        # toPlainText() would turn non-breaking spaces into ordinary ones.
        return self.qt.toRawText().replace("\u2029", "\n")

    @property
    def edited(self):
        return self.qt.isModified()

    @property
    def changed_on_disk(self):
        return core.modified(self.path) != self.date

    def save(self):
        self.encoding = core.TextFile(self.text, self.encoding, self.newline).write(self.path)
        self.date = core.modified(self.path)
        self.qt.setModified(False)

    def reload(self):
        """Takes the version on disk. Returns False if the text was already the same."""
        date, file = core.modified(self.path), core.TextFile.read(self.path)
        self.date, self.encoding, self.newline = date, file.encoding, file.newline
        changed = file.text != self.text
        if changed:
            self.qt.setPlainText(file.text)
        self.qt.setModified(False)
        return changed


class LineNumbers(QWidget):
    def __init__(self, editor):
        super().__init__(editor)
        self.editor = editor

    def paintEvent(self, event):
        self.editor.paint_numbers(event)


class Editor(QPlainTextEdit):
    # Qt gives some of these keys another meaning inside text on Linux.
    APP_KEYS = {Qt.Key_E, Qt.Key_L, Qt.Key_R, Qt.Key_Slash}

    def __init__(self):
        super().__init__()
        self.document_ = None
        self.numbers = LineNumbers(self)
        self.setFrameShape(QPlainTextEdit.NoFrame)
        self.blockCountChanged.connect(lambda _: self.layout_numbers())
        self.updateRequest.connect(self.scroll_numbers)
        self.cursorPositionChanged.connect(self.numbers.update)
        self.setAccessibleName("LaTeX source")

    def event(self, event):
        if event.type() == QEvent.ShortcutOverride and event.modifiers() == Qt.ControlModifier and event.key() in self.APP_KEYS:
            event.ignore()
            return True
        return super().event(event)

    def show_document(self, new):
        if self.document_:
            self.document_.position = self.position()
        self.document_ = new
        if new:
            self.setDocument(new.qt)
            self.setFont(new.qt.defaultFont())
            self.setTabStopDistance(4 * self.fontMetrics().horizontalAdvance(" "))
            self.layout_numbers()
            self.restore(new.position)
            self.setFocus()

    def position(self):
        cursor = self.textCursor()
        return cursor.anchor(), cursor.position(), self.verticalScrollBar().value()

    def restore(self, position):
        end = self.document().characterCount() - 1
        cursor = self.textCursor()
        cursor.setPosition(min(position[0], end))
        cursor.setPosition(min(position[1], end), QTextCursor.KeepAnchor)
        self.setTextCursor(cursor)
        self.verticalScrollBar().setValue(position[2])

    def reload(self, document):
        position = self.position()
        if document.reload() and document is self.document_:
            self.restore(position)

    def go_to_line(self, line):
        block = self.document().findBlockByNumber(max(line, 1) - 1)
        cursor = QTextCursor(block if block.isValid() else self.document().lastBlock())
        cursor.movePosition(QTextCursor.EndOfBlock, QTextCursor.KeepAnchor)
        self.setTextCursor(cursor)
        self.centerCursor()
        self.setFocus()

    def toggle_comment(self):
        cursor, document = self.textCursor(), self.document()
        start, end = cursor.selectionStart(), cursor.selectionEnd()
        first, last = document.findBlock(start), document.findBlock(end)
        if end > start and end == last.position():
            last = last.previous()  # the selection stops before this line
        cursor.setPosition(first.position())
        cursor.setPosition(last.position() + last.length() - 1, QTextCursor.KeepAnchor)
        old = cursor.selectedText().split("\u2029")
        cursor.insertText("\n".join(core.toggle_comment(old)))
        cursor.setPosition(first.position(), QTextCursor.KeepAnchor)
        self.setTextCursor(cursor)

    # Line numbers

    def number_width(self):
        return 20 + self.fontMetrics().horizontalAdvance("9") * max(3, len(str(self.blockCount())))

    def layout_numbers(self):
        self.setViewportMargins(self.number_width(), 0, 0, 0)
        area = self.contentsRect()
        self.numbers.setGeometry(QRect(area.left(), area.top(), self.number_width(), area.height()))
        self.numbers.update()

    def resizeEvent(self, event):
        super().resizeEvent(event)
        self.layout_numbers()

    def scroll_numbers(self, area, dy):
        self.numbers.scroll(0, dy) if dy else self.numbers.update(0, area.y(), self.numbers.width(), area.height())

    def paint_numbers(self, event):
        painter = QPainter(self.numbers)
        painter.fillRect(event.rect(), self.palette().base())
        painter.setFont(self.font())
        block, current = self.firstVisibleBlock(), self.textCursor().blockNumber()
        while block.isValid():
            box = self.blockBoundingGeometry(block).translated(self.contentOffset())
            if box.top() > event.rect().bottom():
                break
            color = self.palette().text().color()
            color.setAlphaF(1.0 if block.blockNumber() == current else 0.4)
            painter.setPen(color)
            painter.drawText(0, int(box.top()), self.numbers.width() - 10, self.fontMetrics().height(), Qt.AlignRight, str(block.blockNumber() + 1))
            block = block.next()


class FindBar(QWidget):
    def __init__(self, editor):
        super().__init__()
        self.editor = editor
        self.find_text, self.replace_text = QLineEdit(placeholderText="Find"), QLineEdit(placeholderText="Replace with")
        row = QHBoxLayout(self)
        row.setContentsMargins(6, 4, 6, 4)
        row.addWidget(self.find_text)
        for label, action in [("Previous", lambda: self.find(True)), ("Next", self.find)]:
            self.button(row, label, action)
        row.addWidget(self.replace_text)
        for label, action in [("Replace", self.replace), ("Replace All", self.replace_all), ("Close", self.close_bar)]:
            self.button(row, label, action)
        self.find_text.returnPressed.connect(self.find)
        self.hide()

    def button(self, row, label, action):
        button = QPushButton(label)
        button.clicked.connect(lambda _=False: action())
        row.addWidget(button)

    def open(self):
        selected = self.editor.textCursor().selectedText()
        if selected and "\u2029" not in selected:
            self.find_text.setText(selected)
        self.show()
        self.find_text.setFocus()
        self.find_text.selectAll()

    def close_bar(self):
        self.hide()
        self.editor.setFocus()

    def keyPressEvent(self, event):
        self.close_bar() if event.key() == Qt.Key_Escape else super().keyPressEvent(event)

    def find(self, backward=False):
        text = self.find_text.text()
        flags = QTextDocument.FindBackward if backward else QTextDocument.FindFlags()
        if not text or self.editor.find(text, flags):
            return
        start = self.editor.textCursor()
        around = QTextCursor(start)
        around.movePosition(QTextCursor.End if backward else QTextCursor.Start)
        self.editor.setTextCursor(around)
        if not self.editor.find(text, flags):
            self.editor.setTextCursor(start)
            QApplication.beep()

    def replace(self):
        cursor, text = self.editor.textCursor(), self.find_text.text()
        if text and cursor.selectedText().lower() == text.lower():
            cursor.insertText(self.replace_text.text())
        self.find()

    def replace_all(self):
        text, document = self.find_text.text(), self.editor.document()
        if not text:
            return
        edit = QTextCursor(document)
        edit.beginEditBlock()  # one undo step
        match = document.find(text, 0)
        while not match.isNull():
            match.insertText(self.replace_text.text())
            match = document.find(text, match)
        edit.endEditBlock()


class PdfView(QPdfView):
    def __init__(self):
        super().__init__()
        self.setPageMode(QPdfView.PageMode.MultiPage)
        self.setZoomMode(QPdfView.ZoomMode.FitToWidth)
        self.shown = self.buffer = None
        self.pdf = QPdfDocument(self)
        self.setDocument(self.pdf)

    @property
    def has_pdf(self):
        return self.pdf.pageCount() > 0

    def show_file(self, path):
        """If this is a new version of the PDF showing, the position and zoom stay the same."""
        try:
            data = Path(path).read_bytes() if path else b""
        except OSError:
            data = b""
        keep = (self.verticalScrollBar().value(), self.horizontalScrollBar().value()) if self.shown == path and self.has_pdf else None
        old, old_buffer = self.pdf, self.buffer
        # Read into memory, so the next compile can replace the file (Windows locks open files).
        pdf, buffer = QPdfDocument(self), QBuffer(self)
        buffer.setData(QByteArray(data))
        buffer.open(QBuffer.ReadOnly)
        if data:
            pdf.load(buffer)
        self.shown, self.pdf, self.buffer = path, pdf, buffer
        self.setDocument(pdf)
        old.deleteLater()
        if old_buffer:
            old_buffer.deleteLater()
        if keep:
            self.verticalScrollBar().setValue(keep[0])
            self.horizontalScrollBar().setValue(keep[1])

    def zoom(self, factor):
        if self.zoomMode() != QPdfView.ZoomMode.Custom and self.has_pdf:
            points = self.pdf.pagePointSize(0).width()
            margins = self.documentMargins()
            width = self.viewport().width() - margins.left() - margins.right()
            self.setZoomFactor(width / (points * self.logicalDpiX() / 72))
            self.setZoomMode(QPdfView.ZoomMode.Custom)
        self.setZoomFactor(min(max(self.zoomFactor() * factor, 0.1), 10))

    def wheelEvent(self, event):
        if event.modifiers() & Qt.ControlModifier and event.angleDelta().y():
            self.zoom(1.1 if event.angleDelta().y() > 0 else 1 / 1.1)
        else:
            super().wheelEvent(event)


class Files(QFileSystemModel):
    """The project's files, with a dot after names that have unsaved edits."""
    edited = frozenset()

    def data(self, index, role=Qt.DisplayRole):
        value = super().data(index, role)
        if role == Qt.DisplayRole and self.edited and core.path_key(self.filePath(index)) in self.edited:
            return value + " •"
        return value

    def set_edited(self, keys):
        changed, self.edited = self.edited ^ keys, keys
        for key in changed:
            index = self.index(key)
            self.dataChanged.emit(index, index)


class Window(QMainWindow):
    def __init__(self, settings):
        super().__init__()
        self.settings = settings
        self.folder = self.main = self.process = None
        self.documents, self.mains, self.compiled = {}, [], {}
        self.compile_again = False
        self.font_ = QFontDatabase.systemFont(QFontDatabase.FixedFont)
        self.font_.setPointSize(11)
        self.watcher = QFileSystemWatcher(self)
        self.pause = QTimer(self, singleShot=True, interval=300)
        self.pause.timeout.connect(self.files_changed)
        self.watcher.fileChanged.connect(lambda _: self.pause.start())
        self.watcher.directoryChanged.connect(lambda _: self.pause.start())
        self.build_window()
        self.build_menus()
        self.update_title()

    def build_window(self):
        self.files = Files(self)
        self.files.setFilter(QDir.AllEntries | QDir.NoDotAndDotDot)
        self.tree = QTreeView()
        self.tree.setModel(self.files)
        self.tree.setHeaderHidden(True)
        self.tree.setFrameShape(QTreeView.NoFrame)
        for column in (1, 2, 3):
            self.tree.hideColumn(column)
        self.tree.sortByColumn(0, Qt.AscendingOrder)
        self.tree.clicked.connect(self.file_chosen)
        self.tree.activated.connect(self.file_chosen)
        self.tree.setContextMenuPolicy(Qt.CustomContextMenu)
        self.tree.customContextMenuRequested.connect(self.file_menu)

        about = QToolButton(text="localTex", icon=QIcon(ICON), iconSize=QSize(26, 26), autoRaise=True, toolTip="About localTex")
        about.setToolButtonStyle(Qt.ToolButtonTextBesideIcon)
        about.clicked.connect(lambda: QMessageBox.about(self, "About localTex", "<b>localTex</b><br>A small LaTeX editor with a live PDF."))
        self.side = QWidget()
        column = QVBoxLayout(self.side)
        column.setContentsMargins(0, 0, 0, 4)
        column.addWidget(self.tree)
        column.addWidget(about)

        self.editor = Editor()
        self.find_bar = FindBar(self.editor)
        text = QWidget()
        column = QVBoxLayout(text)
        column.setContentsMargins(0, 0, 0, 0)
        column.setSpacing(0)
        column.addWidget(self.find_bar)
        column.addWidget(self.editor)
        self.picture = QLabel(alignment=Qt.AlignCenter)
        self.picture.setSizePolicy(QSizePolicy.Ignored, QSizePolicy.Ignored)
        self.other_pdf = PdfView()
        self.middle = QStackedWidget()
        for widget in (self.picture, text, self.other_pdf):
            self.middle.addWidget(widget)
        self.text_page = text

        self.pdf = PdfView()
        self.message = QLabel("Open a folder that contains a .tex file.", alignment=Qt.AlignCenter, wordWrap=True)
        self.preview = QStackedWidget()
        logo = QLabel(alignment=Qt.AlignCenter)
        logo.setPixmap(QPixmap(ICON).scaled(112, 112, Qt.KeepAspectRatio, Qt.SmoothTransformation))
        self.empty = QWidget()  # the logo and a message, shown when there is no PDF
        column = QVBoxLayout(self.empty)
        column.addStretch()
        column.addWidget(logo)
        column.addWidget(self.message)
        column.addStretch()
        self.preview.addWidget(self.empty)
        self.preview.addWidget(self.pdf)
        self.log = QTextBrowser()
        self.log.setOpenLinks(False)
        self.log.setAccessibleName("Compile messages")
        self.log.anchorClicked.connect(lambda url: self.go_to_issue(self.issues[int(url.toString())]))
        self.log.hide()
        self.issues = []
        right = QSplitter(Qt.Vertical)
        right.addWidget(self.preview)
        right.addWidget(self.log)
        right.setSizes([700, 300])

        self.panes = QSplitter()
        for widget in (self.side, self.middle, right):
            self.panes.addWidget(widget)
        self.panes.setChildrenCollapsible(False)
        for index, stretch in enumerate((0, 1, 1)):
            self.panes.setStretchFactor(index, stretch)
        self.setCentralWidget(self.panes)
        self.resize(1360, 860)
        self.panes.setSizes([190, 585, 585])

        self.main_menu = QComboBox(toolTip="The file to compile", sizeAdjustPolicy=QComboBox.AdjustToContents)
        self.main_menu.activated.connect(self.choose_main)
        self.compile_button = QPushButton("Compile", toolTip="Save and compile (Ctrl+R)")
        self.compile_button.clicked.connect(lambda: self.stop() if self.process else self.compile())
        self.auto = QCheckBox("Auto", toolTip="Compile when a file is saved, here or in another app")
        self.auto.setChecked(self.settings.value("autoCompile", True, bool))
        self.auto.toggled.connect(lambda on: self.settings.setValue("autoCompile", on))
        bar = self.addToolBar("Main")
        bar.setObjectName("main")
        bar.setMovable(False)
        space = QWidget()
        space.setSizePolicy(QSizePolicy.Expanding, QSizePolicy.Preferred)
        for widget in (space, self.main_menu, self.compile_button, self.auto):
            bar.addWidget(widget)
        for label, action in (("Messages", self.toggle_log), ("Export PDF", self.export)):
            button = QToolButton(text=label)
            button.clicked.connect(lambda _=False, action=action: action())
            bar.addWidget(button)
        self.status = QLabel()
        self.statusBar().addWidget(self.status)
        self.fill_main_menu()
        for key, restore in (("geometry", self.restoreGeometry), ("panes", self.panes.restoreState)):
            if self.settings.value(key):
                restore(self.settings.value(key))

    def build_menus(self):
        def menu(title, items):
            here = self.menuBar().addMenu(title)
            for item in items:
                if item is None:
                    here.addSeparator()
                    continue
                action = QAction(item[0], self)
                action.triggered.connect(lambda _=False, run=item[2]: run())
                if item[1]:
                    action.setShortcut(QKeySequence(item[1]))
                here.addAction(action)

        editor = self.editor
        menu("&File", [("New File…", "Ctrl+N", self.new_file), ("Open Folder…", "Ctrl+O", self.choose_folder),
                       ("Open File…", "Ctrl+Shift+O", self.choose_file), ("Open in Terminal", "Ctrl+`", self.open_terminal), None, ("Save", "Ctrl+S", self.save),
                       ("Export PDF…", "Ctrl+E", self.export), None, ("Quit", "Ctrl+Q", self.close)])
        menu("&Edit", [("Undo", None, editor.undo), ("Redo", None, editor.redo), None, ("Cut", None, editor.cut), ("Copy", None, editor.copy),
                       ("Paste", None, editor.paste), ("Select All", None, editor.selectAll), None, ("Find and Replace…", "Ctrl+F", self.open_find),
                       ("Find Next", "F3", self.find_bar.find), ("Find Previous", "Shift+F3", lambda: self.find_bar.find(True)), None,
                       ("Comment or Uncomment", "Ctrl+/", self.toggle_comment)])
        menu("&Compile", [("Compile", "Ctrl+R", self.compile), ("Turn Auto On or Off", None, self.auto.toggle),
                          ("Show or Hide Compile Messages", "Ctrl+L", self.toggle_log)])
        menu("&View", [("Zoom In PDF", "Ctrl+=", lambda: self.pdf.zoom(1.2)), ("Zoom Out PDF", "Ctrl+-", lambda: self.pdf.zoom(1 / 1.2)),
                       ("Fit PDF to Width", "Ctrl+0", lambda: self.pdf.setZoomMode(QPdfView.ZoomMode.FitToWidth)), None,
                       ("Show or Hide Files", "Ctrl+B", lambda: self.side.setVisible(self.side.isHidden()))])

    # Opening

    def choose_folder(self):
        path = QFileDialog.getExistingDirectory(self, "Choose a LaTeX project folder", str(self.folder or Path.home()))
        if path:
            self.open(path)

    def choose_file(self):
        path = QFileDialog.getOpenFileName(self, "Choose a LaTeX file", str(self.folder or Path.home()), "LaTeX (*.tex *.ltx);;All files (*)")[0]
        if path:
            self.open(path)

    def open(self, path):
        path = Path(path).absolute()
        if not path.exists():
            return
        is_folder = path.is_dir()
        new = path if is_folder else path.parent
        if not self.folder or core.path_key(self.folder) != core.path_key(new):
            if not self.finish_edits():
                return
            self.stop()
            self.editor.show_document(None)
            self.middle.setCurrentWidget(self.picture)
            self.picture.clear()
            self.documents, self.main, self.compiled, self.folder = {}, None, {}, new
            self.files.set_edited(frozenset())
            self.clear_log()
            self.show_pdf(None, "")
            self.status.clear()
            self.settings.setValue("folder", str(new))
            self.tree.setRootIndex(self.files.setRootPath(str(new)))
            self.find_mains()
            self.watch()
            if is_folder:
                saved = self.settings.value("mainFiles", {}) or {}
                self.set_main(next((m for m in self.mains if core.path_key(m) == saved.get(core.path_key(new))), core.default_main(self.mains)))
        if not is_folder:
            self.show_file(path)
            if not self.main:
                self.set_main(core.default_main(self.mains))
        elif not self.editor.document_ and self.main:
            self.show_file(self.main)
        self.update_title()

    def file_chosen(self, index):
        if not self.files.isDir(index):
            self.show_file(Path(self.files.filePath(index)))

    def show_file(self, path):
        key = core.path_key(path)
        if key not in self.documents:
            try:
                document = Document(path, self.font_)
            except (OSError, ValueError):
                return self.show_other(path)
            document.qt.modificationChanged.connect(lambda _: self.update_title())
            self.documents[key] = document
        self.middle.setCurrentWidget(self.text_page)
        if self.editor.document_ is not self.documents[key]:
            self.editor.show_document(self.documents[key])
        self.tree.setCurrentIndex(self.files.index(str(path)))
        self.update_title()
        main = next((m for m in self.mains if core.path_key(m) == key), None)
        if main:
            self.set_main(main)

    def show_other(self, path):
        """Pictures and PDFs get a read-only preview."""
        self.editor.show_document(None)
        if path.suffix.lower() == ".pdf":
            self.other_pdf.show_file(path)
            self.middle.setCurrentWidget(self.other_pdf)
        else:
            picture = QPixmap(str(path))
            if picture.isNull():
                self.picture.setText("localTex can't show this file.")
            else:
                self.picture.setPixmap(picture.scaled(self.middle.size() - QSize(20, 20), Qt.KeepAspectRatio, Qt.SmoothTransformation)
                                       if picture.width() > self.middle.width() or picture.height() > self.middle.height() else picture)
            self.middle.setCurrentWidget(self.picture)
        self.update_title(path)

    def go_to_issue(self, issue):
        path = issue.path(self.main.parent) if self.main else None
        if not path:
            return QApplication.beep()
        self.show_file(path)
        self.editor.go_to_line(issue.line)

    def edited(self):
        return sorted((d for d in self.documents.values() if d.edited), key=lambda d: str(d.path))

    def update_title(self, previewed=None):
        document = self.editor.document_
        path = previewed or (document.path if document else self.folder)
        self.setWindowTitle(f"{path.name if path else 'localTex'}[*]")
        self.setWindowModified(bool(self.edited()))
        self.files.set_edited(frozenset(core.path_key(d.path) for d in self.edited()))

    def file_menu(self, point):
        if not self.folder:
            return
        index = self.tree.indexAt(point)
        path = Path(self.files.filePath(index)) if index.isValid() else self.folder
        folder = path if path.is_dir() else path.parent
        menu = QMenu(self)
        menu.addAction("New File…", lambda: self.new_file(folder))
        menu.addAction("Open in Terminal", lambda: self.open_terminal(folder))
        menu.addAction("Open Containing Folder", lambda: QDesktopServices.openUrl(QUrl.fromLocalFile(str(folder))))
        menu.exec(self.tree.viewport().mapToGlobal(point))

    def open_terminal(self, folder=None):
        folder = folder or self.folder
        if not folder:
            return
        command = core.terminal_command(folder)
        if not command or not QProcess.startDetached(command[0], command[1], str(folder))[0]:
            QMessageBox.warning(self, "localTex", "Couldn't open a terminal.")

    def new_file(self, folder=None):
        if not self.folder:
            return
        path = QFileDialog.getSaveFileName(self, "New File", str(Path(folder or self.folder) / "untitled.tex"))[0]
        if path and self.attempt(lambda: Path(path).write_bytes(b"")):
            self.documents.pop(core.path_key(path), None)
            self.show_file(Path(path))

    # Which file to compile

    def find_mains(self):
        if self.folder:
            self.sources, self.folders = core.scan(self.folder)
            self.mains = core.main_files(self.sources)
            if self.main and core.path_key(self.main) not in map(core.path_key, self.mains):
                self.main = None
            self.fill_main_menu()

    def fill_main_menu(self):
        self.main_menu.clear()
        for path in self.mains:
            self.main_menu.addItem(str(path.relative_to(self.folder)), str(path))
            if self.main and core.path_key(path) == core.path_key(self.main):
                self.main_menu.setCurrentIndex(self.main_menu.count() - 1)
        self.main_menu.setEnabled(bool(self.mains))
        self.compile_button.setEnabled(bool(self.mains))
        if not self.mains:
            self.main_menu.addItem("No main file")
            if self.folder:
                self.message.setText("Nothing to compile yet. A main file needs a \\documentclass line.")

    def choose_main(self, index):
        if self.mains:
            path = self.mains[index]
            self.set_main(path)
            self.show_file(path)

    def set_main(self, path):
        if (path and core.path_key(path)) == (self.main and core.path_key(self.main)):
            return
        self.stop()
        self.main = path
        self.fill_main_menu()
        if path:
            saved = dict(self.settings.value("mainFiles", {}) or {})
            saved[core.path_key(self.folder)] = core.path_key(path)
            self.settings.setValue("mainFiles", saved)
            self.clear_log()
            self.show_pdf(core.pdf_for(path), "")  # the last PDF, until the new one is ready
            self.start()

    # Saving

    def attempt(self, action):
        try:
            action()
            return True
        except (OSError, ValueError) as error:
            QMessageBox.warning(self, "localTex", str(error))
            return False

    def ask(self, text, detail, buttons):
        """Returns the label of the button that was chosen. Escape chooses Cancel."""
        box = QMessageBox(QMessageBox.Question, "localTex", text, parent=self)
        box.setInformativeText(detail)
        for label, role in buttons:
            button = box.addButton(label, role)
            if label == "Cancel":
                box.setEscapeButton(button)
        box.exec()
        return box.clickedButton().text() if box.clickedButton() else "Cancel"

    def save_one(self, document):
        if document.changed_on_disk:
            try:
                differs = core.TextFile.read(document.path).text != document.text
            except (OSError, ValueError):
                differs = False
            if differs:
                answer = self.ask(f"“{document.path.name}” was changed by another app.",
                                  "Saving will replace those changes. Reloading will discard your unsaved edits.",
                                  [("Cancel", QMessageBox.RejectRole), ("Save Anyway", QMessageBox.AcceptRole), ("Reload", QMessageBox.DestructiveRole)])
                if answer == "Reload":
                    return self.attempt(lambda: self.editor.reload(document))
                if answer != "Save Anyway":
                    return False
        return self.attempt(document.save)

    def save_all(self):
        return all(self.save_one(d) for d in self.edited())

    def save(self):
        if self.folder and self.save_all():
            self.find_mains()
            self.watch()
            if self.auto.isChecked():
                self.start_if_changed()

    def finish_edits(self):
        """Asks about unsaved edits. Returns False if the user cancelled."""
        names = [d.path.name for d in self.edited()]
        if not names:
            return True
        one = len(names) == 1
        answer = self.ask(f"Save your changes to “{names[0]}”?" if one else f"Save your changes to {len(names)} files?",
                          "Your changes will be lost if you don't save them." if one else "\n".join(names),
                          [("Save", QMessageBox.AcceptRole), ("Cancel", QMessageBox.RejectRole), ("Don't Save", QMessageBox.DestructiveRole)])
        return self.save_all() if answer == "Save" else answer == "Don't Save"

    def closeEvent(self, event):
        if not self.finish_edits():
            return event.ignore()
        self.stop()
        self.settings.setValue("geometry", self.saveGeometry())
        self.settings.setValue("panes", self.panes.saveState())
        event.accept()

    # Changes made by other apps

    def watch(self):
        wanted = {str(p) for p in [*self.folders, *self.sources, *(d.path for d in self.documents.values())]}
        current = set(self.watcher.files() + self.watcher.directories())
        if current - wanted:
            self.watcher.removePaths(list(current - wanted))
        if wanted - current:
            self.watcher.addPaths(list(wanted - current))

    def files_changed(self):
        if not self.folder:
            return
        # Unsaved edits are never replaced here; saving asks what to do.
        for document in self.documents.values():
            if not document.edited and document.changed_on_disk:
                try:
                    self.editor.reload(document)
                except (OSError, ValueError):
                    pass
        self.find_mains()
        self.watch()
        if not self.main:
            self.set_main(core.default_main(self.mains))
        elif self.auto.isChecked():
            self.start_if_changed()

    def changeEvent(self, event):
        super().changeEvent(event)
        if event.type() == QEvent.ActivationChange and self.isActiveWindow():
            self.pause.start()

    # Compiling

    def compile(self):
        if self.folder and self.save_all():
            self.find_mains()
            self.watch()
            self.start()

    def start_if_changed(self):
        if core.snapshot(self.sources) != self.compiled:
            self.start()

    def start(self):
        if not self.main:
            return
        self.sources, self.folders = core.scan(self.folder)
        self.compiled = core.snapshot(self.sources)
        if self.process:
            self.compile_again = True
            return
        tool = core.find_tectonic()
        if not tool:
            self.status.setText("Tectonic isn't installed.")
            return self.message.setText("Tectonic isn't installed.")
        if not self.attempt(lambda: core.output_folder(self.main).mkdir(parents=True, exist_ok=True)):
            return
        process = self.process = QProcess(self)
        process.setProcessChannelMode(QProcess.MergedChannels)
        process.setWorkingDirectory(str(self.main.parent))
        process.setStandardInputFile(QProcess.nullDevice())
        main, began = self.main, time.monotonic()

        def finished(code=1, status=QProcess.CrashExit):
            if self.process is process:  # otherwise it was stopped, or another file was chosen
                log = bytes(process.readAll()).decode("utf-8", "replace")
                self.finished(main, status == QProcess.NormalExit and code == 0, log, time.monotonic() - began)
            process.deleteLater()

        def failed(error):
            if error == QProcess.FailedToStart and self.process is process:
                self.finished(main, False, "Couldn't start Tectonic: " + process.errorString(), 0)

        process.finished.connect(finished)
        process.errorOccurred.connect(failed)
        self.status.setText("Compiling…")
        self.message.setText("Compiling…")
        self.compile_button.setText("Stop")
        process.start(tool, core.compile_arguments(main))

    def stop(self):
        process, self.process, self.compile_again = self.process, None, False
        self.compile_button.setText("Compile")
        if process:
            process.kill()
            process.waitForFinished(2000)
            self.status.setText("Stopped")
            self.message.setText("Stopped.")

    def finished(self, main, succeeded, log, seconds):
        self.process = None
        self.compile_button.setText("Compile")
        if self.compile_again:
            self.compile_again = False
            return self.start()
        self.show_log(log)
        errors = sum(i.is_error for i in self.issues)
        warnings = len(self.issues) - errors
        self.log.setVisible(not succeeded)
        if succeeded:
            self.show_pdf(core.pdf_for(main), "")
            self.status.setText(f"Compiled in {seconds:.1f} s" + (f", {warnings} warning{'s' * (warnings > 1)}" if warnings else ""))
        else:
            count = f"{errors} errors" if errors > 1 else "Didn't compile"
            self.status.setText(count + ". Showing the last PDF." if self.pdf.has_pdf else count)
            self.message.setText("Didn't compile. See the messages below.")

    def show_pdf(self, path, message):
        self.pdf.show_file(path)
        self.message.setText(message)
        self.preview.setCurrentWidget(self.pdf if self.pdf.has_pdf else self.empty)

    def show_log(self, log):
        self.issues = sorted(core.Issue.parse(log), key=lambda i: not i.is_error)
        rows = [f'<div><b style="color:{"#e5484d" if i.is_error else "#d97706"}">{"Error" if i.is_error else "Warning"}</b>&nbsp; '
                f'<a href="{n}">{html.escape(i.file)}, line {i.line}</a>&nbsp; {html.escape(i.message)}</div>' for n, i in enumerate(self.issues)]
        rest = "\n".join(line for line in log.splitlines() if line and not line.startswith("note: downloading"))
        self.log.setHtml("".join(rows) + f'<pre style="white-space:pre-wrap">{html.escape(rest)}</pre>')

    def clear_log(self):
        self.issues = []
        self.log.clear()
        self.log.hide()

    def toggle_log(self):
        self.log.setVisible(self.log.isHidden())

    def toggle_comment(self):
        if self.editor.document_:
            self.editor.toggle_comment()

    def open_find(self):
        if self.editor.document_:
            self.find_bar.open()

    def export(self):
        try:
            data = core.pdf_for(self.main).read_bytes() if self.main else None
        except OSError:
            data = None
        if not data:
            return QApplication.beep()
        path = QFileDialog.getSaveFileName(self, "Export PDF", str(self.main.with_suffix(".pdf")), "PDF (*.pdf)")[0]
        if path:
            self.attempt(lambda: Path(path).write_bytes(data))


def main():
    if getattr(sys, "frozen", False) and sys.platform.startswith("linux"):
        # Programs started from the packaged app should use the system's libraries, not the app's.
        original = os.environ.pop("LD_LIBRARY_PATH_ORIG", None)
        os.environ.pop("LD_LIBRARY_PATH", None)
        if original:
            os.environ["LD_LIBRARY_PATH"] = original
    app = QApplication(sys.argv)
    app.setApplicationName("localTex")
    app.setDesktopFileName("localtex")
    app.setWindowIcon(QIcon(ICON))
    window = Window(QSettings("localTex", "localTex"))
    window.show()
    path = next((a for a in app.arguments()[1:] if not a.startswith("-")), None) or window.settings.value("folder")
    if path and Path(path).exists():
        window.open(path)
    elif "--check" not in sys.argv:
        QTimer.singleShot(0, window.choose_folder)
    if "--check" in sys.argv:  # used by build.py: does the packaged app start, and is Tectonic inside?
        QTimer.singleShot(500, lambda: app.exit(0 if core.find_tectonic() else 1))
    sys.exit(app.exec())


if __name__ == "__main__":
    main()
