// The list of project files on the far left.
import AppKit

final class FileNode: NSObject {
    let url: URL
    let isFolder: Bool
    private(set) var loaded: [FileNode]?

    init(_ url: URL, isFolder: Bool) { self.url = url; self.isFolder = isFolder }

    var children: [FileNode] {
        if loaded == nil { refresh() }
        return loaded ?? []
    }

    /// Rereads folders that have been opened. Unchanged files keep their node, so open folders stay open.
    @discardableResult func refresh() -> Bool {
        guard isFolder else { return false }
        let old = loaded ?? []
        let new = Project.contents(of: url).map { item in
            old.first { $0.url.path == item.url.path && $0.isFolder == item.isFolder } ?? FileNode(item.url, isFolder: item.isFolder)
        }
        var changed = loaded == nil || new != old
        loaded = new
        for child in new where child.loaded != nil { changed = child.refresh() || changed }
        return changed
    }
}

final class FileList: NSScrollView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    private let outline = NSOutlineView()
    private var root: FileNode?
    private var isUpdating = false
    var onOpen: (URL) -> Void = { _ in }
    var onTerminal: (URL) -> Void = { _ in }
    var isEdited: (URL) -> Bool = { _ in false }

    init() {
        super.init(frame: .zero)
        let column = NSTableColumn(identifier: .init("name"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        outline.dataSource = self
        outline.delegate = self
        outline.menu = NSMenu()
        outline.menu?.delegate = self
        documentView = outline
        hasVerticalScroller = true
        drawsBackground = false
    }
    required init?(coder: NSCoder) { fatalError() }

    func open(_ folder: URL) {
        root = FileNode(folder, isFolder: true)
        outline.reloadData()
    }

    func refresh() {
        guard let root, root.refresh() else { return }
        update { outline.reloadData() }
    }

    func redrawNames() {
        let rows = IndexSet(integersIn: 0..<outline.numberOfRows)
        update { outline.reloadData(forRowIndexes: rows, columnIndexes: [0]) }
    }

    /// Selects a file, opening the folders above it.
    func select(_ url: URL?) {
        guard let url, let root else { return update { outline.deselectAll(nil) } }
        let target = pathKey(url)
        var node = root
        while node.isFolder {
            guard let next = node.children.first(where: { let key = pathKey($0.url); return key == target || ($0.isFolder && target.hasPrefix(key + "/")) }) else { return }
            if next.isFolder { outline.expandItem(next) }
            node = next
        }
        update {
            let row = outline.row(forItem: node)
            guard row >= 0 else { return }
            outline.selectRowIndexes([row], byExtendingSelection: false)
            outline.scrollRowToVisible(row)
        }
    }

    private func update(_ change: () -> Void) {
        let selected = outline.item(atRow: outline.selectedRow) as? FileNode
        let wasUpdating = isUpdating
        isUpdating = true
        change()
        if outline.selectedRow < 0, let selected, outline.row(forItem: selected) >= 0 {
            outline.selectRowIndexes([outline.row(forItem: selected)], byExtendingSelection: false)
        }
        isUpdating = wasUpdating
    }

    func outlineView(_ view: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { ((item as? FileNode) ?? root)?.children.count ?? 0 }
    func outlineView(_ view: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { ((item as? FileNode) ?? root!).children[index] }
    func outlineView(_ view: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? FileNode)?.isFolder == true }

    func outlineView(_ view: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? FileNode else { return nil }
        let id = NSUserInterfaceItemIdentifier("file")
        let cell = view.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? {
            let cell = NSTableCellView(), icon = NSImageView(), label = NSTextField(labelWithString: "")
            cell.identifier = id
            cell.imageView = icon
            cell.textField = label
            label.lineBreakMode = .byTruncatingMiddle
            for child in [icon, label] { child.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(child) }
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor), icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 18),
                label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor), label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }()
        let symbol: String
        switch node.url.pathExtension.lowercased() {
        case _ where node.isFolder: symbol = "folder"
        case "tex", "ltx": symbol = "doc.text"
        case "pdf": symbol = "doc.richtext"
        case "png", "jpg", "jpeg", "gif", "eps", "svg": symbol = "photo"
        default: symbol = "doc"
        }
        let edited = isEdited(node.url)
        cell.imageView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: node.isFolder ? "Folder" : "File")
        cell.textField?.stringValue = node.url.lastPathComponent + (edited ? " •" : "")
        cell.textField?.setAccessibilityLabel(node.url.lastPathComponent + (edited ? ", not saved" : ""))
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdating, let node = outline.item(atRow: outline.selectedRow) as? FileNode, !node.isFolder else { return }
        onOpen(node.url)
    }

    // MARK: Right-click menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard root != nil else { return }
        menu.addItem(withTitle: "New File…", action: #selector(newFile), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Open in Terminal", action: #selector(openTerminal), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Show in Finder", action: #selector(showInFinder), keyEquivalent: "").target = self
    }

    private var clicked: FileNode? { outline.clickedRow >= 0 ? outline.item(atRow: outline.clickedRow) as? FileNode : root }

    @objc private func showInFinder() {
        if let clicked { NSWorkspace.shared.activateFileViewerSelecting([clicked.url]) }
    }

    /// The clicked folder, or the folder of the clicked file.
    @objc private func openTerminal() {
        if let clicked { onTerminal(clicked.isFolder ? clicked.url : clicked.url.deletingLastPathComponent()) }
    }

    @objc func newFile() {
        guard let root, let window else { return }
        let node = outline.clickedRow >= 0 ? clicked ?? root : root
        let panel = NSSavePanel()
        panel.title = "New File"
        panel.prompt = "Create"
        panel.nameFieldStringValue = "untitled.tex"
        panel.directoryURL = node.isFolder ? node.url : node.url.deletingLastPathComponent()
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            do {
                try Data().write(to: url)
                self.refresh()
                self.onOpen(url)
                self.select(url)
            } catch { NSAlert(error: error).runModal() }
        }
    }
}
