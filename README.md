# locaTex

A small LaTeX editor for the Mac: files on the left, text in the middle, PDF on the right.
Everything stays on your computer.

## Install

```sh
make        # builds build/locaTex.dmg
```

Open the `.dmg` and drag locaTex to Applications. `make run` starts it without installing.

Building needs Apple's command line tools (`xcode-select --install`) and
[Tectonic](https://tectonic-typesetting.github.io) (`brew install tectonic`), which is copied into the app. The app runs on macOS 13
or later, on the same kind of processor as the Mac that built it.

## Use

Open a folder that contains a `.tex` file.

| Keys | |
| --- | --- |
| ⌘S | Save all files, and compile if Auto is on |
| ⌘R | Save and compile |
| ⌘E | Export the PDF |
| ⌘L | Show or hide compile messages |
| ⌘/ | Comment or uncomment |
| ⌘F | Find |

- With Auto on, it also compiles when another app changes a file in the folder.
- If the folder has several files with a `\documentclass` line, choose which one to compile in the
  toolbar. Opening one of them also chooses it.
- When something is wrong, click the message to go to that line.
- The PDF is kept outside your project until you export it.
- Tectonic downloads a LaTeX package the first time a document uses it. After that it works offline.

## Code

`Sources/Core.swift` has everything without a window and is covered by `make test`. The rest is the
app: `main.swift` (window and menus), `Editor.swift`, `FileList.swift` and `Preview.swift`.
