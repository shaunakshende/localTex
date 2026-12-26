<img src="Resources/logo.svg" width="112" alt="localTex logo">

See website [here](https://shaunakshende.github.io/localTex/).

# localTex

A small LaTeX editor for the Mac, Ubuntu and Windows: files on the left, text in the middle, PDF on the right.
Everything stays on your computer.

![localTex with a sample resume: files, LaTeX source, two terminals, and the finished PDF](docs/screenshot-resume.png)

## Download

| Your computer | Download |
| --- | --- |
| Mac with Apple silicon (M1 or newer) | [localTex-mac-apple-silicon.dmg](https://github.com/shaunakshende/localTex/releases/latest/download/localTex-mac-apple-silicon.dmg) |
| Mac with an Intel processor | [localTex-mac-intel.dmg](https://github.com/shaunakshende/localTex/releases/latest/download/localTex-mac-intel.dmg) |
| Windows 10 or later | [localTex-windows.zip](https://github.com/shaunakshende/localTex/releases/latest/download/localTex-windows.zip) |
| Ubuntu 22.04 or later (Intel or AMD) | [localTex-ubuntu.deb](https://github.com/shaunakshende/localTex/releases/latest/download/localTex-ubuntu.deb) |

You don't need the source code or anything else.

The first time you open it:

- **Mac** (macOS 13 or later): open the `.dmg` and drag localTex to Applications. Open it, click Done on the warning, then
  go to System Settings > Privacy & Security and click Open Anyway.
- **Windows**: extract the `.zip` and open `localTex.exe`. If there's a warning, click More info, then Run anyway.
- **Ubuntu**: in your Downloads folder, run `sudo apt install ./localTex-ubuntu.deb`.

To build it yourself, read on.

## Build on a Mac

```sh
make        # builds build/localTex.dmg
```

Open the `.dmg` and drag localTex to Applications, or use `make install`. `make run` starts it
without installing.

Building needs Apple's command line tools (`xcode-select --install`) and
[Tectonic](https://tectonic-typesetting.github.io) (`brew install tectonic`), which is copied into the app. The app runs on macOS 13
or later, on the same kind of processor as the Mac that built it.

## Build on Ubuntu

Needs Ubuntu 22.04 or later (24.04 on ARM) and Python 3.10 to 3.14. Build on the oldest Ubuntu you want to support.

```sh
sudo apt install make binutils python3-dev python3-venv libegl1 libgl1 libfontconfig1 libdbus-1-3 libxkbcommon-x11-0 libxcb-cursor0 libxcb-icccm4 libxcb-keysyms1 libxcb-shape0
make linux                                 # builds build/localtex_1.0_amd64.deb
sudo apt install ./build/localtex_1.0_*.deb
```

## Build on Windows

Needs Windows 10 or later and Python 3.10 to 3.14 from [python.org](https://www.python.org).

```bat
py Qt\build.py
```

This builds `build\localTex-windows.zip`. Extract it anywhere and open `localTex.exe`. It isn't signed, so
Windows may warn the first time. `make windows` does the same if you have make.

On both, the build downloads Qt and Tectonic, runs the tests, and puts everything the app needs in the package.

## Use

Open a folder that contains a `.tex` file.

On Ubuntu and Windows, use Ctrl in place of ⌘.

| Keys | |
| --- | --- |
| ⌘S | Save all files, and compile if Auto is on |
| ⌘R | Save and compile |
| ⌘E | Export the PDF |
| ⌘L | Show or hide compile messages |
| ⌘/ | Comment or uncomment |
| ⌘F | Find |
| ⌃` | Show or hide the terminal (on Ubuntu and Windows, open one in a new window) |
| ⌘\\ | Split the terminal (Mac only) |
| ⌥⌘→ ⌥⌘← | Go to the next or previous terminal (Mac only) |

- With Auto on, it also compiles when another app changes a file in the folder.
- If the folder has several files with a `\documentclass` line, choose which one to compile in the
  toolbar. Opening one of them also chooses it.
- When something is wrong, click the message to go to that line.
- Right-click a file or folder in the list to open a terminal there.
- The PDF is kept outside your project until you export it.
- Tectonic downloads a LaTeX package the first time a document uses it. After that it works offline.

## Code

`Sources/Core.swift` has everything without a window and is covered by `make test`. The rest is the
app: `main.swift` (window and menus), `Editor.swift`, `FileList.swift`,
`Preview.swift` and `Terminal.swift`.

The Ubuntu and Windows version is separate, in `Qt/`: `core.py` matches `Core.swift`, `app.py` is the
window, and `build.py` makes the packages. `make test-qt` tests it, on a Mac too.

The logo is `Resources/logo.svg`. The Mac icon is made from it; `Qt/icon.png` is a 256-pixel copy.

## License

[MIT](LICENSE). Tectonic, Qt and [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm), which the built
packages include, have their own licenses; see [Licenses](Licenses/README.md).

## Making a release

1. Set the version in `Resources/Info.plist` and `VERSION` in `Qt/build.py`.
2. Push a matching tag, such as `git tag v1.1 && git push origin v1.1`. GitHub builds and tests every download.
3. Check the draft on the releases page, then publish it. The website, in `docs/`, always links to the newest release.
