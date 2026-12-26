// Everything that doesn't need a window: project files, reading and saving text,
// running Tectonic, and reading its messages.
import CryptoKit
import Foundation

/// One spelling per file, so /tmp/a and /private/tmp/a compare equal.
func pathKey(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

/// Shell command that goes to a folder, or nil if its name has control characters, which a terminal would act on.
func changeFolderCommand(_ path: String) -> String? {
    guard !path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return nil }
    return "cd '" + path.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
}

enum Project {
    static let latexExtensions: Set<String> = ["tex", "sty", "cls", "bib", "bst", "ltx", "tikz", "def"]
    /// A change to one of these files can change the PDF. PDFs are left out: they are usually output.
    static let sourceExtensions = latexExtensions.union(["png", "jpg", "jpeg", "eps", "csv", "dat", "txt"])
    static let skippedFolders: Set<String> = ["build", "node_modules"]

    static func contents(of folder: URL) -> [(url: URL, isFolder: Bool)] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
        return urls.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return (url, values?.isDirectory == true && values?.isPackage != true)
        }.sorted { a, b in
            a.isFolder != b.isFolder ? a.isFolder
                : a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
        }
    }

    /// Files that can affect the PDF. Bounded, so opening a huge folder can't hang the app.
    static func sources(in folder: URL, limit: Int = 5000) -> [URL] {
        var found: [URL] = [], queue = [(folder, 0)], seen = 0
        while !queue.isEmpty {
            let (dir, depth) = queue.removeFirst()
            for item in contents(of: dir) {
                seen += 1
                if seen > limit { return found }
                if item.isFolder {
                    if depth < 6, !skippedFolders.contains(item.url.lastPathComponent) { queue.append((item.url, depth + 1)) }
                } else if sourceExtensions.contains(item.url.pathExtension.lowercased()) {
                    found.append(item.url)
                }
            }
        }
        return found
    }

    /// Files that can be compiled by themselves: those with a \documentclass line.
    static func mainFiles(in sources: [URL]) -> [URL] {
        sources.filter { url in
            guard ["tex", "ltx"].contains(url.pathExtension.lowercased()), let file = try? TextFile(contentsOf: url) else { return false }
            return isMain(file.text)
        }
    }

    static func isMain(_ text: String) -> Bool {
        text.range(of: #"(?m)^[ \t]*\\documentclass"#, options: .regularExpression) != nil
    }

    static func defaultMain(_ files: [URL]) -> URL? {
        files.first { $0.lastPathComponent == "main.tex" } ?? files.first
    }

    static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    static func snapshot(_ sources: [URL]) -> [String: Date] {
        Dictionary(sources.map { (pathKey($0), modified($0) ?? .distantPast) }, uniquingKeysWith: { a, _ in a })
    }
}

/// Text plus the encoding it was read in, so saving doesn't change the encoding.
struct TextFile {
    var text: String
    var encoding: String.Encoding

    struct NotText: LocalizedError { var errorDescription: String? { "This isn't a text file." } }

    init(contentsOf url: URL) throws {
        let data = try Data(contentsOf: url)
        guard data.count < 20_000_000, !data.prefix(8000).contains(0) else { throw NotText() }
        if let utf8 = String(data: data, encoding: .utf8) {
            (text, encoding) = (utf8, .utf8)
        } else if let latin = String(data: data, encoding: .isoLatin1) {
            (text, encoding) = (latin, .isoLatin1)
        } else { throw NotText() }
    }

    static func write(_ text: String, to url: URL, encoding: String.Encoding) throws -> String.Encoding {
        let used = text.canBeConverted(to: encoding) ? encoding : .utf8
        // Follow links, so saving a linked file changes the real file and keeps the link.
        try text.write(to: url.resolvingSymlinksInPath(), atomically: true, encoding: used)
        return used
    }
}

struct Issue: Equatable {
    var isError: Bool
    var file: String
    var line: Int
    var message: String

    /// Reads lines such as "error: sections/intro:12: Undefined control sequence".
    static func parse(_ log: String) -> [Issue] {
        let pattern = try! NSRegularExpression(pattern: #"^(error|warning): (.+?):(\d+): (.+)$"#, options: .anchorsMatchLines)
        var issues: [Issue] = []
        for match in pattern.matches(in: log, range: NSRange(log.startIndex..., in: log)) {
            let parts = (1...4).map { String(log[Range(match.range(at: $0), in: log)!]) }
            let issue = Issue(isError: parts[0] == "error", file: parts[1], line: Int(parts[2]) ?? 1, message: parts[3])
            if !issues.contains(issue) { issues.append(issue) } // TeX repeats warnings on each pass
        }
        return issues
    }

    /// TeX leaves off ".tex" for files it added the extension to.
    func url(relativeTo folder: URL) -> URL? {
        [file, file + ".tex"].map {
            ($0.hasPrefix("/") ? URL(fileURLWithPath: $0) : folder.appendingPathComponent($0)).standardizedFileURL
        }.first {
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: $0.path, isDirectory: &isFolder) && !isFolder.boolValue
        }
    }
}

struct CompileResult {
    var main: URL
    var succeeded: Bool
    var log: String
    var issues: [Issue]
    var seconds: Double
}

enum Tectonic {
    /// The copy inside the app, or else one installed on this Mac.
    static func find() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/tectonic").path
        return [bundled, "\(home)/.local/bin/tectonic", "/opt/homebrew/bin/tectonic", "/usr/local/bin/tectonic", "\(home)/.cargo/bin/tectonic"]
            .first(where: FileManager.default.isExecutableFile(atPath:)).map(URL.init(fileURLWithPath:))
    }

    /// Output goes to the user's cache folder, so projects stay clean.
    static func outputFolder(for main: URL) -> URL {
        let hash = SHA256.hash(data: Data(pathKey(main).utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("localTex/\(hash)")
    }

    static func pdf(for main: URL) -> URL {
        outputFolder(for: main).appendingPathComponent(main.deletingPathExtension().lastPathComponent + ".pdf")
    }

    /// Starts a compile. `done` is called on the main thread, also after the process is terminated.
    static func compile(_ main: URL, using tool: URL, done: @escaping (CompileResult) -> Void) -> Process? {
        let start = Date()
        let process = Process(), pipe = Pipe()
        let out = outputFolder(for: main)
        process.executableURL = tool
        process.arguments = ["--color", "never", "--keep-logs", "--outdir", out.path, main.path]
        process.currentDirectoryURL = main.deletingLastPathComponent()
        var environment = ProcessInfo.processInfo.environment
        // Apps opened from Finder get a short PATH; Tectonic may need to find biber.
        environment["PATH"] = (environment["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin:/Library/TeX/texbin"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        func fail(_ message: String) {
            DispatchQueue.main.async { done(CompileResult(main: main, succeeded: false, log: message, issues: [], seconds: 0)) }
        }
        do {
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            try process.run()
        } catch {
            fail("Couldn't start Tectonic: \(error.localizedDescription)")
            return nil
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let log = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            let succeeded = process.terminationReason == .exit && process.terminationStatus == 0
            let result = CompileResult(main: main, succeeded: succeeded, log: log, issues: Issue.parse(log), seconds: Date().timeIntervalSince(start))
            DispatchQueue.main.async { done(result) }
        }
        return process
    }
}
