// The text side: open files, colors, line numbers.
import AppKit

/// An open file. Its text, undo history and scroll position are kept while another file is showing.
final class Document: NSObject, NSTextStorageDelegate {
    let url: URL
    let storage = NSTextStorage()
    let undo = UndoManager()
    var encoding: String.Encoding
    var diskDate: Date?
    var isEdited = false
    var selection = NSRange(location: 0, length: 0)
    var scroll = NSPoint.zero
    private let isLatex: Bool

    static let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    static let attributes: [NSAttributedString.Key: Any] = {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.15
        return [.font: font, .foregroundColor: NSColor.textColor, .paragraphStyle: style]
    }()

    init(url: URL) throws {
        self.url = url
        let date = Project.modified(url)
        let file = try TextFile(contentsOf: url)
        encoding = file.encoding
        diskDate = date
        isLatex = Project.latexExtensions.contains(url.pathExtension.lowercased())
        super.init()
        storage.delegate = self
        storage.setAttributedString(NSAttributedString(string: file.text, attributes: Self.attributes))
    }

    var changedOnDisk: Bool { Project.modified(url) != diskDate }

    func save() throws {
        encoding = try TextFile.write(storage.string, to: url, encoding: encoding)
        diskDate = Project.modified(url)
        isEdited = false
    }

    /// Takes the version on disk. Returns false if the text was already the same.
    @discardableResult func reload() throws -> Bool {
        let date = Project.modified(url)
        let file = try TextFile(contentsOf: url)
        diskDate = date
        encoding = file.encoding
        isEdited = false
        guard file.text != storage.string else { return false }
        undo.removeAllActions()
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length),
                                  with: NSAttributedString(string: file.text, attributes: Self.attributes))
        return true
    }

    // MARK: Colors

    private static let rules: [(NSRegularExpression, Int, NSColor)] = [
        (try! NSRegularExpression(pattern: #"(?<!\\)\$[^$\n]+\$"#), 0, .systemGreen),
        (try! NSRegularExpression(pattern: #"[{}\[\]]"#), 0, .secondaryLabelColor),
        (try! NSRegularExpression(pattern: #"\\(?:[A-Za-z@]+\*?|[^A-Za-z@\s])"#), 0, .systemBlue),
        (try! NSRegularExpression(pattern: #"\\(?:begin|end)\{([^}\n]*)\}"#), 1, .systemPurple),
        (try! NSRegularExpression(pattern: #"(?<!\\)(?:\\\\)*(%.*)"#), 1, .systemGray),
    ]

    func textStorage(_ storage: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions, range: NSRange, changeInLength delta: Int) {
        guard isLatex, mask.contains(.editedCharacters) else { return }
        let lines = (storage.string as NSString).lineRange(for: range)
        storage.addAttribute(.foregroundColor, value: NSColor.textColor, range: lines)
        for (pattern, group, color) in Self.rules {
            pattern.enumerateMatches(in: storage.string, range: lines) { match, _, _ in
                guard let found = match?.range(at: group), found.location != NSNotFound else { return }
                storage.addAttribute(.foregroundColor, value: color, range: found)
            }
        }
    }
}

final class LineNumbers: NSRulerView {
    private weak var textView: NSTextView?
    private var starts: [Int]? // where each line begins; rebuilt after a change

    init(_ textView: NSTextView, in scrollView: NSScrollView) {
        self.textView = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 44
        clipsToBounds = true
    }
    required init(coder: NSCoder) { fatalError() }

    func textChanged() { starts = nil; needsDisplay = true }

    private func lineStarts(_ text: NSString) -> [Int] {
        if let starts { return starts }
        var result = [0], position = 0
        while position < text.length {
            var end = 0, contentsEnd = 0
            text.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: position, length: 0))
            if end > contentsEnd { result.append(end) }
            position = end
        }
        starts = result
        return result
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        drawHashMarksAndLabels(in: dirtyRect)
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView, let layout = textView.layoutManager, let container = textView.textContainer else { return }
        let text = textView.string as NSString, starts = lineStarts(text)
        let offset = convert(NSPoint.zero, from: textView).y + textView.textContainerOrigin.y
        let glyphs = layout.glyphRange(forBoundingRect: textView.visibleRect, in: container)
        let visible = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var low = 0, high = starts.count - 1 // last line starting at or before the first visible character
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= visible.location { low = middle } else { high = middle - 1 }
        }
        let current = textView.selectedRange().location
        for line in low..<starts.count where starts[line] <= NSMaxRange(visible) {
            let start = starts[line]
            let next = line + 1 < starts.count ? starts[line + 1] : Int.max
            let box = start < text.length
                ? layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: start), effectiveRange: nil)
                : layout.extraLineFragmentRect
            let isCurrent = current >= start && current < next
            let label = NSAttributedString(string: "\(line + 1)", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: isCurrent ? NSColor.labelColor : NSColor.tertiaryLabelColor,
            ])
            let size = label.size()
            label.draw(at: NSPoint(x: ruleThickness - size.width - 8, y: offset + box.minY + (box.height - size.height) / 2 + 1))
        }
    }
}

final class CodeView: NSTextView {
    /// Adds "% " to the start of the selected lines, or removes it if they all have it.
    @objc func toggleComment(_ sender: Any?) {
        let text = string as NSString
        let range = text.lineRange(for: selectedRange())
        var lines = text.substring(with: range).components(separatedBy: "\n")
        let last = lines.count > 1 && lines.last == "" ? lines.removeLast() : nil
        let filled = lines.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let remove = !filled.isEmpty && filled.allSatisfy { $0.drop(while: { $0 == " " || $0 == "\t" }).hasPrefix("%") }
        lines = lines.map { line in
            guard !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return line }
            return remove ? line.replacingOccurrences(of: #"^([ \t]*)% ?"#, with: "$1", options: .regularExpression) : "% " + line
        }
        if let last { lines.append(last) }
        let result = lines.joined(separator: "\n")
        guard shouldChangeText(in: range, replacementString: result) else { return }
        textStorage?.replaceCharacters(in: range, with: NSAttributedString(string: result, attributes: Document.attributes))
        didChangeText()
        let trailing = result.hasSuffix("\n") ? 1 : 0
        setSelectedRange(NSRange(location: range.location, length: (result as NSString).length - trailing))
    }

    // Text pasted from a web page or PDF arrives without its fonts and colors.
    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }
}

final class EditorPane: NSView, NSTextViewDelegate {
    let scrollView = NSScrollView()
    let textView: CodeView
    private(set) var document: Document?
    private let numbers: LineNumbers
    // Held here because a text storage owns its layout manager, and storages come and go.
    private let layout = NSLayoutManager()
    private let blank = NSTextStorage()
    var onEdit: () -> Void = {}

    init() {
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        blank.addLayoutManager(layout)
        textView = CodeView(frame: .zero, textContainer: container)
        numbers = LineNumbers(textView, in: scrollView)
        super.init(frame: .zero)

        textView.isVerticallyResizable = true
        textView.autoresizingMask = .width
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: 4, height: 8)
        textView.isRichText = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.typingAttributes = Document.attributes
        // These would silently change LaTeX source.
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.delegate = self

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.verticalRulerView = numbers
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: nil) { [weak self] _ in
            self?.numbers.needsDisplay = true
        }
        fill(with: scrollView)
        scrollView.isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ new: Document?) {
        if let document {
            document.selection = textView.selectedRange()
            document.scroll = scrollView.contentView.bounds.origin
        }
        document = new
        scrollView.isHidden = new == nil
        textView.breakUndoCoalescing()
        textView.setSelectedRange(NSRange(location: 0, length: 0)) // the old cursor may be past the new file's end
        guard let new else { return layout.replaceTextStorage(blank) }
        layout.replaceTextStorage(new.storage)
        textView.typingAttributes = Document.attributes
        numbers.textChanged()
        restore(new.selection, new.scroll)
        window?.makeFirstResponder(textView)
    }

    /// Reloads the shown file from disk, keeping the cursor and scroll position.
    func reload(_ target: Document) throws {
        let selection = textView.selectedRange(), scroll = scrollView.contentView.bounds.origin
        guard try target.reload(), target === document else { return }
        numbers.textChanged()
        restore(selection, scroll)
    }

    private func restore(_ selection: NSRange, _ scroll: NSPoint) {
        let length = textView.textStorage?.length ?? 0
        let start = min(selection.location, length)
        textView.setSelectedRange(NSRange(location: start, length: min(selection.length, length - start)))
        if let container = textView.textContainer { textView.layoutManager?.ensureLayout(for: container) }
        textView.sizeToFit()
        textView.scroll(scroll)
    }

    func select(line: Int) {
        let text = textView.string as NSString
        var position = 0
        for _ in 1..<max(line, 1) where position < text.length { position = NSMaxRange(text.lineRange(for: NSRange(location: position, length: 0))) }
        let range = text.lineRange(for: NSRange(location: position, length: 0))
        textView.setSelectedRange(range)
        textView.scrollRangeToVisible(range)
        textView.showFindIndicator(for: range)
        window?.makeFirstResponder(textView)
    }

    func undoManager(for view: NSTextView) -> UndoManager? { document?.undo }
    func textDidChange(_ notification: Notification) {
        document?.isEdited = true
        numbers.textChanged()
        onEdit()
    }
    func textViewDidChangeSelection(_ notification: Notification) { numbers.needsDisplay = true }
}

extension NSView {
    func fill(with child: NSView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: leadingAnchor), child.trailingAnchor.constraint(equalTo: trailingAnchor),
            child.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor), child.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
}
