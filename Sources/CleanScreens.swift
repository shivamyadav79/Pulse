import AppKit

// MARK: - Developer junk & caches

final class JunkScreen: ListScreen {
    override var title: String { "Developer Junk & Caches" }
    override var symbol: String { "sparkles" }
    override var tint: NSColor { Palette.teal }
    override var searchPlaceholder: String { "Search caches…" }
    override var showsChecks: Bool { true }
    override var detailWidth: CGFloat { 350 }
    override var tabTitles: [String] { ["All", "Developer", "Old node_modules", "App caches", "System"] }

    private var junk: [JunkItem] = []
    private var measuring = false
    private var lastOutput: [String: String] = [:]
    private var observer: NSObjectProtocol?

    override func makeBody() -> NSView {
        let v = super.makeBody()
        observer = NotificationCenter.default.addObserver(forName: .pulseScan, object: nil, queue: .main) { [weak self] _ in
            guard let self, !AppState.shared.scanning else { return }
            self.mergeNodeModules()
        }
        build()
        return v
    }
    deinit { if let o = observer { NotificationCenter.default.removeObserver(o) } }

    override func didAppear() { AppState.shared.startScan() }
    override func refresh() { build() }

    private func build() {
        junk = Junk.candidates(nodeModules: AppState.shared.scan?.nodeModules ?? [])
        reloadRows()
        measure()
    }

    private func mergeNodeModules() {
        let fresh = Junk.candidates(nodeModules: AppState.shared.scan?.nodeModules ?? []).filter { $0.group == "Old node_modules" }
        junk.removeAll { $0.group == "Old node_modules" }
        junk += fresh
        reloadRows()
    }

    /// Measures every location in the background, biggest first as they finish.
    private func measure() {
        guard !measuring else { return }
        measuring = true
        let todo = junk.filter { $0.size < 0 }.compactMap(\.url)
        let lock = NSLock()
        var results: [URL: Int64] = [:]
        var lastPush = Date.distantPast
        DispatchQueue.global(qos: .utility).async {
            // 6 at a time: one per physical core; the SSD handles parallel metadata reads well.
            let q = OperationQueue(); q.maxConcurrentOperationCount = Machine.physicalCores; q.qualityOfService = .utility
            for url in todo {
                q.addOperation {
                    let s = Scanner.dirSize(url)
                    lock.lock(); results[url] = s
                    let push = Date().timeIntervalSince(lastPush) > 0.4
                    if push { lastPush = Date() }
                    let snapshot = results
                    lock.unlock()
                    if push { DispatchQueue.main.async { self.apply(snapshot) } }
                }
            }
            q.waitUntilAllOperationsAreFinished()
            lock.lock(); let final = results; lock.unlock()
            DispatchQueue.main.async { self.apply(final); self.measuring = false; self.reloadRows() }
        }
    }

    private func apply(_ sizes: [URL: Int64]) {
        for i in junk.indices { if let u = junk[i].url, let s = sizes[u] { junk[i].size = s } }
        reloadRows()
    }

    private static let groupOrder = ["Developer": 0, "Old node_modules": 1, "App caches": 2, "System": 3]

    private func reloadRows() {
        let shown = junk.filter { $0.size < 0 || $0.size >= 1 << 20 }   // hide anything under 1 MB once measured
            .sorted { (Self.groupOrder[$0.group] ?? 9, -$0.size) < (Self.groupOrder[$1.group] ?? 9, -$1.size) }
        setRows(shown.map { j in
            Row(id: j.url?.path ?? j.title, section: j.group, icon: Icon.tile(j.symbol, color(j.group)), title: j.title,
                subtitle: j.group == "App caches" ? "" : j.detail,
                accessory: j.size < 0 ? "measuring…" : (j.upTo ? "up to " : "") + Fmt.bytes(j.size),
                accessoryColor: j.size >= 1 << 30 ? Palette.orange : .secondaryLabelColor,
                tag: { if case .command = j.kind { return ("command", Palette.blue) } else { return nil } }(),
                checkable: true, keywords: j.detail)
        })
    }

    private func color(_ group: String) -> NSColor {
        switch group {
        case "Developer": return Palette.teal
        case "App caches": return Palette.blue
        case "Old node_modules": return Palette.green
        default: return Palette.gray
        }
    }

    override func rowVisible(_ r: Row) -> Bool {
        selectedTab == 0 || r.section == tabTitles[selectedTab]
    }

    private func item(_ r: Row) -> JunkItem? { junk.first { ($0.url?.path ?? $0.title) == r.id } }

    override func sectionSummary(_ section: String, rows: [Row]) -> String {
        Fmt.bytes(rows.compactMap { item($0) }.filter { $0.size > 0 }.reduce(0) { $0 + $1.size })
    }

    override func footerStatus() -> String? {
        let sel = rows.filter { checked.contains($0.id) }.compactMap { item($0) }
        if !sel.isEmpty { return "\(sel.count) selected · \(Fmt.bytes(sel.filter { $0.size > 0 }.reduce(0) { $0 + $1.size }))" }
        let total = visibleRows.compactMap { item($0) }.filter { $0.size > 0 }.reduce(0) { $0 + $1.size }
        return (measuring ? "Measuring… " : "") + "up to \(Fmt.bytes(total)) can be cleaned"
    }

    override func emptyState() -> (symbol: String, title: String, subtitle: String, loading: Bool) {
        if selectedTab == 3 && AppState.shared.scanning { return ("", "Finding old node_modules…", "Scanning your projects.", true) }
        return ("sparkles", "Nothing to clean here", "", false)
    }

    override func detail(for r: Row) -> NSView? {
        guard let j = item(r) else { return nil }
        let d = DetailBuilder(width: detailWidth)
        d.header(Icon.tile(j.symbol, color(j.group), size: 32), j.title, j.group)
        d.text(j.detail, size: 12.5, color: .secondaryLabelColor)
        d.heading("Information").kv(j.upTo ? "Size (Pulse frees part of it)" : "Size", j.size < 0 ? "measuring…" : Fmt.bytes(j.size), color: j.size >= 1 << 30 ? Palette.orange : .labelColor)
        if let u = j.url { d.kv("Location", u.path.replacingOccurrences(of: Scanner.home.path, with: "~")) }
        d.heading("Is it safe?").text(j.safety, size: 12)
        switch j.kind {
        case .command(let c): d.heading("Pulse runs").code(c)
        case .trashPath: d.heading("Pulse does").text("Moves this folder to the Trash (you can undo with ⌘Z). Empty the Trash to get the space back.", size: 12, color: .secondaryLabelColor)
        }
        if let out = lastOutput[r.id], !out.isEmpty { d.heading("Last output").code(String(out.suffix(600))) }
        return d.view
    }

    override func actions() -> [Action] {
        let targets = targetRows.compactMap { item($0) }
        guard !targets.isEmpty else { return [] }
        let bytes = targets.filter { $0.size > 0 }.reduce(0) { $0 + $1.size }
        // Primary action: ↵, and ⌘⌫ like the other cleanup views.
        var acts = [Action(title: targets.count > 1 ? "Clean \(targets.count) Items" : "Clean", symbol: "sparkles", shortcut: "↵  ⌘⌫",
                           keyCode: 51, modifiers: [.command], destructive: true) { [weak self] in
            self?.clean(targets, bytes: bytes)
        }]
        if let u = targets.first?.url {
            acts.append(Action(title: "Show in Finder", symbol: "folder", shortcut: "⌘O", key: "o", modifiers: [.command], section: 1) { Files.reveal([u]) })
        }
        acts.append(Action(title: "Select All in Tab", symbol: "checkmark.circle", shortcut: "⌘A", section: 1) { [weak self] in self?.selectAll() })
        acts.append(Action(title: "Measure Again", symbol: "arrow.clockwise", shortcut: "⌘R", section: 1) { [weak self] in self?.build() })
        if !AppState.shared.lastTrashed.isEmpty {
            acts.append(Action(title: "Undo Move to Trash", symbol: "arrow.uturn.backward", shortcut: "⌘Z", key: "z", modifiers: [.command], section: 1) { [weak self] in
                AppState.shared.undoLastTrash { n in self?.host?.toast("Put back \(n) item\(n == 1 ? "" : "s")"); self?.build() }
            })
        }
        return acts
    }

    private func clean(_ targets: [JunkItem], bytes: Int64) {
        let cmds = targets.filter { if case .command = $0.kind { return true }; return false }
        let paths = targets.filter { if case .trashPath = $0.kind { return true }; return false }
        var msg = "About \(Fmt.bytes(bytes)) from \(targets.count) location\(targets.count == 1 ? "" : "s")."
        if !paths.isEmpty { msg += " \(paths.count) folder\(paths.count == 1 ? "" : "s") go to the Trash." }
        if !cmds.isEmpty { msg += " Runs: " + cmds.compactMap { if case .command(let c) = $0.kind { return "`\(c.components(separatedBy: " && ").first!)`" }; return nil }.joined(separator: ", ") + "." }
        host?.confirm(title: "Clean \(targets.count == 1 ? targets[0].title : "\(targets.count) items")?", message: msg, confirmTitle: "Clean", symbol: "sparkles") { [weak self] in
            guard let self else { return }
            self.host?.pinned = true
            self.host?.toast("Cleaning…", style: Palette.blue, symbol: "hourglass")
            let group = DispatchGroup()
            var failures: [String] = []
            if !paths.isEmpty {
                group.enter()
                AppState.shared.moveToTrash(paths.compactMap(\.url)) { _, _, failed in failures += failed; group.leave() }
            }
            for c in cmds {
                guard case .command(let cmd) = c.kind else { continue }
                group.enter()
                Shell.run(cmd) { code, out in
                    let id = c.url?.path ?? c.title
                    self.lastOutput[id] = out
                    if code != 0 { failures.append(c.title) }
                    group.leave()
                }
            }
            group.notify(queue: .main) {
                self.host?.pinned = false
                self.checked.removeAll()
                if failures.isEmpty {
                    self.host?.toast("Cleaned about \(Fmt.bytes(bytes))" + (paths.isEmpty ? "" : " · empty the Trash to free it"))
                } else {
                    self.host?.toast("Couldn't clean: \(failures.prefix(2).joined(separator: ", ")) — see details", style: Palette.orange, symbol: "exclamationmark.triangle.fill")
                }
                for i in self.junk.indices where targets.contains(where: { $0.title == self.junk[i].title && $0.url == self.junk[i].url }) {
                    self.junk[i].size = -1
                }
                self.junk.removeAll { j in paths.contains { $0.url == j.url } && !failures.contains(j.title) }
                self.reloadRows()
                self.measure()
            }
        }
    }
}

// MARK: - Startup & background items

final class StartupScreen: ListScreen {
    override var title: String { "Startup & Background Items" }
    override var symbol: String { "power" }
    override var tint: NSColor { Palette.indigo }
    override var searchPlaceholder: String { "Search startup items…" }
    override var detailWidth: CGFloat { 360 }
    private var items: [StartupItem] = []

    override func didAppear() { load() }
    override func refresh() { load() }

    private func load() {
        DispatchQueue.global(qos: .userInitiated).async {
            let s = Startup.load()
            DispatchQueue.main.async {
                self.items = s
                self.setRows(s.map { i in
                    let tag: (String, NSColor)? = i.disabled ? ("Disabled", Palette.gray) : i.running ? ("Running", Palette.green) : (i.runAtLoad ? ("At login", Palette.blue) : nil)
                    return Row(id: i.url.path, section: i.brewService != nil ? "Homebrew services" : i.scope.rawValue + "s",
                               icon: Icon.tile(i.brewService != nil ? "mug.fill" : i.scope == .daemon ? "gearshape.2.fill" : "person.crop.circle.fill",
                                               i.brewService != nil ? Palette.orange : i.scope == .daemon ? Palette.gray : Palette.indigo),
                               title: i.brewService ?? i.label, subtitle: i.brewService != nil ? "" : i.vendor, tag: tag,
                               keywords: i.label + " " + i.program)
                })
            }
        }
    }

    private func item(_ r: Row) -> StartupItem? { items.first { $0.url.path == r.id } }

    override func sectionSummary(_ section: String, rows: [Row]) -> String {
        let running = rows.compactMap { item($0) }.filter(\.running).count
        return running > 0 ? "\(running) running" : "\(rows.count)"
    }

    override func emptyState() -> (symbol: String, title: String, subtitle: String, loading: Bool) {
        items.isEmpty ? ("power", "Loading…", "", true) : ("power", "No matches", "", false)
    }

    static func explain(_ i: StartupItem) -> String {
        let l = i.label.lowercased()
        if let b = i.brewService {
            let what = b.contains("mongo") ? "MongoDB database server" : b.contains("redis") ? "Redis server" : b.contains("postgres") ? "PostgreSQL database server" : b.contains("mysql") ? "MySQL server" : "\(b) service"
            return "\(what), started by Homebrew at every login and kept running all the time. It uses memory and some CPU even when you're not developing. Stop it here and start it only when a project needs it (or run it in Docker)."
        }
        if l.contains("keystone") || l.contains("googleupdater") { return "Google's updater for Chrome and other Google apps. It wakes up periodically to check for updates. Harmless and light; Chrome also updates itself when open." }
        if l.contains("microsoft.autoupdate") || l.contains("microsoft.update") { return "Microsoft AutoUpdate for Office and Teams. Checks for updates in the background." }
        if l.contains("docker") { return "Docker Desktop helpers (networking and the Docker socket). Needed for Docker; idle when Docker isn't running." }
        return "A background job registered with launchd. Running: \(i.running ? "yes" : "no"). Starts at login: \(i.runAtLoad ? "yes" : "no")."
    }

    override func detail(for r: Row) -> NSView? {
        guard let i = item(r) else { return nil }
        let d = DetailBuilder(width: detailWidth)
        d.header(r.icon, i.brewService ?? i.label, i.scope.rawValue)
        d.text(Self.explain(i), size: 12.5, color: .secondaryLabelColor)
        d.heading("Information")
            .kv("Status", i.disabled ? "Disabled" : i.running ? "Running" : "Not running", color: i.running ? Palette.green : .secondaryLabelColor)
            .kv("Starts at login", i.runAtLoad ? "Yes" : "No")
            .kv("Restarts if it stops", i.keepAlive ? "Yes" : "No")
            .kv("Label", i.label)
        if !i.program.isEmpty { d.heading("Program").code(i.program) }
        d.heading("File").code(i.url.path)
        return d.view
    }

    override func actions() -> [Action] {
        guard let r = selectedRow, let i = item(r) else { return [loginItemsAction(section: 0)] }
        var acts: [Action] = []
        let uid = getuid()
        if let b = i.brewService {
            if i.running {
                acts.append(Action(title: "Stop \(b)", symbol: "stop.circle", shortcut: "↵", destructive: true) { [weak self] in
                    self?.run("brew services stop \(b)", title: "Stop \(b)?", message: "Stops it now and stops it starting at login. Start it again any time from here or with `brew services start \(b)`.", confirm: "Stop")
                })
            } else {
                acts.append(Action(title: "Start \(b)", symbol: "play.circle", shortcut: "↵") { [weak self] in
                    self?.run("brew services start \(b)", title: "Start \(b)?", message: "Starts it now and at every login.", confirm: "Start", destructive: false)
                })
            }
        } else if i.scope == .daemon {
            let cmd = i.disabled ? "launchctl enable system/\(i.label); launchctl bootstrap system '\(i.url.path)'"
                                 : "launchctl bootout system/\(i.label); launchctl disable system/\(i.label)"
            acts.append(Action(title: i.disabled ? "Enable" : "Disable", symbol: i.disabled ? "play.circle" : "nosign", shortcut: "↵", destructive: !i.disabled) { [weak self] in
                self?.run(cmd, admin: true, title: "\(i.disabled ? "Enable" : "Disable") \(i.label)?",
                          message: "System daemons need your administrator password (macOS asks). \(i.disabled ? "" : "You can enable it again from here.")",
                          confirm: i.disabled ? "Enable" : "Disable", destructive: !i.disabled)
            })
        } else {
            let cmd = i.disabled ? "launchctl enable gui/\(uid)/\(i.label); launchctl bootstrap gui/\(uid) '\(i.url.path)'"
                                 : "launchctl bootout gui/\(uid) '\(i.url.path)'; launchctl disable gui/\(uid)/\(i.label)"
            acts.append(Action(title: i.disabled ? "Enable" : "Disable", symbol: i.disabled ? "play.circle" : "nosign", shortcut: "↵", destructive: !i.disabled) { [weak self] in
                self?.run(cmd, title: "\(i.disabled ? "Enable" : "Disable") \(i.label)?",
                          message: i.disabled ? "Lets it start again at login." : "Stops it now and keeps it from starting at login. You can enable it again from here.",
                          confirm: i.disabled ? "Enable" : "Disable", destructive: !i.disabled)
            })
        }
        acts.append(Action(title: "Show File in Finder", symbol: "folder", shortcut: "⌘O", key: "o", modifiers: [.command], section: 1) { Files.reveal([i.url]) })
        acts.append(loginItemsAction(section: 1))
        return acts
    }

    private func loginItemsAction(section: Int) -> Action {
        Action(title: "Open Login Items Settings", symbol: "gearshape", shortcut: "⌘L", key: "l", modifiers: [.command], section: section) {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
        }
    }

    private func run(_ cmd: String, admin: Bool = false, title: String, message: String, confirm: String, destructive: Bool = true) {
        host?.confirm(title: title, message: message, confirmTitle: confirm, destructive: destructive, symbol: "power") { [weak self] in
            self?.host?.pinned = admin
            Shell.run(cmd, admin: admin) { code, out in
                self?.host?.pinned = false
                self?.host?.toast(code == 0 ? "Done" : "Failed: \(out.prefix(90))", style: code == 0 ? Palette.green : Palette.orange,
                                  symbol: code == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self?.load() }
            }
        }
    }

    override func footerStatus() -> String? {
        let running = items.filter(\.running).count
        return "\(items.count) items · \(running) running · ⌘L for app login items"
    }
}
