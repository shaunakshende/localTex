"""Tests for core.py. Run with: python build.py test"""
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import core

failures = 0


def check(condition, name):
    global failures
    print("ok   " if condition else "FAIL ", name, flush=True)
    failures += not condition


with tempfile.TemporaryDirectory(prefix="localTex-tests-") as temporary:
    folder = Path(temporary, "project")
    os.environ["LOCALTEX_CACHE"] = str(Path(temporary, "cache"))

    def write(name, text):
        path = folder / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(text.encode() if isinstance(text, str) else text)
        return path

    main = write("résumé main.tex", "% notes\n\\documentclass{article}\n\\begin{document}\nHi\n\\input{sub dir/part}\n\\end{document}\n")
    part = write("sub dir/part.tex", "Fine.\n")
    write("old.tex", "% \\documentclass{article}\n")
    write("build/copy.tex", "\\documentclass{article}\n")
    sources, folders = core.scan(folder)
    check(len(sources) == 3 and len(folders) == 2, "finds sources, skips build/")
    check(core.main_files(sources) == [main], "main file needs an uncommented \\documentclass")
    check(core.is_main("\ufeff\\documentclass{article}"), "accepts a file saved by Notepad")
    before = core.snapshot(sources)
    os.utime(part, (1, 1))
    check(core.snapshot(sources) != before, "snapshot notices a changed file")

    latin = write("latin.tex", b"caf\xe9")
    file = core.TextFile.read(latin)
    check(file.text == "café" and file.encoding == "latin-1", "reads Latin-1")
    file._replace(text="né").write(latin)
    check(latin.read_bytes() == b"n\xe9", "saves in the same encoding")
    check(file._replace(text="→").write(latin) == "utf-8", "uses UTF-8 when the old encoding can't hold the text")
    windows = write("windows.tex", b"a\r\nb\r\n")
    file = core.TextFile.read(windows)
    file._replace(text=file.text + "c\n").write(windows)
    check(file.text == "a\nb\n" and windows.read_bytes() == b"a\r\nb\r\nc\r\n", "keeps Windows line ends")
    link = folder / "link.tex"
    try:
        link.symlink_to(part)
    except OSError:
        print("skip  saving through a link (Windows didn't allow a link)")
    else:
        core.TextFile("Linked.\n", "utf-8", "\n").write(link)
        check(part.read_bytes() == b"Linked.\n" and link.is_symlink(), "saving through a link keeps the link")
    try:
        core.TextFile.read(write("x.dat", b"\1\0\2"))
        check(False, "refuses binary files")
    except ValueError:
        check(True, "refuses binary files")

    check(core.toggle_comment(["a", "", "  b"]) == ["% a", "", "%   b"], "comments lines")
    check(core.toggle_comment(["% a", "", "  %b"]) == ["a", "", "  b"], "uncomments lines")

    issues = core.Issue.parse("note: x\nwarning: a.tex:3: Overfull\r\nwarning: a.tex:3: Overfull\r\nerror: sub dir/part:2: Undefined\nerror: C:\\x\\a.tex:4: Bad\nerror: halted\n")
    check(issues == [(False, "a.tex", 3, "Overfull"), (True, "sub dir/part", 2, "Undefined"), (True, "C:\\x\\a.tex", 4, "Bad")], "reads messages once each")
    check(issues[1].path(folder) == part, "finds the file when TeX leaves off .tex")

    command = core.terminal_command(folder)
    if command or not sys.platform.startswith("linux"):  # a Linux server may not have a terminal app
        check(shutil.which(command[0]) is not None, "finds a terminal")

    def compile(path):
        core.output_folder(path).mkdir(parents=True, exist_ok=True)
        result = subprocess.run([core.find_tectonic(), *core.compile_arguments(path)], cwd=path.parent, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        return result.returncode == 0, core.Issue.parse(result.stdout.decode("utf-8", "replace"))

    if not core.find_tectonic():
        check(False, "Tectonic is installed")
    else:
        check(compile(main)[0] and core.pdf_for(main).exists(), "compiles a path with spaces and accents")
        check(not [p for p in folder.rglob("*") if p.suffix in (".aux", ".log", ".pdf")], "leaves the project folder clean")
        write("sub dir/part.tex", "ok\n\\badcommand\n")
        good, issues = compile(main)
        check(not good and any(i.is_error and i.line == 2 and i.path(folder) == part for i in issues), "reports the file and line of an error")
        check(core.pdf_for(main).exists(), "a failed compile keeps the last PDF")

print("All core tests passed." if not failures else f"{failures} failed.")
sys.exit(bool(failures))
