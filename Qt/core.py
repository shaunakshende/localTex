"""Everything that doesn't need a window: the Ubuntu and Windows twin of Sources/Core.swift."""
import hashlib
import os
import re
import shutil
import sys
import tempfile
from collections import namedtuple
from pathlib import Path

LATEX = {".tex", ".sty", ".cls", ".bib", ".bst", ".ltx", ".tikz", ".def"}
# A change to one of these files can change the PDF. PDFs are left out: they are usually output.
SOURCES = LATEX | {".png", ".jpg", ".jpeg", ".eps", ".csv", ".dat", ".txt"}
SKIPPED = {"build", "node_modules"}


def path_key(path):
    """One spelling per file, so two routes to the same file compare equal."""
    return os.path.normcase(os.path.realpath(path))


def scan(folder, limit=5000):
    """Returns (files that can affect the PDF, folders searched). Bounded, so a huge folder can't hang the app."""
    files, folders, queue, seen = [], [], [(Path(folder), 0)], 0
    while queue:
        here, depth = queue.pop(0)
        folders.append(here)
        try:
            entries = sorted(os.scandir(here), key=lambda e: e.name.lower())
        except OSError:
            continue
        for entry in entries:
            if entry.name.startswith("."):
                continue
            seen += 1
            if seen > limit:
                return files, folders
            if entry.is_dir(follow_symlinks=False):
                if depth < 6 and entry.name not in SKIPPED:
                    queue.append((Path(entry.path), depth + 1))
            elif Path(entry.name).suffix.lower() in SOURCES and entry.is_file():
                files.append(Path(entry.path))
    return files, folders


def is_main(text):
    return re.search(r"^\ufeff?[ \t]*\\documentclass", text, re.M) is not None


def main_files(sources):
    """Files that can be compiled by themselves: those with a \\documentclass line."""
    found = []
    for path in sources:
        if path.suffix.lower() in (".tex", ".ltx"):
            try:
                if is_main(TextFile.read(path).text):
                    found.append(path)
            except (OSError, ValueError):
                pass
    return found


def default_main(files):
    return next((f for f in files if f.name == "main.tex"), files[0] if files else None)


def modified(path):
    try:
        return os.stat(path).st_mtime_ns
    except OSError:
        return None


def snapshot(sources):
    return {path_key(p): modified(p) for p in sources}


class TextFile(namedtuple("TextFile", "text encoding newline")):
    """Text with \\n line ends, plus the encoding and line ends to save it with."""

    @classmethod
    def read(cls, path):
        data = Path(path).read_bytes()
        if len(data) >= 20_000_000 or 0 in data[:8000]:
            raise ValueError("This isn't a text file.")
        try:
            text, encoding = data.decode("utf-8"), "utf-8"
        except UnicodeDecodeError:
            text, encoding = data.decode("latin-1"), "latin-1"
        windows = text.count("\r\n")
        newline = "\r\n" if windows and windows * 2 >= text.count("\n") else "\n"
        return cls(text.replace("\r\n", "\n").replace("\r", "\n"), encoding, newline)

    def write(self, path):
        """Saves in one step, so a crash can't leave half a file. Returns the encoding used."""
        text, encoding = self.text.replace("\n", self.newline), self.encoding
        try:
            data = text.encode(encoding)
        except UnicodeEncodeError:
            data, encoding = text.encode("utf-8"), "utf-8"
        # Follow links, so saving a linked file changes the real file and keeps the link.
        real = os.path.realpath(path)
        handle, temporary = tempfile.mkstemp(dir=os.path.dirname(real), prefix=".localtex-")
        try:
            with os.fdopen(handle, "wb") as out:
                out.write(data)
            if os.path.exists(real):
                shutil.copymode(real, temporary)
            else:
                os.chmod(temporary, 0o644)
            os.replace(temporary, real)
        except BaseException:
            os.unlink(temporary)
            raise
        return encoding


def toggle_comment(lines):
    """Adds "% " to the start of the lines, or removes it if they all have it."""
    filled = [line for line in lines if line.strip()]
    remove = bool(filled) and all(line.lstrip(" \t").startswith("%") for line in filled)
    return [line if not line.strip() else re.sub(r"^([ \t]*)% ?", r"\1", line) if remove else "% " + line for line in lines]


class Issue(namedtuple("Issue", "is_error file line message")):
    @classmethod
    def parse(cls, log):
        """Reads lines such as "error: sections/intro:12: Undefined control sequence"."""
        found = [cls(m[1] == "error", m[2], int(m[3]), m[4].rstrip("\r"))
                 for m in re.finditer(r"^(error|warning): (.+?):(\d+): (.+)$", log, re.M)]
        return list(dict.fromkeys(found))  # TeX repeats warnings on each pass

    def path(self, folder):
        """TeX leaves off ".tex" for files it added the extension to."""
        return next((p for p in (Path(folder, self.file), Path(folder, self.file + ".tex")) if p.is_file()), None)


def find_tectonic():
    """The copy inside the app, or else one installed on this computer."""
    name = "tectonic.exe" if os.name == "nt" else "tectonic"
    choices = [os.environ.get("LOCALTEX_TECTONIC"), Path(getattr(sys, "_MEIPASS", ""), name) if hasattr(sys, "_MEIPASS") else None,
               shutil.which("tectonic"), Path.home() / ".local/bin" / name, Path.home() / ".cargo/bin" / name]
    return next((str(c) for c in choices if c and os.access(c, os.X_OK) and os.path.isfile(c)), None)


def terminal_command(folder):
    """The program and arguments that open a terminal in a folder, or None. Run it with the folder as working directory."""
    folder = str(folder)
    if sys.platform == "darwin":
        return "open", ["-a", "Terminal", folder]
    if os.name == "nt":
        modern = shutil.which("wt.exe")
        return (modern, ["-d", folder]) if modern else ("cmd.exe", [])
    names = ("x-terminal-emulator", "gnome-terminal", "konsole", "xfce4-terminal", "xterm")
    return next(((path, []) for path in map(shutil.which, names) if path), None)


def output_folder(main):
    """Output goes to the user's cache folder, so projects stay clean."""
    if os.environ.get("LOCALTEX_CACHE"):
        base = Path(os.environ["LOCALTEX_CACHE"])
    elif os.name == "nt":
        base = Path(os.environ.get("LOCALAPPDATA") or Path.home() / "AppData/Local") / "localTex" / "Cache"
    else:
        base = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "localTex"
    return base / hashlib.sha256(path_key(main).encode("utf-8", "surrogateescape")).hexdigest()[:16]


def pdf_for(main):
    return output_folder(main) / (Path(main).stem + ".pdf")


def compile_arguments(main):
    return ["--color", "never", "--keep-logs", "--outdir", str(output_folder(main)), str(main)]
