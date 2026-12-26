// The PDF on the right, with compile messages below it when there is a problem.
import AppKit
import PDFKit

final class PreviewPane: NSView, NSTextViewDelegate {
    let pdfView = PDFView()
    private let logScroll = NSTextView.scrollableTextView()
    private let placeholder = NSTextField(wrappingLabelWithString: "")
    private let empty = NSStackView() // the logo and a message, shown when there is no PDF
    private var logText: NSTextView { logScroll.documentView as! NSTextView }
    private var links: [Issue] = []
    private var shown: URL?
    var onIssue: (Issue) -> Void = { _ in }

    init() {
        super.init(frame: .zero)
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        logText.isEditable = false
        logText.textContainerInset = NSSize(width: 6, height: 8)
        logText.delegate = self
        logText.setAccessibilityLabel("Compile messages")
        let stack = NSStackView(views: [pdfView, logScroll])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.detachesHiddenViews = true
        fill(with: stack)
        placeholder.textColor = .secondaryLabelColor
        placeholder.alignment = .center
        let logo = NSImageView(image: NSApp.applicationIconImage)
        logo.imageScaling = .scaleProportionallyUpOrDown
        logo.setAccessibilityElement(false)
        empty.orientation = .vertical
        empty.setViews([logo, placeholder], in: .center)
        empty.translatesAutoresizingMaskIntoConstraints = false
        addSubview(empty)
        let height = logScroll.heightAnchor.constraint(equalTo: heightAnchor, multiplier: 0.3)
        NSLayoutConstraint.activate([
            height,
            pdfView.widthAnchor.constraint(equalTo: stack.widthAnchor), logScroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            logo.widthAnchor.constraint(equalToConstant: 112), logo.heightAnchor.constraint(equalToConstant: 112),
            empty.centerXAnchor.constraint(equalTo: pdfView.centerXAnchor), empty.centerYAnchor.constraint(equalTo: pdfView.centerYAnchor),
            empty.widthAnchor.constraint(lessThanOrEqualTo: pdfView.widthAnchor, constant: -40),
        ])
        logScroll.isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    var isLogVisible: Bool {
        get { !logScroll.isHidden }
        set { logScroll.isHidden = !newValue }
    }

    func say(_ message: String) {
        placeholder.stringValue = message
        empty.isHidden = pdfView.document != nil
    }

    /// Shows a PDF. If it is a new version of the one showing, the page, position and zoom stay the same.
    func show(_ url: URL?) {
        // Read into memory, so the next compile can't change the file under the viewer.
        let new = url.flatMap { try? Data(contentsOf: $0) }.flatMap { PDFDocument(data: $0) }
        let inner = pdfView.documentView?.enclosingScrollView
        let position = shown == url && pdfView.document != nil ? inner?.contentView.bounds.origin : nil
        let scale = pdfView.scaleFactor, fits = pdfView.autoScales
        shown = url
        pdfView.document = new
        empty.isHidden = new != nil
        guard new != nil, let position else { return }
        if !fits { pdfView.scaleFactor = scale }
        pdfView.layoutDocumentView()
        if let clip = pdfView.documentView?.enclosingScrollView {
            clip.contentView.scroll(to: position)
            clip.reflectScrolledClipView(clip.contentView)
        }
    }

    func showLog(_ result: CompileResult) {
        let text = NSMutableAttributedString()
        func add(_ string: String, _ color: NSColor, _ font: NSFont, link: Int? = nil) {
            var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: color, .font: font]
            if let link { attributes[.link] = "\(link)" }
            text.append(NSAttributedString(string: string, attributes: attributes))
        }
        links = result.issues.filter(\.isError) + result.issues.filter { !$0.isError }
        let body = NSFont.systemFont(ofSize: 12), mono = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        for (index, issue) in links.enumerated() {
            add(issue.isError ? "Error  " : "Warning  ", issue.isError ? .systemRed : .systemOrange, .boldSystemFont(ofSize: 12))
            add("\(issue.file), line \(issue.line)", .linkColor, body, link: index)
            add("  \(issue.message)\n", .labelColor, body)
        }
        if !links.isEmpty { add("\n", .labelColor, body) }
        let log = result.log.split(separator: "\n").filter { !$0.hasPrefix("note: downloading") }.joined(separator: "\n")
        add(log, .secondaryLabelColor, mono)
        logText.textStorage?.setAttributedString(text)
        logText.scroll(.zero)
    }

    func clearLog() { links = []; logText.string = "" }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at index: Int) -> Bool {
        guard let number = (link as? String).flatMap(Int.init), links.indices.contains(number) else { return false }
        onIssue(links[number])
        return true
    }
}
