import AppKit

// MARK: - Root (command list)

final class RootScreen: ListScreen {
    override var title: String { "Pulse" }
    override var symbol: String { "waveform.path.ecg" }
    override var tint: NSColor { Palette.red }
    override var searchPlaceholder: String { "Search Pulse commands…" }
    override var showsDetail: Bool { false }
    override var rowHeight: CGFloat { 42 }
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var tipCount: (critical: Int, total: Int)?

    private struct Command {
        let id, section, title, subtitle, symbol: String
        let color: NSColor
        let keywords: String
        let open: () -> Screen?
    }

    private lazy var commands: [Command] = [
        Command(id: "vitals", section: "Monitor", title: "System Vitals", subtitle: "CPU, temperatures, fans, memory, GPU, battery",
                symbol: "waveform.path.ecg", color: Palette.red, keywords: "cpu temp heat fan ram memory swap gpu battery disk network") { VitalsScreen() },
        Command(id: "procs", section: "Monitor", title: "Processes", subtitle: "What is using CPU and memory, grouped by app",
                symbol: "chart.bar.fill", color: Palette.blue, keywords: "apps quit kill memory hog activity") { ProcessesScreen() },
        Command(id: "unused", section: "Clean Up", title: "Unused Files & Folders", subtitle: "Things you haven't opened in months, by type",
                symbol: "clock.arrow.circlepath", color: Palette.orange, keywords: "old stale delete cleanup downloads") { FilesScreen(mode: .unused) },
        Command(id: "large", section: "Clean Up", title: "Large Files", subtitle: "The biggest files, projects and apps in your home folder",
                symbol: "externaldrive.fill", color: Palette.purple, keywords: "big space size disk") { FilesScreen(mode: .large) },
        Command(id: "junk", section: "Clean Up", title: "Developer Junk & Caches", subtitle: "Docker, npm, pip, Xcode, Homebrew, app caches, old node_modules",
                symbol: "sparkles", color: Palette.teal, keywords: "cache docker npm node_modules xcode brew pip clean") { JunkScreen() },
        Command(id: "trash", section: "Clean Up", title: "Trash", subtitle: "See what's in the Trash and empty it",
                symbol: "trash.fill", color: Palette.gray, keywords: "bin empty delete") { TrashScreen() },
        Command(id: "startup", section: "Speed Up", title: "Startup & Background Items", subtitle: "Services that start with your Mac",
                symbol: "power", color: Palette.indigo, keywords: "login items launch agents daemons brew services mongodb redis postgres") { StartupScreen() },
        Command(id: "tips", section: "Speed Up", title: "Speed Tips for This Mac", subtitle: "Personal advice from live readings of this MacBook Pro",
                symbol: "bolt.fill", color: Palette.yellow, keywords: "faster slow advice optimize tune") { TipsScreen() },
        Command(id: "purge", section: "Quick Actions", title: "Free Up Inactive Memory", subtitle: "Runs `purge` (macOS asks for your password)",
                symbol: "memorychip", color: Palette.pink, keywords: "purge ram memory swap") { [weak self] in self?.runPurge(); return nil },
        Command(id: "emptytrash", section: "Quick Actions", title: "Empty Trash", subtitle: "Permanently delete everything in the Trash",
                symbol: "trash.slash.fill", color: Palette.red, keywords: "bin") { [weak self] in self?.emptyTrash(); return nil },
        Command(id: "restart", section: "Quick Actions", title: "Restart Mac…", subtitle: "Clears swap and memory leaks — macOS asks before restarting",
                symbol: "arrow.clockwise.circle.fill", color: Palette.green, keywords: "reboot swap") {
                    Shell.run("osascript -e 'tell application \"loginwindow\" to «event aevtrrst»'") { _, _ in }; return nil
                },
    ]

    override func makeBody() -> NSView {
        let v = super.makeBody()
        reloadRows()
        return v
    }

    override func didAppear() {
        timer?.invalidate()
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in Sampler.shared.sample(full: false); self?.reloadRows() }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        timer = t
        observers = [NotificationCenter.default.addObserver(forName: .pulseScan, object: nil, queue: .main) { [weak self] _ in self?.reloadRows() },
                     NotificationCenter.default.addObserver(forName: .pulseTrash, object: nil, queue: .main) { [weak self] _ in self?.reloadRows() }]
        AppState.shared.loadTrash()
        Tips.gather { [weak self] tips in
            self?.tipCount = (tips.filter { $0.severity == .critical }.count, tips.filter { $0.severity != .good }.count)
            self?.reloadRows()
        }
        Sampler.shared.sample(full: true)
        reloadRows()
    }

    override func willDisappear() {
        timer?.invalidate(); timer = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }; observers = []
    }

    private func accessory(_ id: String) -> (String, NSColor, (String, NSColor)?) {
        let s = Sampler.shared.last
        let st = AppState.shared
        switch id {
        case "vitals":
            let hot = (s.cpuTemp ?? 0) >= 90
            return ("\(Fmt.pct(s.cpuTotal)) · \(Fmt.temp(s.cpuTemp))", hot ? Palette.red : .secondaryLabelColor, nil)
        case "procs":
            return ("swap \(Fmt.bytes(s.mem.swapUsed))", s.mem.swapUsed > 4 * 1073741824 ? Palette.red : .secondaryLabelColor, nil)
        case "unused", "large":
            if st.scanning { return ("scanning…", .tertiaryLabelColor, nil) }
            guard let r = st.scan else { return ("", .secondaryLabelColor, nil) }
            if id == "large" {
                let big = r.items.filter { $0.size >= 100 * 1048576 }
                return ("\(big.count) items · \(Fmt.bytes(big.reduce(0) { $0 + $1.size }))", .secondaryLabelColor, nil)
            }
            let cut = Date().addingTimeInterval(-90 * 86400)
            let old = r.items.filter { $0.lastUsed < cut }
            return ("\(old.count) unused · \(Fmt.bytes(old.reduce(0) { $0 + $1.size }))", .secondaryLabelColor, nil)
        case "trash":
            guard let t = st.trash else { return ("", .secondaryLabelColor, nil) }
            if t.needsFullDiskAccess { return ("", .secondaryLabelColor, ("Needs access", Palette.orange)) }
            return (t.items.isEmpty ? "empty" : "\(t.items.count) items · \(Fmt.bytes(t.total))", .secondaryLabelColor, nil)
        case "tips":
            guard let c = tipCount else { return ("", .secondaryLabelColor, nil) }
            if c.critical > 0 { return ("\(c.total) tips", .secondaryLabelColor, ("\(c.critical) urgent", Palette.red)) }
            return ("\(c.total) tips", .secondaryLabelColor, nil)
        default: return ("", .secondaryLabelColor, nil)
        }
    }

    private func reloadRows() {
        setRows(commands.map { c in
            let a = accessory(c.id)
            return Row(id: c.id, section: c.section, icon: Icon.tile(c.symbol, c.color), title: c.title, subtitle: c.subtitle,
                       accessory: a.0, accessoryColor: a.1, tag: a.2, keywords: c.keywords)
        })
    }

    override func sectionSummary(_ section: String, rows: [Row]) -> String { "" }

    override func footerStatus() -> String? {
        let s = Sampler.shared.last
        return "\(Machine.cpuName) · \(Fmt.temp(s.cpuTemp)) · \(Fmt.pct(s.cpuTotal)) CPU"
    }

    private func open(_ id: String) {
        guard let c = commands.first(where: { $0.id == id }), let s = c.open() else { return }
        host?.push(s)
    }

    override func actions() -> [Action] {
        guard let r = selectedRow else { return [] }
        return [
            Action(title: "Open Command", symbol: "arrow.right.circle", shortcut: "↵") { [weak self] in self?.open(r.id) },
            Action(title: "Rescan Home Folder", symbol: "arrow.clockwise", shortcut: "⇧⌘R", key: "r", modifiers: [.command, .shift], section: 1) { [weak self] in
                AppState.shared.startScan(force: true); self?.host?.toast("Scanning your home folder…", style: Palette.blue, symbol: "magnifyingglass")
            },
            Action(title: "Keep Window Open", symbol: "pin", shortcut: "⇧⌘P", section: 1) { [weak self] in
                self?.host?.pinned.toggle()
                self?.host?.toast(self?.host?.pinned == true ? "Window stays open" : "Window closes when you click away", style: Palette.blue, symbol: "pin.fill")
            },
            Action(title: "Quit Pulse", symbol: "power", shortcut: "⌘Q", key: "q", modifiers: [.command], section: 2) { NSApp.terminate(nil) },
        ]
    }

    // Quick actions

    private func runPurge() {
        host?.confirm(title: "Free up inactive memory?", message: "Runs macOS's `purge` command, which drops file caches so apps can use that RAM. It helps for a while; closing big apps or restarting helps more. macOS will ask for your password.",
                      confirmTitle: "Run purge", destructive: false, symbol: "memorychip") { [weak self] in
            let before = Sampler.memory()
            self?.host?.pinned = true
            self?.host?.toast("Running purge…", style: Palette.blue, symbol: "hourglass")
            Shell.run("/usr/sbin/purge", admin: true) { code, out in
                self?.host?.pinned = false
                let after = Sampler.memory()
                if code == 0 {
                    self?.host?.toast("Freed \(Fmt.bytes(max(0, after.free - before.free))) of memory")
                } else {
                    self?.host?.toast(out.contains("canceled") ? "Cancelled" : "purge failed", style: Palette.orange, symbol: "exclamationmark.triangle.fill")
                }
            }
        }
    }

    private func emptyTrash() {
        let t = AppState.shared.trash
        let what = t.map { $0.needsFullDiskAccess ? "everything in the Trash" : "\($0.items.count) items (\(Fmt.bytes($0.total)))" } ?? "everything in the Trash"
        host?.confirm(title: "Empty the Trash?", message: "This permanently deletes \(what). You can't undo this.", confirmTitle: "Empty Trash") { [weak self] in
            self?.host?.toast("Emptying Trash…", style: Palette.blue, symbol: "hourglass")
            Trash.emptyViaFinder { ok, out in
                AppState.shared.loadTrash()
                self?.host?.toast(ok ? "Trash emptied" : "Couldn't empty the Trash: \(out.prefix(80))", style: ok ? Palette.green : Palette.orange,
                                  symbol: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            }
        }
    }
}

// MARK: - Processes

final class ProcessesScreen: ListScreen {
    override var title: String { "Processes" }
    override var symbol: String { "chart.bar.fill" }
    override var tint: NSColor { Palette.blue }
    override var searchPlaceholder: String { "Search apps and processes…" }
    override var tabTitles: [String] { ["By Memory", "By CPU"] }
    private var apps: [AppUsage] = []
    private var timer: Timer?

    override func didAppear() {
        timer?.invalidate()
        let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in self?.load() }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        timer = t
        load()
    }
    override func willDisappear() { timer?.invalidate(); timer = nil }

    private func load() {
        DispatchQueue.global(qos: .userInitiated).async {
            let a = Processes.snapshot()
            DispatchQueue.main.async { self.apps = a; self.reloadRows() }
        }
    }

    override func tabChanged() { reloadRows() }

    private func reloadRows() {
        let byCPU = selectedTab == 1
        let sorted = apps.sorted { byCPU ? $0.cpu > $1.cpu : $0.rss > $1.rss }
        setRows(sorted.prefix(150).map { a in
            let icon: NSImage = a.bundlePath.map { NSWorkspace.shared.icon(forFile: $0) } ?? Icon.tile("terminal.fill", Palette.gray)
            icon.size = NSSize(width: 20, height: 20)
            let heavy = a.rss > 1.5 * 1073741824 || a.cpu > 80
            return Row(id: a.name, section: a.isSystem ? "System & Background" : "Your Apps", icon: icon, title: a.name,
                       subtitle: a.procs.count > 1 ? "\(a.procs.count) processes" : "",
                       accessory: byCPU ? "\(String(format: "%.0f", a.cpu))% · \(Fmt.bytes(a.rss))" : "\(Fmt.bytes(a.rss)) · \(String(format: "%.0f", a.cpu))%",
                       accessoryColor: heavy ? Palette.orange : .secondaryLabelColor)
        })
    }

    override func sectionSummary(_ section: String, rows: [Row]) -> String {
        let names = Set(rows.map(\.id))
        let total = apps.filter { names.contains($0.name) }.reduce(0.0) { $0 + $1.rss }
        return Fmt.bytes(total)
    }

    private var selectedApp: AppUsage? { selectedRow.flatMap { r in apps.first { $0.name == r.id } } }

    override func detail(for r: Row) -> NSView? {
        guard let a = apps.first(where: { $0.name == r.id }) else { return nil }
        let d = DetailBuilder(width: detailWidth)
        d.header(r.icon, a.name, a.bundlePath.map { Files.shortPath(URL(fileURLWithPath: $0)) + "/" } ?? "")
        let memShare = a.rss / Double(Machine.memBytes)
        d.heading("Usage")
            .kv("Memory", "\(Fmt.bytes(a.rss)) (\(Fmt.pct(memShare)) of RAM)", color: memShare > 0.1 ? Palette.orange : .labelColor)
            .kv("CPU", String(format: "%.1f%%", a.cpu) + "  (100% = one thread of 12)", color: a.cpu > 80 ? Palette.orange : .labelColor)
            .kv("Processes", "\(a.procs.count)")
        let note = Self.note(for: a)
        if !note.isEmpty { d.heading("About").text(note, size: 12, color: .secondaryLabelColor) }
        d.heading("Biggest processes")
        for p in a.procs.sorted(by: { $0.rss > $1.rss }).prefix(8) {
            let n = (p.path as NSString).lastPathComponent
            d.kv(n.count > 34 ? String(n.prefix(33)) + "…" : n, "\(Fmt.bytes(p.rss)) · \(String(format: "%.0f", p.cpu))%")
        }
        return d.view
    }

    static func note(for a: AppUsage) -> String {
        let n = a.name.lowercased()
        if n.contains("docker") { return "Docker Desktop runs a Linux virtual machine that reserves memory even when no containers are busy. Quit Docker when you're not using it, or lower its memory limit in Docker → Settings → Resources." }
        if n.contains("chrome") { return "Each tab and extension is a separate process. Turn on Memory Saver (chrome://settings/performance) and close tabs you don't need." }
        if ["cursor", "antigravity", "antigravity ide", "visual studio code", "code", "windsurf", "zed"].contains(n) {
            return "Code editors built on Electron run a renderer, GPU process, extension host and language servers each. Running several at once multiplies this — keep one open."
        }
        if n.contains("teams") { return "Microsoft Teams keeps a WebView running in the background. Quit it when you're not in meetings." }
        if n == "node" { return "Node.js processes: dev servers, language servers or build watchers. Stop the ones you're not using." }
        if n == "kernel_task" { return "kernel_task rising usually means macOS is holding the CPU back to cool it down. Cooling the Mac lowers it." }
        if n == "windowserver" { return "Draws everything on screen. Fewer windows, a Default display resolution and Reduce Transparency lower its work." }
        if n.hasPrefix("mds") || n.contains("mdworker") { return "Spotlight indexing. It is heavy after big file changes (like npm install). Exclude developer folders in System Settings → Spotlight." }
        return ""
    }

    override func actions() -> [Action] {
        guard let a = selectedApp else { return [] }
        let running = a.bundlePath.flatMap { p in NSWorkspace.shared.runningApplications.first { $0.bundleURL?.path == p } }
        var acts: [Action] = []
        let canQuit = running != nil || a.procs.contains { $0.user == NSUserName() }
        if canQuit && !a.isSystem {
            acts.append(Action(title: "Quit \(a.name)", symbol: "xmark.circle", shortcut: "↵") { [weak self] in
                self?.host?.confirm(title: "Quit \(a.name)?", message: "Frees about \(Fmt.bytes(a.rss)). Unsaved work may ask to be saved first.",
                                    confirmTitle: "Quit", destructive: false, symbol: "xmark.circle.fill") {
                    if let running { running.terminate() } else { a.procs.filter { $0.user == NSUserName() }.forEach { kill($0.pid, SIGTERM) } }
                    self?.host?.toast("Asked \(a.name) to quit")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self?.load() }
                }
            })
            acts.append(Action(title: "Force Quit \(a.name)", symbol: "bolt.slash.fill", shortcut: "⌥⌘⌫", keyCode: 51, modifiers: [.command, .option], destructive: true) { [weak self] in
                self?.host?.confirm(title: "Force quit \(a.name)?", message: "Unsaved work in \(a.name) will be lost.", confirmTitle: "Force Quit", symbol: "bolt.slash.fill") {
                    if let running { running.forceTerminate() } else { a.procs.filter { $0.user == NSUserName() }.forEach { kill($0.pid, SIGKILL) } }
                    self?.host?.toast("Force quit \(a.name)")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.load() }
                }
            })
        }
        if let p = a.bundlePath {
            acts.append(Action(title: "Show in Finder", symbol: "folder", shortcut: "⌘O", key: "o", modifiers: [.command], section: 1) { Files.reveal([URL(fileURLWithPath: p)]) })
        }
        acts.append(Action(title: "Open Activity Monitor", symbol: "gauge.with.dots.needle.67percent", shortcut: "⇧⌘A", key: "a", modifiers: [.command, .shift], section: 1) {
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"), configuration: .init())
        })
        return acts
    }

    override func footerStatus() -> String? {
        let m = Sampler.memory()
        return "\(Fmt.bytes(m.used)) used · swap \(Fmt.bytes(m.swapUsed))"
    }
}
