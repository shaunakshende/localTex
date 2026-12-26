// Tests for Core.swift. Run with: make test
import Foundation

var failures = 0
func check(_ condition: Bool, _ name: String) {
    print(condition ? "ok    \(name)" : "FAIL  \(name)")
    if !condition { failures += 1 }
}

let fm = FileManager.default
let folder = fm.temporaryDirectory.appendingPathComponent("localTex-tests-\(UUID().uuidString)")
try fm.createDirectory(at: folder.appendingPathComponent("sub dir"), withIntermediateDirectories: true)
try fm.createDirectory(at: folder.appendingPathComponent("build"), withIntermediateDirectories: true)
func write(_ name: String, _ text: String) throws -> URL {
    let url = folder.appendingPathComponent(name)
    try text.write(to: url, atomically: true, encoding: .utf8)
    return url
}

// Project files
let main = try write("résumé main.tex", "% notes\n\\documentclass{article}\n\\begin{document}\nHi\n\\input{sub dir/part}\n\\end{document}\n")
let part = try write("sub dir/part.tex", "Fine.\n")
_ = try write("old.tex", "% \\documentclass{article}\n")
_ = try write("build/copy.tex", "\\documentclass{article}\n")
let sources = Project.sources(in: folder)
check(sources.count == 3, "finds sources, skips build/")
check(Project.mainFiles(in: sources).map(pathKey) == [pathKey(main)], "main file needs an uncommented \\documentclass")
check(Project.contents(of: folder).first?.isFolder == true, "folders are listed first")
let before = Project.snapshot(sources)
try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 5)], ofItemAtPath: part.path)
check(Project.snapshot(sources) != before, "snapshot notices a changed file")

check(changeFolderCommand("/a b/it's $HOME") == #"cd '/a b/it'\''s $HOME'"#, "quotes a folder name for the shell")
check(changeFolderCommand("/a\u{3}b") == nil && changeFolderCommand("/a\nb") == nil, "refuses control characters in a folder name")

// Text
let latin = folder.appendingPathComponent("latin.tex")
try Data([0x63, 0x61, 0x66, 0xE9]).write(to: latin)
var file = try TextFile(contentsOf: latin)
check(file.text == "café" && file.encoding == .isoLatin1, "reads Latin-1")
_ = try TextFile.write("né", to: latin, encoding: file.encoding)
check(try Data(contentsOf: latin) == Data([0x6E, 0xE9]), "saves in the same encoding")
check(try TextFile.write("→", to: latin, encoding: .isoLatin1) == .utf8, "uses UTF-8 when the old encoding can't hold the text")
let link = folder.appendingPathComponent("link.tex")
try fm.createSymbolicLink(at: link, withDestinationURL: part)
_ = try TextFile.write("Linked.\n", to: link, encoding: .utf8)
check(try String(contentsOf: part, encoding: .utf8) == "Linked.\n" && (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil, "saving through a link keeps the link")
let binary = folder.appendingPathComponent("x.dat")
try Data([1, 0, 2]).write(to: binary)
check((try? TextFile(contentsOf: binary)) == nil, "refuses binary files")

// Messages
let sample = "note: Running TeX ...\nwarning: a.tex:3: Overfull\nwarning: a.tex:3: Overfull\nerror: sub dir/part:2: Undefined control sequence\nerror: halted\n"
let issues = Issue.parse(sample)
check(issues == [Issue(isError: false, file: "a.tex", line: 3, message: "Overfull"),
                 Issue(isError: true, file: "sub dir/part", line: 2, message: "Undefined control sequence")], "reads messages once each")
check(issues[1].url(relativeTo: folder).map(pathKey) == pathKey(part), "finds the file when TeX leaves off .tex")

// Compiling
func compile(_ url: URL) -> CompileResult {
    var result: CompileResult?
    _ = Tectonic.compile(url, using: Tectonic.find()!) { result = $0 }
    while result == nil { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
    return result!
}
if Tectonic.find() == nil {
    check(false, "Tectonic is installed")
} else {
    check(compile(main).succeeded && fm.fileExists(atPath: Tectonic.pdf(for: main).path), "compiles a path with spaces and accents")
    check(Project.sources(in: folder).allSatisfy { !["aux", "log"].contains($0.pathExtension) } && !fm.fileExists(atPath: folder.appendingPathComponent("résumé main.pdf").path), "leaves the project folder clean")
    _ = try write("sub dir/part.tex", "ok\n\\badcommand\n")
    let broken = compile(main)
    check(!broken.succeeded && broken.issues.contains { $0.isError && $0.line == 2 && $0.url(relativeTo: folder).map(pathKey) == pathKey(part) }, "reports the file and line of an error")
    check(fm.fileExists(atPath: Tectonic.pdf(for: main).path), "a failed compile keeps the last PDF")
    try? fm.removeItem(at: Tectonic.outputFolder(for: main))
}
try? fm.removeItem(at: folder)
print(failures == 0 ? "All tests passed." : "\(failures) failed.")
exit(failures == 0 ? 0 : 1)
