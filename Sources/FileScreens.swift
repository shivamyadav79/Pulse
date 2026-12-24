import AppKit

// MARK: - Unused / Large files

final class FilesScreen: ListScreen {
    enum Mode { case unused, large }
    let mode: Mode
    init(mode: Mode) { self.mode = mode }

    private static let ages: [(String, Double)] = [("7 days", 7), ("30 days", 30), ("3 months", 90), ("6 months", 180), ("1 year", 365)]
    private static let sizes: [(String, Int64)] = [("50 MB", 50 << 20), ("100 MB", 100 << 20), ("500 MB", 500 << 20), ("1 GB", 1 << 30)]
    private var ageIndex = 2      // 3 months
    private var sizeIndex = 1     // 100 MB
    private var tabs: [FileCategory?] = [nil]
    private var items: [String: FileItem] = [:]
    private var observer: NSObjectProtocol?
    private let picker = NSPopUpButton(frame: .zero, pullsDown: false)

    override var title: String { mode == .unused ? "Unused Files & Folders" : "Large Files" }
    override var symbol: String { mode == .unused ? "clock.arrow.circlepath" : "externaldrive.fill" }
    override var tint: NSColor { mode == .unused ? Palette.orange : Palette.purple }
    override var searchPlaceholder: String { "Filter by name or folder…" }
    override var showsChecks: Bool { true }
    override var detailWidth: CGFloat { 340 }

    override var tabTitles: [String] {
        guard let r = AppState.shared.scan else { return [] }
        let pool = pool(r)
        return tabs.map { c in
            let n = c == nil ? pool.filter { $0.category != .folders }.count : pool.filter { $0.category == c }.count
            return "\(c?.rawValue ?? "All") \(n)"
        }
    }

    override func makeBody() -> NSView {
        picker.removeAllItems()
        if mode == .unused {
            picker.addItems(withTitles: Self.ages.map { "Not used in \($0.0)" })
            picker.selectItem(at: ageIndex)
        } else {
            picker.addItems(withTitles: Self.sizes.map { "Larger than \($0.0)" })
            picker.selectItem(at: sizeIndex)
        }
        picker.target = self; picker.action = #selector(pickerChanged)
        picker.controlSize = .small
        picker.font = .systemFont(ofSize: 12)
        picker.refusesFirstResponder = true
        let v = super.makeBody()
        observer = NotificationCenter.default.addObserver(forName: .pulseScan, object: nil, queue: .main) { [weak self] _ in self?.reload() }
        reload()
        return v
    }

    deinit { if let o = observer { NotificationCenter.default.removeObserver(o) } }

    override func didAppear() {
        host?.setHeaderAccessory([picker])
        AppState.shared.startScan()
        reload()
    }

    override func willDisappear() { host?.setHeaderAccessory([]) }

    @objc private func pickerChanged() {
        if mode == .unused { ageIndex = picker.indexOfSelectedItem } else { sizeIndex = picker.indexOfSelectedItem }
        checked.removeAll()
        reload()
    }

    private func pool(_ r: ScanResult) -> [FileItem] {
        switch mode {
        case .unused:
            let cut = Date().addingTimeInterval(-Self.ages[ageIndex].1 * 86400)
            return (r.items + r.folders).filter { $0.lastUsed < cut && $0.size > 0 }
        case .large:
            let min = Self.sizes[sizeIndex].1
            return (r.items + r.folders.filter { $0.size >= min }).filter { $0.size >= min }
        }
    }

    private func reload() {
        guard let r = AppState.shared.scan else { setRows([]); host?.rebuildTabs(); return }
        let p = pool(r)
        let present = Set(p.map(\.category))
        let oldTab = selectedTab < tabs.count ? tabs[selectedTab] : nil
        tabs = [nil] + FileCategory.allCases.filter { present.contains($0) }
        selectedTab = tabs.firstIndex(where: { $0 == oldTab }) ?? 0
        items = Dictionary(p.map { ($0.url.path, $0) }, uniquingKeysWith: { a, _ in a })
        let sorted = p.sorted { $0.size > $1.size }
        setRows(sorted.map { i in
            Row(id: i.url.path, icon: Files.icon(for: i), title: i.name, subtitle: Files.shortPath(i.url),
                accessory: mode == .unused ? "\(Fmt.bytes(i.size)) · \(Fmt.ago(i.lastUsed))" : "\(Fmt.bytes(i.size))",
                accessoryColor: i.size >= 1 << 30 ? Palette.orange : .secondaryLabelColor,
                tag: i.category == .projects ? ("Project", Palette.purple) : (i.category == .folders ? ("Folder", Palette.gray) : nil),
                checkable: true, keywords: i.category.rawValue)
        })
        host?.rebuildTabs()
    }

    override func rowVisible(_ r: Row) -> Bool {
        guard let i = items[r.id] else { return false }
        let tab = selectedTab < tabs.count ? tabs[selectedTab] : nil
        if let tab { return i.category == tab }
        return i.category != .folders   // "All" excludes folder aggregates so nothing is counted twice
    }

    override func emptyState() -> (symbol: String, title: String, subtitle: String, loading: Bool) {
        let st = AppState.shared
        if st.scan == nil || st.scanning && rows.isEmpty {
            let p = st.scanProgress
            return ("magnifyingglass", "Scanning your home folder…",
                    p.count > 0 ? "\(p.count.formatted()) files checked · \(p.folder)\nThe first scan measures every project and node_modules folder (about a minute)." : "Starting…", true)
        }
        return ("checkmark.seal", mode == .unused ? "Nothing unused here" : "No large files here",
                mode == .unused ? "Try a shorter period in the menu at the top right." : "Try a smaller size in the menu at the top right.", false)
    }

    override func footerStatus() -> String? {
        if AppState.shared.scanning { return "Scanning… \(AppState.shared.scanProgress.count.formatted()) files" }
        let sel = rows.filter { checked.contains($0.id) }.compactMap { items[$0.id] }
        if !sel.isEmpty { return "\(sel.count) selected · \(Fmt.bytes(sel.reduce(0) { $0 + $1.size }))" }
        let vis = visibleRows.compactMap { items[$0.id] }
        return "\(vis.count) items · \(Fmt.bytes(vis.reduce(0) { $0 + $1.size }))  ·  Space to select"
    }

    override func detail(for r: Row) -> NSView? {
        guard let i = items[r.id] else { return nil }
        let d = DetailBuilder(width: detailWidth)
        d.header(Files.icon(for: i, size: 32), i.name, Files.shortPath(i.url))
        if !i.isDirectory || i.category == .apps {
            let iv = NSImageView()
            d.preview(iv, height: 140)
            loadThumbnail(for: i.url, into: iv)
        }
        let df = DateFormatter(); df.dateStyle = .medium; df.timeStyle = .short
        d.heading("Information")
            .kv("Kind", i.category == .folders ? "Folder" : i.category.rawValue)
            .kv("Size", Fmt.bytes(i.size), color: i.size >= 1 << 30 ? Palette.orange : .labelColor)
            .kv("Last used", Fmt.ago(i.lastUsed))
            .kv("Last opened", i.lastOpened.map { df.string(from: $0) } ?? "not recorded")
            .kv("Last modified", df.string(from: i.modified))
            .kv("Location", Files.shortPath(i.url))
        switch i.category {
        case .projects:
            d.heading("Before you delete").text("This is a code project. Moving it to the Trash removes its source code too. To free space but keep the code, remove only its node_modules in Developer Junk & Caches.", size: 12, color: Palette.orange)
        case .folders:
            d.heading("Note").text("Last used is the newest change or open of anything inside this folder.", size: 12, color: .secondaryLabelColor)
        case .installers:
            d.heading("Tip").text("Installers are safe to remove once the app is installed.", size: 12, color: .secondaryLabelColor)
        default: break
        }
        return d.view
    }

    override func actions() -> [Action] {
        let targets = targetRows.compactMap { items[$0.id] }
        guard !targets.isEmpty || AppState.shared.lastTrashed.count > 0 else { return [] }
        var acts: [Action] = []
        if let first = targets.first {
            acts.append(Action(title: "Show in Finder", symbol: "folder", shortcut: "↵") { Files.reveal(targets.map(\.url)) })
            let bytes = targets.reduce(0) { $0 + $1.size }
            acts.append(Action(title: targets.count > 1 ? "Move \(targets.count) Items to Trash" : "Move to Trash", symbol: "trash",
                               shortcut: "⌘⌫", keyCode: 51, modifiers: [.command], destructive: true) { [weak self] in
                self?.trash(targets, bytes: bytes)
            })
            acts.append(Action(title: "Open", symbol: "arrow.up.forward.app", shortcut: "⌘O", key: "o", modifiers: [.command], section: 1) {
                NSWorkspace.shared.open(first.url)
            })
            acts.append(Action(title: "Copy Path", symbol: "doc.on.clipboard", shortcut: "⇧⌘C", key: "c", modifiers: [.command, .shift], section: 1) { [weak self] in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(targets.map(\.url.path).joined(separator: "\n"), forType: .string)
                self?.host?.toast("Copied path")
            })
            acts.append(Action(title: "Select All in Tab", symbol: "checkmark.circle", shortcut: "⌘A", section: 1) { [weak self] in self?.selectAll() })
        }
        acts.append(Action(title: mode == .unused ? "Change Period" : "Change Size Limit", symbol: "slider.horizontal.3", shortcut: "⌘D", key: "d", modifiers: [.command], section: 2) { [weak self] in
            guard let self else { return }
            let n = self.mode == .unused ? Self.ages.count : Self.sizes.count
            self.picker.selectItem(at: (self.picker.indexOfSelectedItem + 1) % n)
            self.pickerChanged()
        })
        if !AppState.shared.lastTrashed.isEmpty {
            acts.append(Action(title: "Undo Move to Trash", symbol: "arrow.uturn.backward", shortcut: "⌘Z", key: "z", modifiers: [.command], section: 2) { [weak self] in
                AppState.shared.undoLastTrash { n in self?.host?.toast("Put back \(n) item\(n == 1 ? "" : "s")") }
            })
        }
        acts.append(Action(title: "Rescan", symbol: "arrow.clockwise", shortcut: "⌘R", section: 2) { AppState.shared.startScan(force: true) })
        return acts
    }

    override func refresh() { AppState.shared.startScan(force: true) }

    private func trash(_ targets: [FileItem], bytes: Int64) {
        let projects = targets.filter { $0.category == .projects }.count
        var msg = "\(targets.count == 1 ? targets[0].name : "\(targets.count) items") (\(Fmt.bytes(bytes))) will go to the Trash. You can undo with ⌘Z or Finder's Put Back."
        if projects > 0 { msg += "\n\n\(projects) of them \(projects == 1 ? "is a code project" : "are code projects") — their source code goes too." }
        host?.confirm(title: targets.count == 1 ? "Move to Trash?" : "Move \(targets.count) items to Trash?", message: msg, confirmTitle: "Move to Trash") { [weak self] in
            AppState.shared.moveToTrash(targets.map(\.url)) { moved, freed, failed in
                self?.checked.removeAll()
                if failed.isEmpty {
                    self?.host?.toast("Moved \(moved) item\(moved == 1 ? "" : "s") (\(Fmt.bytes(freed))) to Trash · ⌘Z to undo")
                } else {
                    self?.host?.toast("Moved \(moved); couldn't move \(failed.prefix(2).joined(separator: ", "))", style: Palette.orange, symbol: "exclamationmark.triangle.fill")
                }
            }
        }
    }
}

// MARK: - Trash

final class TrashScreen: ListScreen {
    override var title: String { "Trash" }
    override var symbol: String { "trash.fill" }
    override var tint: NSColor { Palette.gray }
    override var searchPlaceholder: String { "Search the Trash…" }
    override var showsChecks: Bool { true }
    override var detailWidth: CGFloat { 340 }
    private var items: [String: FileItem] = [:]
    private var observer: NSObjectProtocol?

    override func makeBody() -> NSView {
        let v = super.makeBody()
        observer = NotificationCenter.default.addObserver(forName: .pulseTrash, object: nil, queue: .main) { [weak self] _ in self?.reload() }
        return v
    }
    deinit { if let o = observer { NotificationCenter.default.removeObserver(o) } }

    override func didAppear() { AppState.shared.loadTrash(); reload() }
    override func refresh() { AppState.shared.loadTrash() }

    private var state: TrashState? { AppState.shared.trash }

    private func reload() {
        let list = state?.items ?? []
        items = Dictionary(list.map { ($0.url.path, $0) }, uniquingKeysWith: { a, _ in a })
        setRows(list.map { i in
            Row(id: i.url.path, icon: Files.icon(for: i), title: i.name, subtitle: i.category.rawValue,
                accessory: "\(Fmt.bytes(i.size)) · \(Fmt.ago(i.lastUsed))", checkable: true)
        })
    }

    override func emptyState() -> (symbol: String, title: String, subtitle: String, loading: Bool) {
        guard let s = state else { return ("trash", "Reading the Trash…", "", true) }
        if s.needsFullDiskAccess {
            return ("lock.fill", "Pulse needs Full Disk Access to list the Trash",
                    "macOS protects the Trash. Press ⌘L to open System Settings → Full Disk Access, turn on Pulse, then come back.\nYou can still empty the Trash now with ↵ — Finder does it for you.", false)
        }
        return ("trash", "The Trash is empty", "Things you move to the Trash from Pulse show up here.", false)
    }

    override func footerStatus() -> String? {
        guard let s = state, !s.needsFullDiskAccess else { return nil }
        let sel = rows.filter { checked.contains($0.id) }.compactMap { items[$0.id] }
        if !sel.isEmpty { return "\(sel.count) selected · \(Fmt.bytes(sel.reduce(0) { $0 + $1.size }))" }
        return "\(s.items.count) items · \(Fmt.bytes(s.total))"
    }

    override func detail(for r: Row) -> NSView? {
        guard let i = items[r.id] else { return nil }
        let d = DetailBuilder(width: detailWidth)
        d.header(Files.icon(for: i, size: 32), i.name, "In the Trash")
        if !i.isDirectory { let iv = NSImageView(); d.preview(iv, height: 140); loadThumbnail(for: i.url, into: iv) }
        d.heading("Information").kv("Kind", i.category.rawValue).kv("Size", Fmt.bytes(i.size)).kv("Moved to Trash", Fmt.ago(i.lastUsed))
        d.heading("Put back").text("To restore it, select it in the Trash in Finder (⌘O) and choose File → Put Back.", size: 12, color: .secondaryLabelColor)
        return d.view
    }

    override func actions() -> [Action] {
        var acts: [Action] = [
            Action(title: "Empty Trash", symbol: "trash.slash", shortcut: "↵", destructive: true) { [weak self] in self?.emptyAll() }
        ]
        let targets = targetRows.compactMap { items[$0.id] }
        if !targets.isEmpty {
            acts.append(Action(title: targets.count > 1 ? "Delete \(targets.count) Items Permanently" : "Delete Permanently", symbol: "xmark.bin",
                               shortcut: "⌘⌫", keyCode: 51, modifiers: [.command], destructive: true) { [weak self] in
                let bytes = targets.reduce(0) { $0 + $1.size }
                self?.host?.confirm(title: "Delete permanently?", message: "\(targets.count == 1 ? targets[0].name : "\(targets.count) items") (\(Fmt.bytes(bytes))) will be deleted. You can't undo this.",
                                    confirmTitle: "Delete") {
                    AppState.shared.deletePermanently(targets.map(\.url)) { n, failed in
                        self?.checked.removeAll()
                        AppState.shared.loadTrash()
                        self?.host?.toast(failed.isEmpty ? "Deleted \(n) item\(n == 1 ? "" : "s") · freed \(Fmt.bytes(bytes))" : "Deleted \(n); \(failed.count) couldn't be deleted",
                                          style: failed.isEmpty ? Palette.green : Palette.orange)
                    }
                }
            })
            acts.append(Action(title: "Show in Finder", symbol: "folder", shortcut: "⌘O", key: "o", modifiers: [.command], section: 1) { Files.reveal(targets.map(\.url)) })
        } else {
            acts.append(Action(title: "Open Trash in Finder", symbol: "folder", shortcut: "⌘O", key: "o", modifiers: [.command], section: 1) {
                NSWorkspace.shared.open(Trash.url)
            })
        }
        if state?.needsFullDiskAccess == true {
            acts.append(Action(title: "Open Full Disk Access Settings", symbol: "lock.open", shortcut: "⌘L", key: "l", modifiers: [.command], section: 1) {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
            })
        }
        return acts
    }

    private func emptyAll() {
        let s = state
        let what = s.map { $0.needsFullDiskAccess ? "everything in the Trash" : "\($0.items.count) items (\(Fmt.bytes($0.total)))" } ?? "everything in the Trash"
        host?.confirm(title: "Empty the Trash?", message: "This permanently deletes \(what). You can't undo this.", confirmTitle: "Empty Trash") { [weak self] in
            self?.host?.toast("Emptying Trash…", style: Palette.blue, symbol: "hourglass")
            Trash.emptyViaFinder { ok, out in
                AppState.shared.loadTrash()
                self?.host?.toast(ok ? "Trash emptied" + (s.map { $0.total > 0 ? " · freed \(Fmt.bytes($0.total))" : "" } ?? "") : "Couldn't empty: \(out.prefix(80))",
                                  style: ok ? Palette.green : Palette.orange, symbol: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            }
        }
    }
}
