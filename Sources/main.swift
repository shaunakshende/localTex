// The window, menus, and what happens when files change.
import AppKit
import PDFKit
import QuickLookUI
import UniformTypeIdentifiers

final class App: NSObject, NSApplicationDelegate, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation {
    private var window: NSWindow!
    private let split = NSSplitViewController()
    private let files = FileList()
    private let editor = EditorPane()
    private let preview = PreviewPane()
    private let terminal = TerminalPane()
    private let middleSplit = NSSplitViewController() // the editor, with the terminal below it
    private let quickLook = QLPreviewView(frame: .zero, style: .normal)!
    private let mainMenuButton = NSPopUpButton()
    private let compileButton = NSButton(title: "Compile", target: nil, action: #selector(compile(_:)))
    private let autoButton = NSButton(checkboxWithTitle: "Auto", target: nil, action: #selector(toggleAuto(_:)))

    private var folder: URL?
    private var documents: [String: Document] = [:]
    private var mainFiles: [URL] = []
    private var mainFile: URL?
    private var watcher: FSEventStreamRef?
    private var process: Process?
    private var compileID = 0
    private var compileAgain = false
    private var compiled: [String: Date] = [:] // file dates when the last compile started

    private var autoCompile: Bool {
        get { UserDefaults.standard.object(forKey: "autoCompile") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoCompile"); autoButton.state = newValue ? .on : .off }
    }
    private var edited: [Document] { documents.values.filter(\.isEdited).sorted { $0.url.path < $1.url.path } }

    // MARK: Starting up

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        buildMenus()
        buildWindow()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        guard folder == nil else { return }
        if let path = UserDefaults.standard.string(forKey: "folder"), FileManager.default.fileExists(atPath: path) {
            open(URL(fileURLWithPath: path))
        } else { openFolder(nil) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let sheet = window.attachedSheet { window.endSheet(sheet) } // the Open dialog shown at first launch
        if let url = urls.first { open(url) }
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
    func applicationDidBecomeActive(_ notification: Notification) { if folder != nil { filesChanged() } }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply { finishEdits() && finishTerminal() ? .terminateNow : .terminateCancel }
    func applicationWillTerminate(_ notification: Notification) { process?.terminate(); terminal.stop() }
    func windowShouldClose(_ sender: NSWindow) -> Bool { NSApp.terminate(nil); return false }

    private func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1360, height: 860),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "localTex"
        window.delegate = self
        window.isReleasedWhenClosed = false

        let left = NSView(), text = NSView()
        let logo = NSButton(title: " localTex", target: NSApp, action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        let icon = NSApp.applicationIconImage.copy() as! NSImage
        icon.size = NSSize(width: 26, height: 26)
        logo.image = icon
        logo.imagePosition = .imageLeading
        logo.isBordered = false
        logo.contentTintColor = .secondaryLabelColor
        logo.toolTip = "About localTex"
        for view in [files, logo] { view.translatesAutoresizingMaskIntoConstraints = false; left.addSubview(view) }
        NSLayoutConstraint.activate([
            files.topAnchor.constraint(equalTo: left.safeAreaLayoutGuide.topAnchor),
            files.leadingAnchor.constraint(equalTo: left.leadingAnchor), files.trailingAnchor.constraint(equalTo: left.trailingAnchor),
            logo.topAnchor.constraint(equalTo: files.bottomAnchor, constant: 6), logo.bottomAnchor.constraint(equalTo: left.bottomAnchor, constant: -8),
            logo.leadingAnchor.constraint(equalTo: left.leadingAnchor, constant: 12),
        ])
        text.fill(with: editor)
        text.fill(with: quickLook)
        quickLook.isHidden = true
        func controller(_ view: NSView) -> NSViewController {
            let controller = NSViewController()
            controller.view = view
            return controller
        }
        func add(_ item: NSSplitViewItem, to split: NSSplitViewController, minimum: CGFloat, priority: Float) {
            item.minimumThickness = minimum
            item.holdingPriority = NSLayoutConstraint.Priority(priority)
            split.addSplitViewItem(item)
        }
        middleSplit.splitView.isVertical = false
        middleSplit.splitView.dividerStyle = .thin
        add(NSSplitViewItem(viewController: controller(text)), to: middleSplit, minimum: 120, priority: 250)
        add(NSSplitViewItem(viewController: controller(terminal)), to: middleSplit, minimum: 80, priority: 260)
        middleSplit.splitViewItems[1].isCollapsed = true
        add(NSSplitViewItem(sidebarWithViewController: controller(left)), to: split, minimum: 150, priority: 260)
        add(NSSplitViewItem(viewController: middleSplit), to: split, minimum: 280, priority: 250)
        add(NSSplitViewItem(viewController: controller(preview)), to: split, minimum: 280, priority: 251)
        window.contentViewController = split
        let toolbar = NSToolbar(identifier: "main")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.setContentSize(NSSize(width: 1360, height: 860))
        window.center()
        window.setFrameAutosaveName("main")
        let hasLayout = UserDefaults.standard.bool(forKey: "hasLayout")
        split.splitView.autosaveName = "panes"
        if !hasLayout {
            window.layoutIfNeeded()
            let width = split.splitView.bounds.width
            split.splitView.setPosition(190, ofDividerAt: 0)
            split.splitView.setPosition(190 + (width - 190) / 2, ofDividerAt: 1)
            UserDefaults.standard.set(true, forKey: "hasLayout")
        }

        mainMenuButton.target = self
        mainMenuButton.action = #selector(chooseMain(_:))
        mainMenuButton.toolTip = "The file to compile"
        mainMenuButton.setAccessibilityLabel("File to compile")
        compileButton.target = self
        compileButton.bezelStyle = .rounded
        compileButton.toolTip = "Save and compile (⌘R)"
        autoButton.target = self
        autoButton.toolTip = "Compile when a file is saved, here or in another app"
        autoButton.state = autoCompile ? .on : .off

        files.onOpen = { [weak self] in self?.show($0) }
        files.onTerminal = { [weak self] folder in
            guard let self else { return }
            self.showTerminal(in: folder)
            self.terminal.go(to: folder)
        }
        terminal.onHide = { [weak self] in self?.hideTerminal() }
        files.isEdited = { [weak self] in self?.documents[pathKey($0)]?.isEdited == true }
        editor.onEdit = { [weak self] in self?.updateTitle() }
        preview.onIssue = { [weak self] in self?.go(to: $0) }
        preview.say("Open a folder that contains a .tex file.")
    }

    // MARK: Toolbar

    private static let mainItem = NSToolbarItem.Identifier("mainFile"), compileItem = NSToolbarItem.Identifier("compile"),
                       autoItem = NSToolbarItem.Identifier("auto"), logItem = NSToolbarItem.Identifier("log"), exportItem = NSToolbarItem.Identifier("export"),
                       terminalItem = NSToolbarItem.Identifier("terminal")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, Self.mainItem, Self.compileItem, Self.autoItem, Self.logItem, Self.terminalItem, Self.exportItem]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        func symbol(_ name: String, _ label: String, _ action: Selector) {
            item.image = NSImage(systemSymbolName: name, accessibilityDescription: label)
            item.label = label
            item.toolTip = label
            item.isBordered = true
            item.target = self
            item.action = action
        }
        switch id {
        case Self.mainItem: item.view = mainMenuButton; item.label = "File to Compile"
        case Self.compileItem: item.view = compileButton; item.label = "Compile"
        case Self.autoItem: item.view = autoButton; item.label = "Compile Automatically"
        case Self.logItem: symbol("text.alignleft", "Compile Messages", #selector(toggleLog(_:)))
        case Self.terminalItem: symbol("terminal", "Terminal (⌃`)", #selector(toggleTerminal(_:)))
        case Self.exportItem: symbol("square.and.arrow.down", "Export PDF", #selector(exportPDF(_:)))
        default: return nil
        }
        return item
    }

    // MARK: Opening

    @objc func openFolder(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.folder, UTType(filenameExtension: "tex") ?? .plainText]
        panel.message = "Choose a LaTeX project folder, or a .tex file in it."
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = panel.url { DispatchQueue.main.async { self?.open(url) } }
        }
    }

    private func open(_ url: URL) {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { return }
        let new = isFolder.boolValue ? url : url.deletingLastPathComponent()
        if folder.map(pathKey) != pathKey(new) {
            guard finishEdits() else { return }
            stopCompile()
            editor.show(nil)
            documents = [:]
            folder = new
            mainFile = nil
            compiled = [:]
            preview.show(nil)
            preview.clearLog()
            preview.isLogVisible = false
            preview.say("")
            UserDefaults.standard.set(new.path, forKey: "folder")
            NSDocumentController.shared.noteNewRecentDocumentURL(new)
            files.open(new)
            terminal.follow(new)
            watch(new)
            findMainFiles()
            let saved = UserDefaults.standard.dictionary(forKey: "mainFiles")?[pathKey(new)] as? String
            if isFolder.boolValue { setMain(mainFiles.first { pathKey($0) == saved } ?? Project.defaultMain(mainFiles)) }
        }
        if !isFolder.boolValue {
            show(url)
            if mainFile == nil { setMain(Project.defaultMain(mainFiles)) }
        } else if editor.document == nil, let mainFile { show(mainFile) }
        updateTitle()
    }

    private func show(_ url: URL) {
        let key = pathKey(url)
        if documents[key] == nil {
            do { documents[key] = try Document(url: url) } catch {
                // Pictures, PDFs and other files get a read-only preview.
                editor.show(nil)
                quickLook.previewItem = url as NSURL
                quickLook.isHidden = false
                updateTitle(url)
                return
            }
        }
        quickLook.previewItem = nil
        quickLook.isHidden = true
        if editor.document !== documents[key] { editor.show(documents[key]) }
        files.select(url)
        updateTitle()
        if let main = mainFiles.first(where: { pathKey($0) == key }) { setMain(main) }
    }

    private func go(to issue: Issue) {
        guard let mainFile, let url = issue.url(relativeTo: mainFile.deletingLastPathComponent()) else { return NSSound.beep() }
        show(url)
        editor.select(line: issue.line)
    }

    private func updateTitle(_ previewed: URL? = nil) {
        let url = previewed ?? editor.document?.url ?? folder
        window.title = url?.lastPathComponent ?? "localTex"
        let hasEdits = !edited.isEmpty
        if window.isDocumentEdited != hasEdits || hasEdits { files.redrawNames() }
        window.isDocumentEdited = hasEdits
    }

    // MARK: Which file to compile

    private func findMainFiles() {
        guard let folder else { return }
        mainFiles = Project.mainFiles(in: Project.sources(in: folder))
        if let current = mainFile, !mainFiles.contains(where: { pathKey($0) == pathKey(current) }) { mainFile = nil }
        fillMainMenu()
    }

    private func fillMainMenu() {
        mainMenuButton.removeAllItems()
        let base = folder.map { pathKey($0) + "/" } ?? ""
        for url in mainFiles {
            let key = pathKey(url)
            let item = NSMenuItem(title: key.hasPrefix(base) ? String(key.dropFirst(base.count)) : url.lastPathComponent, action: nil, keyEquivalent: "")
            item.representedObject = url
            mainMenuButton.menu?.addItem(item)
            if key == mainFile.map(pathKey) { mainMenuButton.select(item) }
        }
        mainMenuButton.isEnabled = !mainFiles.isEmpty
        compileButton.isEnabled = !mainFiles.isEmpty
        if mainFiles.isEmpty {
            mainMenuButton.addItem(withTitle: "No main file")
            preview.say("Nothing to compile yet. A main file needs a \\documentclass line.")
        }
        mainMenuButton.sizeToFit()
    }

    @objc private func chooseMain(_ sender: NSPopUpButton) {
        guard let url = sender.selectedItem?.representedObject as? URL else { return }
        setMain(url)
        show(url)
    }

    private func setMain(_ url: URL?) {
        guard url.map(pathKey) != mainFile.map(pathKey) else { return }
        stopCompile()
        mainFile = url
        fillMainMenu()
        guard let url, let folder else { return }
        var saved = UserDefaults.standard.dictionary(forKey: "mainFiles") ?? [:]
        saved[pathKey(folder)] = pathKey(url)
        UserDefaults.standard.set(saved, forKey: "mainFiles")
        preview.clearLog()
        preview.isLogVisible = false
        preview.show(Tectonic.pdf(for: url)) // the last PDF, until the new one is ready
        startCompile()
    }

    // MARK: Saving

    /// Returns false if the file couldn't be saved or the user cancelled.
    private func save(_ document: Document) -> Bool {
        if document.changedOnDisk, let disk = try? TextFile(contentsOf: document.url), disk.text != document.storage.string {
            let alert = NSAlert()
            alert.messageText = "“\(document.url.lastPathComponent)” was changed by another app."
            alert.informativeText = "Saving will replace those changes. Reloading will discard your unsaved edits."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Save Anyway")
            alert.addButton(withTitle: "Reload")
            switch alert.runModal() {
            case .alertSecondButtonReturn: break
            case .alertThirdButtonReturn: return attempt { try editor.reload(document) }
            default: return false
            }
        }
        return attempt { try document.save() }
    }

    private func attempt(_ action: () throws -> Void) -> Bool {
        do { try action(); return true } catch { NSAlert(error: error).runModal(); return false }
    }

    private func saveAll() -> Bool {
        editor.textView.breakUndoCoalescing()
        let result = edited.allSatisfy(save)
        updateTitle()
        return result
    }

    @objc func saveDocument(_ sender: Any?) {
        guard saveAll() else { return }
        findMainFiles()
        if autoCompile { startCompileIfChanged() }
    }

    /// Asks about unsaved edits. Returns false if the user cancelled.
    private func finishEdits() -> Bool {
        let names = edited.map(\.url.lastPathComponent)
        guard !names.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = names.count == 1 ? "Save your changes to “\(names[0])”?" : "Save your changes to \(names.count) files?"
        alert.informativeText = names.count == 1 ? "Your changes will be lost if you don’t save them." : names.joined(separator: "\n")
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don’t Save").hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn: return saveAll()
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    // MARK: Changes made by other apps

    private func watch(_ folder: URL) {
        if let watcher { FSEventStreamStop(watcher); FSEventStreamInvalidate(watcher); FSEventStreamRelease(watcher) }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        watcher = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            Unmanaged<App>.fromOpaque(info!).takeUnretainedValue().filesChanged()
        }, &context, [folder.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone))
        if let watcher { FSEventStreamSetDispatchQueue(watcher, .main); FSEventStreamStart(watcher) }
    }

    private func filesChanged() {
        files.refresh()
        // Unsaved edits are never replaced here; saving asks what to do.
        for document in documents.values where !document.isEdited && document.changedOnDisk { try? editor.reload(document) }
        findMainFiles()
        if mainFile == nil { setMain(Project.defaultMain(mainFiles)) } else if autoCompile { startCompileIfChanged() }
    }

    // MARK: Compiling

    @objc func compile(_ sender: Any?) {
        if process != nil, sender as? NSButton === compileButton { return stopCompile() }
        guard saveAll() else { return }
        findMainFiles()
        startCompile()
    }

    private func startCompileIfChanged() {
        guard let folder, Project.snapshot(Project.sources(in: folder)) != compiled else { return }
        startCompile()
    }

    private func startCompile() {
        guard let folder, let mainFile else { return }
        compiled = Project.snapshot(Project.sources(in: folder))
        if process != nil { compileAgain = true; return }
        guard let tool = Tectonic.find() else {
            preview.say("Tectonic isn’t installed.")
            window.subtitle = "Tectonic isn’t installed"
            return
        }
        compileID += 1
        let id = compileID
        window.subtitle = "Compiling…"
        preview.say("Compiling…")
        compileButton.title = "Stop"
        process = Tectonic.compile(mainFile, using: tool) { [weak self] in
            guard let self, self.compileID == id else { return } // stopped, or another file was chosen
            self.finished($0)
        }
    }

    private func stopCompile() {
        compileID += 1
        compileAgain = false
        process?.terminate()
        process = nil
        compileButton.title = "Compile"
        if folder != nil { window.subtitle = "Stopped"; preview.say("Stopped.") }
    }

    private func finished(_ result: CompileResult) {
        process = nil
        compileButton.title = "Compile"
        if compileAgain { compileAgain = false; return startCompile() }
        let errors = result.issues.filter(\.isError).count, warnings = result.issues.count - errors
        preview.showLog(result)
        if result.succeeded {
            preview.show(Tectonic.pdf(for: result.main))
            preview.isLogVisible = false
            window.subtitle = String(format: "Compiled in %.1f s", result.seconds) + (warnings == 0 ? "" : warnings == 1 ? ", 1 warning" : ", \(warnings) warnings")
        } else {
            preview.isLogVisible = true
            let count = errors > 1 ? "\(errors) errors" : "Didn’t compile"
            window.subtitle = preview.pdfView.document == nil ? count : count + ". Showing the last PDF."
            preview.say("Didn’t compile. See the messages below.")
        }
    }

    @objc func toggleLog(_ sender: Any?) { preview.isLogVisible.toggle() }
    @objc func toggleAuto(_ sender: Any?) { autoCompile.toggle() }

    @objc func exportPDF(_ sender: Any?) {
        guard let mainFile, let data = try? Data(contentsOf: Tectonic.pdf(for: mainFile)) else { return NSSound.beep() }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = Tectonic.pdf(for: mainFile).lastPathComponent
        panel.directoryURL = mainFile.deletingLastPathComponent()
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = panel.url { _ = self?.attempt { try data.write(to: url, options: .atomic) } }
        }
    }

    @objc func newFile(_ sender: Any?) { files.newFile() }

    // MARK: Terminal

    @objc func toggleTerminal(_ sender: Any?) {
        guard let folder else { return NSSound.beep() }
        if middleSplit.splitViewItems[1].isCollapsed { showTerminal(in: folder) } else { hideTerminal() }
    }

    private func showTerminal(in folder: URL) {
        let item = middleSplit.splitViewItems[1]
        if item.isCollapsed {
            item.isCollapsed = false
            window.layoutIfNeeded()
            let height = middleSplit.splitView.bounds.height
            if terminal.bounds.height < 120 { middleSplit.splitView.setPosition(height * 0.65, ofDividerAt: 0) }
            window.layoutIfNeeded()
        }
        terminal.start(in: folder)
        terminal.focus()
    }

    @objc func splitTerminal(_ sender: Any?) {
        guard let folder else { return NSSound.beep() }
        if middleSplit.splitViewItems[1].isCollapsed { showTerminal(in: folder) } else { terminal.splitShell() }
    }
    @objc func nextTerminal(_ sender: NSMenuItem) { terminal.focusNext(sender.tag) }

    /// The shells keep running while they are hidden.
    private func hideTerminal() {
        let hadFocus = terminal.hasFocus || window.firstResponder === window
        middleSplit.splitViewItems[1].isCollapsed = true
        if hadFocus, editor.document != nil { window.makeFirstResponder(editor.textView) }
    }

    /// Asks before quitting ends a program that is running in the terminal.
    private func finishTerminal() -> Bool {
        guard terminal.isBusy else { return true }
        let alert = NSAlert()
        alert.messageText = "A program is still running in the terminal."
        alert.informativeText = "Quitting localTex will stop it."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    @objc func zoomInPDF(_ sender: Any?) { preview.pdfView.zoomIn(sender) }
    @objc func zoomOutPDF(_ sender: Any?) { preview.pdfView.zoomOut(sender) }
    @objc func fitPDF(_ sender: Any?) { preview.pdfView.autoScales = true }

    // MARK: Menus

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(saveDocument(_:)), #selector(newFile(_:)), #selector(toggleTerminal(_:)), #selector(splitTerminal(_:)): return folder != nil
        case #selector(nextTerminal(_:)): return terminal.hasSeveral && !middleSplit.splitViewItems[1].isCollapsed
        case #selector(compile(_:)): return !mainFiles.isEmpty
        case #selector(exportPDF(_:)), #selector(zoomInPDF(_:)), #selector(zoomOutPDF(_:)), #selector(fitPDF(_:)): return preview.pdfView.document != nil
        case #selector(toggleAuto(_:)): item.state = autoCompile ? .on : .off
        case #selector(toggleLog(_:)): item.title = preview.isLogVisible ? "Hide Compile Messages" : "Show Compile Messages"
        default: break
        }
        return true
    }

    private func buildMenus() {
        let bar = NSMenu()
        func menu(_ title: String, _ build: (NSMenu) -> Void) {
            let item = NSMenuItem(), menu = NSMenu(title: title)
            build(menu)
            item.submenu = menu
            bar.addItem(item)
        }
        func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command, tag: Int = 0, mine: Bool = false) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.tag = tag
            if mine { item.target = self }
        }
        menu("localTex") {
            add($0, "About localTex", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
            $0.addItem(.separator())
            add($0, "Hide localTex", #selector(NSApplication.hide(_:)), "h")
            add($0, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
            $0.addItem(.separator())
            add($0, "Quit localTex", #selector(NSApplication.terminate(_:)), "q")
        }
        menu("File") {
            add($0, "New File…", #selector(newFile(_:)), "n", mine: true)
            add($0, "Open…", #selector(openFolder(_:)), "o", mine: true)
            $0.addItem(.separator())
            add($0, "Save", #selector(saveDocument(_:)), "s", mine: true)
            add($0, "Export PDF…", #selector(exportPDF(_:)), "e", mine: true)
            $0.addItem(.separator())
            add($0, "Close", #selector(NSWindow.performClose(_:)), "w")
        }
        menu("Edit") {
            add($0, "Undo", Selector(("undo:")), "z")
            add($0, "Redo", Selector(("redo:")), "z", [.command, .shift])
            $0.addItem(.separator())
            add($0, "Cut", #selector(NSText.cut(_:)), "x")
            add($0, "Copy", #selector(NSText.copy(_:)), "c")
            add($0, "Paste", #selector(NSText.paste(_:)), "v")
            add($0, "Select All", #selector(NSText.selectAll(_:)), "a")
            $0.addItem(.separator())
            add($0, "Find…", #selector(NSTextView.performTextFinderAction(_:)), "f", tag: NSTextFinder.Action.showFindInterface.rawValue)
            add($0, "Find and Replace…", #selector(NSTextView.performTextFinderAction(_:)), "f", [.command, .option], tag: NSTextFinder.Action.showReplaceInterface.rawValue)
            add($0, "Find Next", #selector(NSTextView.performTextFinderAction(_:)), "g", tag: NSTextFinder.Action.nextMatch.rawValue)
            add($0, "Find Previous", #selector(NSTextView.performTextFinderAction(_:)), "g", [.command, .shift], tag: NSTextFinder.Action.previousMatch.rawValue)
            $0.addItem(.separator())
            add($0, "Comment or Uncomment", #selector(CodeView.toggleComment(_:)), "/")
            add($0, "Check Spelling While Typing", #selector(NSTextView.toggleContinuousSpellChecking(_:)))
        }
        menu("Compile") {
            add($0, "Compile", #selector(compile(_:)), "r", mine: true)
            add($0, "Compile Automatically", #selector(toggleAuto(_:)), mine: true)
            add($0, "Show Compile Messages", #selector(toggleLog(_:)), "l", mine: true)
        }
        menu("View") {
            add($0, "Zoom In PDF", #selector(zoomInPDF(_:)), "+", mine: true)
            add($0, "Zoom Out PDF", #selector(zoomOutPDF(_:)), "-", mine: true)
            add($0, "Fit PDF to Width", #selector(fitPDF(_:)), "0", mine: true)
            $0.addItem(.separator())
            add($0, "Show or Hide Terminal", #selector(toggleTerminal(_:)), "`", .control, mine: true)
            add($0, "Split Terminal", #selector(splitTerminal(_:)), "\\", mine: true)
            add($0, "Next Terminal", #selector(nextTerminal(_:)), "\u{F703}", [.command, .option], tag: 1, mine: true) // right arrow
            add($0, "Previous Terminal", #selector(nextTerminal(_:)), "\u{F702}", [.command, .option], tag: -1, mine: true) // left arrow
            $0.addItem(.separator())
            add($0, "Show or Hide Files", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control])
            add($0, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
        }
        NSApp.mainMenu = bar
    }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
