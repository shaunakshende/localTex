"""Builds and tests localTex for Ubuntu and Windows. Run it on the system you are building for.

python build.py         test, then build the package in build/
python build.py test    only run the tests (works on a Mac too)
python build.py run     start the app without packaging it (works on a Mac too)
"""
import hashlib
import os
import platform
import shutil
import subprocess
import sys
import tarfile
import urllib.request
import venv
import zipfile
from pathlib import Path

VERSION = "1.0"
HERE = Path(__file__).resolve().parent
WINDOWS, LINUX = os.name == "nt", sys.platform.startswith("linux")
ARM = platform.machine().lower() in ("arm64", "aarch64")
BUILD = HERE.parent / "build"
WORK = BUILD / ("qt-windows" if WINDOWS else "qt-linux" if LINUX else "qt-mac")
PYTHON = WORK / "venv" / ("Scripts/python.exe" if WINDOWS else "bin/python")

TECTONIC = "0.17.0"
DOWNLOADS = {  # file name and SHA-256, from Tectonic's GitHub release
    "windows": ("x86_64-pc-windows-msvc.zip", "f61ce51f0b0ade1015b7de7ef368541c5424e9756ecbd0d7af97d6d48030845f"),
    "linux-x86": ("x86_64-unknown-linux-musl.tar.gz", "8533d07f9ccbd7a65824b9e0459041bca34af1eb33daba48f59215593753a3b7"),
    "linux-arm": ("aarch64-unknown-linux-musl.tar.gz", "b10954a95404f3ab2328d2fa59a5ebab8e657f893fab096f98be8db7c0c979b8"),
}


def run(*command, **options):
    subprocess.run([str(c) for c in command], check=True, **options)


def prepare():
    """Installs Qt and PyInstaller in a private folder inside build/."""
    if not (3, 10) <= sys.version_info[:2] <= (3, 14) and (WINDOWS or LINUX):
        sys.exit(f"Python 3.10 to 3.14 is needed. This is {platform.python_version()}.")
    done, wanted = WORK / "installed.txt", (HERE / "requirements.txt").read_text()
    if PYTHON.exists() and done.exists() and done.read_text() == wanted:
        return
    print("Installing Qt (only the first time)...", flush=True)
    try:
        venv.create(WORK / "venv", with_pip=True)
    except subprocess.CalledProcessError:
        sys.exit("Python can't make a virtual environment. On Ubuntu: sudo apt install python3-venv")
    run(PYTHON, "-m", "pip", "install", "--quiet", "--disable-pip-version-check", "-r", HERE / "requirements.txt")
    done.write_text(wanted)


def tectonic(system, folder):
    """Downloads Tectonic, checks it, and returns the program's path."""
    name, digest = DOWNLOADS[system]
    program = folder / ("tectonic.exe" if system == "windows" else "tectonic")
    archive = folder / f"tectonic-{TECTONIC}-{name}"
    if not archive.exists() or hashlib.sha256(archive.read_bytes()).hexdigest() != digest:
        folder.mkdir(parents=True, exist_ok=True)
        print("Downloading Tectonic...", flush=True)
        url = f"https://github.com/tectonic-typesetting/tectonic/releases/download/tectonic%40{TECTONIC}/{archive.name}"
        with urllib.request.urlopen(url, timeout=60) as response:
            data = response.read()
        if hashlib.sha256(data).hexdigest() != digest:
            sys.exit("The Tectonic download is damaged. Try again.")
        archive.write_bytes(data)
    if name.endswith(".zip"):
        with zipfile.ZipFile(archive) as z:
            program.write_bytes(z.read(program.name))
    else:
        with tarfile.open(archive) as t:
            program.write_bytes(t.extractfile(next(m for m in t if Path(m.name).name == program.name)).read())
    program.chmod(0o755)
    return program


def test(tool):
    environment = dict(os.environ, PYTHONIOENCODING="utf-8", **({"LOCALTEX_TECTONIC": str(tool)} if tool else {}))
    parts = [subprocess.Popen([str(PYTHON), str(HERE / name)], env=environment) for name in ("test_core.py", "test_app.py")]
    if any([p.wait() for p in parts]):
        sys.exit("Tests failed.")


def bundle(tool):
    """Makes a folder that runs on a computer without Python, Qt or Tectonic."""
    icon = WORK / "icon.ico"
    run(PYTHON, "-c", "import sys; from PySide6.QtGui import QImage; sys.exit(not QImage(sys.argv[1]).save(sys.argv[2]))", HERE / "icon.png", icon)
    run(PYTHON, "-m", "PyInstaller", "--noconfirm", "--clean", "--log-level", "WARN", "--windowed", "--name", "localTex",
        *(["--icon", icon] if WINDOWS else []), "--add-data", f"{HERE / 'icon.png'}{os.pathsep}.", "--distpath", WORK / "dist",
        "--workpath", WORK / "pyinstaller", "--specpath", WORK, HERE / "app.py")
    folder = WORK / "dist" / "localTex"
    shutil.copy2(tool, folder / "_internal" / tool.name)
    shutil.copytree(HERE.parent / "Licenses", folder / "Licenses", dirs_exist_ok=True)
    shutil.copy(HERE.parent / "LICENSE", folder / "Licenses")
    environment = dict(os.environ, QT_QPA_PLATFORM="offscreen")
    environment.pop("LOCALTEX_TECTONIC", None)
    run(folder / ("localTex.exe" if WINDOWS else "localTex"), "--check", env=environment, timeout=60)
    return folder


def debian_tree(folder, root, architecture):
    """Lays out the files of the .deb package."""
    shutil.rmtree(root, ignore_errors=True)
    for name in ("DEBIAN", "opt", "usr/bin", "usr/share/applications", "usr/share/icons/hicolor/256x256/apps"):
        (root / name).mkdir(parents=True)
    shutil.copytree(folder, root / "opt/localtex", symlinks=True)
    os.symlink("/opt/localtex/localTex", root / "usr/bin/localtex")
    shutil.copy(HERE / "icon.png", root / "usr/share/icons/hicolor/256x256/apps/localtex.png")
    (root / "usr/share/applications/localtex.desktop").write_text(
        "[Desktop Entry]\nType=Application\nName=localTex\nComment=LaTeX editor with a live PDF\nExec=/opt/localtex/localTex %f\n"
        "Icon=localtex\nTerminal=false\nCategories=Office;\nMimeType=text/x-tex;\nStartupWMClass=localtex\n")
    (root / "DEBIAN/control").write_text(
        f"Package: localtex\nVersion: {VERSION}\nArchitecture: {architecture}\nMaintainer: localTex <localtex@localhost>\nSection: editors\nPriority: optional\n"
        "Depends: libegl1, libgl1, libfontconfig1, libdbus-1-3, libxkbcommon-x11-0, libxcb-cursor0, libxcb-icccm4, libxcb-keysyms1, libxcb-shape0\n"
        "Description: Small LaTeX editor with a live PDF\n")


def package(folder):
    if WINDOWS:
        return Path(shutil.make_archive(str(BUILD / "localTex-windows"), "zip", folder.parent, folder.name))
    architecture = "arm64" if ARM else "amd64"
    debian_tree(folder, WORK / "deb", architecture)
    result = BUILD / f"localtex_{VERSION}_{architecture}.deb"
    run("dpkg-deb", "--root-owner-group", "--build", WORK / "deb", result)
    return result


def main():
    command = sys.argv[1] if len(sys.argv) > 1 else "build"
    if command not in ("build", "test", "run"):
        sys.exit(__doc__)
    if command == "build" and not (WINDOWS or LINUX):
        sys.exit("Run this on Ubuntu or Windows. On a Mac, use: make")
    WORK.mkdir(parents=True, exist_ok=True)
    prepare()
    tool = tectonic("windows" if WINDOWS else "linux-arm" if ARM else "linux-x86", WORK) if WINDOWS or LINUX else None
    if command == "run":
        run(PYTHON, HERE / "app.py", env=dict(os.environ, **({"LOCALTEX_TECTONIC": str(tool)} if tool else {})))
        return
    test(tool)
    if command == "build":
        print("Built", package(bundle(tool)))


if __name__ == "__main__":
    main()
