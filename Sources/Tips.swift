import AppKit

struct Tip {
    enum Severity: Int { case critical = 0, warning, info, good }
    enum Fix {
        case command(String, admin: Bool, confirm: String)
        case url(String)
        case screen(() -> Screen)
        case restart
    }
    var id: String
    var severity: Severity
    var symbol: String
    var title: String
    var summary: String
    var body: [String]                 // paragraphs
    var steps: [String] = []
    var fix: Fix? = nil
    var fixTitle: String = ""
    var impact: String = ""            // e.g. "Frees ~3 GB RAM"
}

/// Reads everything the tips need, then writes advice specific to this MacBook Pro 15" 2018.
enum Tips {
    struct Context {
        var s: Snapshot
        var apps: [AppUsage]
        var startup: [StartupItem]
        var pmsetBattery: [String: String]
        var pmsetAC: [String: String]
        var localSnapshots: Int
        var builtInScale: (points: CGFloat, isDefault: Bool)?
        var externalDisplays: Int
        var reduceTransparency: Bool
        var spotlightBusy: Double
    }

    static func gather(_ completion: @escaping ([Tip]) -> Void) {
        let s = Sampler.shared.sample(full: true)
        var scale: (CGFloat, Bool)?
        var external = 0
        for sc in NSScreen.screens {
            let id = sc.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
            if CGDisplayIsBuiltin(id) != 0 { scale = (sc.frame.width, sc.frame.width == 1440) } else { external += 1 }
        }
        let rt = UserDefaults(suiteName: "com.apple.universalaccess")?.bool(forKey: "reduceTransparency") ?? false
        DispatchQueue.global(qos: .utility).async {
            let apps = Processes.snapshot()
            let startup = Startup.load()
            let custom = Shell.runSync("/usr/bin/pmset -g custom")
            var bat: [String: String] = [:], ac: [String: String] = [:]
            var cur = 0
            for line in custom.split(separator: "\n") {
                if line.hasPrefix("Battery") { cur = 1; continue }
                if line.hasPrefix("AC") { cur = 2; continue }
                let f = line.split(separator: " ", omittingEmptySubsequences: true)
                if f.count >= 2 { if cur == 1 { bat[String(f[0])] = String(f[1]) } else if cur == 2 { ac[String(f[0])] = String(f[1]) } }
            }
            let snaps = Shell.runSync("/usr/bin/tmutil listlocalsnapshots /").split(separator: "\n").filter { $0.contains("com.apple") }.count
            let mds = apps.filter { $0.name.hasPrefix("mds") || $0.name.hasPrefix("mdworker") }.reduce(0) { $0 + $1.cpu }
            let ctx = Context(s: s, apps: apps, startup: startup, pmsetBattery: bat, pmsetAC: ac, localSnapshots: snaps,
                              builtInScale: scale.map { (points: $0.0, isDefault: $0.1) }, externalDisplays: external, reduceTransparency: rt, spotlightBusy: mds)
            let tips = build(ctx)
            DispatchQueue.main.async { completion(tips) }
        }
    }

    static func build(_ c: Context) -> [Tip] {
        var t: [Tip] = []
        let s = c.s, m = s.mem
        let GB = 1073741824.0
        let userApps = c.apps.filter { !$0.isSystem }.sorted { $0.rss > $1.rss }

        // 1. Memory & swap — the biggest slowdown on a 16 GB machine.
        if m.swapUsed > 2 * GB || m.pressure >= 2 {
            let top = userApps.prefix(5).map { "\($0.name) — \(Fmt.bytes($0.rss))" }
            t.append(Tip(id: "swap", severity: m.swapUsed > 6 * GB ? .critical : .warning, symbol: "memorychip.fill",
                         title: "Your Mac is out of memory and using \(Fmt.bytes(m.swapUsed)) of swap",
                         summary: "This is the main reason it feels slow.",
                         body: ["This MacBook Pro has 16 GB of RAM, soldered to the board, so it can't be upgraded. When apps need more than that, macOS compresses memory and then moves it to the SSD (swap). The SSD is much slower than RAM, so switching apps, typing in editors and loading tabs all lag. Heavy swapping also wears the SSD, which is soldered too.",
                                "Right now apps are using \(Fmt.bytes(m.app)), \(Fmt.bytes(m.compressed)) is compressed and \(Fmt.bytes(m.swapUsed)) is on the SSD."],
                         steps: ["Close what you aren't using — biggest right now:"] + top + ["Restart after closing them; swap is only fully cleared by a restart."],
                         fix: .screen { ProcessesScreen() }, fixTitle: "Show Processes", impact: "Biggest speed-up"))
        }

        // 2. Several code editors at once.
        let editorNames = ["Cursor", "Antigravity", "Antigravity IDE", "Visual Studio Code", "Code", "Windsurf", "Zed", "WebStorm", "IntelliJ IDEA", "PyCharm", "Android Studio", "Xcode"]
        let editors = c.apps.filter { editorNames.contains($0.name) && $0.rss > 150 * 1048576 }
        if editors.count >= 2 {
            let total = editors.reduce(0) { $0 + $1.rss }
            t.append(Tip(id: "editors", severity: .warning, symbol: "chevron.left.forwardslash.chevron.right",
                         title: "\(editors.count) code editors are open, using \(Fmt.bytes(total))",
                         summary: editors.map(\.name).joined(separator: ", "),
                         body: ["Each Electron-based editor runs its own renderer, GPU process, extension host, language servers and AI agents. Running \(editors.count) of them at once costs \(Fmt.bytes(total)) of your 16 GB and keeps the CPU busy indexing the same projects.",
                                "Pick one editor per session and quit the others. Open several projects as windows in the same editor instead."],
                         fix: .screen { ProcessesScreen() }, fixTitle: "Show Processes", impact: "Frees ~\(Fmt.bytes(total - (editors.map(\.rss).max() ?? 0)))"))
        }

        // 3. Fans at full speed while the CPU is idle → SMC reset / dust (T2 Mac procedure).
        let fanMax = s.fans.map(\.percent).max() ?? 0
        if fanMax > 0.8 && s.cpuTotal < 0.4 && (s.cpuTemp ?? 0) < 85 {
            t.append(Tip(id: "fans", severity: .critical, symbol: "fan.fill",
                         title: "Fans are at full speed (\(s.fans.map { "\(Int($0.rpm))" }.joined(separator: " / ")) rpm) while the CPU is only \(Fmt.pct(s.cpuTotal)) busy",
                         summary: "Usually blocked vents or a confused SMC on this model.",
                         body: ["On the 2018 15\" MacBook Pro, the fans should idle near 2,000 rpm and only ramp up past ~70–75°C. Maxed-out fans at low load point to dust in the fans and heat sinks (common after a few years), a hot surface underneath, or the SMC (the chip that runs the fans) needing a reset.",
                                "This Mac has a T2 chip, so the SMC reset is different from older Macs."],
                         steps: ["Use it on a hard, flat surface (not a bed or lap); raising the back edge on a stand drops temperatures 5–10°C.",
                                 "Reset the SMC: shut down. Press and hold right Shift + left Option + left Control for 7 seconds, then keep holding them and also press and hold the power button for another 7 seconds. Release all keys, wait a few seconds, then turn it on.",
                                 "If the fans stay loud, have the fans and heat sinks cleaned (an Apple or authorised service provider can do this). After 5+ years, dust is the usual cause."],
                         fix: .command("osascript -e 'tell application \"loginwindow\" to «event aevtrsdn»'", admin: false,
                                       confirm: "macOS shows its shut-down dialog. After it turns off, do the key combination in step 2."),
                         fixTitle: "Shut Down to Reset the SMC", impact: "Quieter, cooler, less throttling"))
        }

        // 4. Hot CPU / throttling.
        if let l = s.speedLimit, l < 100 {
            t.append(Tip(id: "throttle", severity: .critical, symbol: "thermometer.high",
                         title: "macOS is limiting the CPU to \(l)% of its speed",
                         summary: "Too hot or not enough power.",
                         body: ["The i7-8850H runs at 2.6 GHz base and up to 4.3 GHz on Turbo, but only when it stays below ~100°C and gets enough power. macOS has capped it at \(l)%, so everything runs slower until it cools down."],
                         steps: ["Close CPU-heavy apps (see Processes).", "Improve airflow: hard surface, stand, clean vents.", "Use the 87 W Apple charger (smaller chargers can't power full speed)."]))
        } else if let ct = s.cpuTemp, ct >= 90 {
            t.append(Tip(id: "hot", severity: .warning, symbol: "thermometer.high", title: "The CPU is very hot (\(Fmt.temp(ct)))",
                         summary: "It will slow itself down at ~100°C.",
                         body: ["Sustained 90°C+ on this chip means it is close to throttling. Close heavy apps and improve airflow."]))
        }

        // 5. Charge from the right-hand ports (known MacBookPro15,1 behaviour).
        if Machine.isThisLaptop {
            t.append(Tip(id: "chargeport", severity: (s.cpuTemp ?? 0) > 80 && (s.battery?.onAC ?? false) ? .warning : .info, symbol: "powerplug.fill",
                         title: "Plug the charger into the right-hand ports",
                         summary: "On this model, charging from the left side makes it run hotter.",
                         body: ["On 15\" MacBook Pros from 2018–2019, charging through the left-side Thunderbolt ports heats the left side of the board, near the CPU. That makes the fans spin up and, under load, raises kernel_task (macOS holding the CPU back). Charging from either right-side port avoids this.",
                                "Use the 87 W USB-C charger that came with it. Lower-wattage chargers can't keep up when the CPU and Radeon are both working."]))
        }

        // 6. Battery.
        if let b = s.battery, b.health < 0.8 || b.condition != "Normal" {
            t.append(Tip(id: "battery", severity: .warning, symbol: "battery.25percent",
                         title: "Battery is worn: \(Fmt.pct(b.health)) capacity after \(b.cycles) cycles (\(b.condition))",
                         summary: "A worn battery can slow the CPU when you're not plugged in.",
                         body: ["Apple rates this battery for \(Machine.ratedCycles) cycles. Yours holds \(Int(b.maxMAh)) of its original \(Int(b.designMAh)) mAh. When a worn battery can't supply peak power, macOS caps CPU speed on battery to keep it from shutting down, so the Mac can feel slower unplugged.",
                                "A battery replacement (Apple or an authorised service provider) restores full speed on battery and full battery life."],
                         steps: ["Keep it plugged in for heavy work like builds, Docker and video calls.",
                                 "Keep Optimised Battery Charging on (System Settings → Battery)."],
                         fix: .url("x-apple.systempreferences:com.apple.Battery-Settings.extension"), fixTitle: "Open Battery Settings"))
        }

        // 7. Uptime.
        if s.uptime > 3 * 86400 {
            t.append(Tip(id: "uptime", severity: s.uptime > 7 * 86400 || m.swapUsed > 4 * GB ? .warning : .info, symbol: "arrow.clockwise.circle.fill",
                         title: "Restart: your Mac has been on for \(Fmt.duration(s.uptime))",
                         summary: "Clears swap, memory leaks and stuck background work.",
                         body: ["Long uptimes build up swap files, leaked memory in long-running apps and stale caches. On a 16 GB Mac that swaps heavily, a restart is the quickest way to get back to full speed. Restarting once every few days is a good habit."],
                         fix: .restart, fixTitle: "Restart…", impact: "Clears \(Fmt.bytes(m.swapUsed)) of swap"))
        }

        // 8. Homebrew services always on.
        let brew = c.startup.filter { $0.brewService != nil && $0.running }
        if !brew.isEmpty {
            let names = brew.compactMap(\.brewService)
            let mem = c.apps.filter { ["mongod", "redis-server", "postgres", "mysqld"].contains($0.name) }.reduce(0) { $0 + $1.rss }
            t.append(Tip(id: "brew", severity: .warning, symbol: "mug.fill",
                         title: "\(names.count) database server\(names.count == 1 ? " runs" : "s run") all the time: \(names.joined(separator: ", "))",
                         summary: mem > 0 ? "Using \(Fmt.bytes(mem)) of memory right now." : "Started by Homebrew at every login.",
                         body: ["Homebrew starts these at every login and keeps them running, even on days you don't work on the projects that need them. Stop them and start one only when you need it with `brew services start <name>`, or run them in Docker with your project's compose file."],
                         fix: .command("brew services stop " + names.joined(separator: " && brew services stop "), admin: false,
                                       confirm: "Stops \(names.joined(separator: ", ")) now and at login. Start them again any time with `brew services start <name>`."),
                         fixTitle: "Stop All \(names.count)", impact: mem > 0 ? "Frees \(Fmt.bytes(mem))" : ""))
        }

        // 9. Docker.
        if let d = c.apps.first(where: { $0.name.hasPrefix("Docker") }), d.rss > 200 * 1048576 {
            t.append(Tip(id: "docker", severity: .info, symbol: "shippingbox.fill", title: "Docker Desktop is running (\(Fmt.bytes(d.rss)) visible to macOS)",
                         summary: "Its Linux VM reserves memory and keeps the fans busier.",
                         body: ["Docker Desktop runs a Linux virtual machine. Even idle, it keeps memory reserved and wakes the CPU. On a 16 GB Mac, set a memory limit of 4–6 GB in Docker → Settings → Resources, turn on Resource Saver, and quit Docker when you're not using containers.",
                                "Docker's disk image grows over time. Clean unused images in Developer Junk & Caches."],
                         fix: .command("osascript -e 'quit app \"Docker\"' || osascript -e 'quit app \"Docker Desktop\"'", admin: false, confirm: "Quits Docker Desktop. Running containers stop."),
                         fixTitle: "Quit Docker Desktop"))
        }

        // 10. Chrome memory saver.
        if let ch = c.apps.first(where: { $0.name == "Google Chrome" }), ch.rss > 1.5 * GB {
            t.append(Tip(id: "chrome", severity: .info, symbol: "globe", title: "Chrome is using \(Fmt.bytes(ch.rss)) across \(ch.procs.count) processes",
                         summary: "Turn on Memory Saver and Energy Saver.",
                         body: ["Memory Saver frees tabs you haven't looked at for a while and reloads them when you return. Also remove extensions you don't use; each one is its own process."],
                         fix: .command("open -a 'Google Chrome' 'chrome://settings/performance'", admin: false, confirm: "Opens Chrome's Performance settings."),
                         fixTitle: "Open Chrome Performance Settings"))
        }

        // 11. Display scaling.
        if let sc = c.builtInScale, !sc.isDefault, sc.points > 1440 {
            t.append(Tip(id: "scaling", severity: .info, symbol: "display",
                         title: "The built-in display is scaled to \(Int(sc.points)) × \(Int(sc.points * 0.625)) (\"More Space\")",
                         summary: "That makes the graphics chip draw 3.3× more pixels than the panel shows.",
                         body: ["The 2880 × 1800 panel shows \"Default\" (1440 × 900) at exactly 2×. Other sizes are drawn at a larger resolution (\(Int(sc.points * 2)) × \(Int(sc.points * 1.25))) and then scaled down. That's extra work for the Intel UHD 630 on every frame, and it can wake the Radeon. Default looks sharpest and is the most efficient."],
                         fix: .url("x-apple.systempreferences:com.apple.Displays-Settings.extension"), fixTitle: "Open Display Settings"))
        }

        // 12. External displays force the Radeon.
        if c.externalDisplays > 0 {
            t.append(Tip(id: "extdisplay", severity: .info, symbol: "display.2", title: "External display connected: the Radeon Pro 560X is always on",
                         summary: "That adds roughly 10–20 W of heat.",
                         body: ["On this MacBook Pro, any external display routes through the AMD GPU, so automatic graphics switching can't fall back to Intel. Expect warmer temperatures and louder fans. Charge from the right-hand side and keep the vents clear."]))
        }

        // 13. GPU switching setting.
        if let g = c.pmsetAC["gpuswitch"] ?? c.pmsetBattery["gpuswitch"], g == "1" {
            t.append(Tip(id: "gpuswitch", severity: .warning, symbol: "cpu", title: "The Radeon GPU is forced on",
                         summary: "Turn automatic graphics switching back on.",
                         body: ["pmset gpuswitch is 1 (always use the discrete GPU). Automatic switching (2) uses the Intel GPU when possible, which is cooler and quieter."],
                         fix: .command("pmset -a gpuswitch 2", admin: true, confirm: "Turns automatic graphics switching back on. macOS asks for your password."), fixTitle: "Turn On Automatic Switching"))
        }

        // 14. Low Power Mode on battery.
        if c.pmsetBattery["lowpowermode"] == "0" {
            t.append(Tip(id: "lowpower", severity: .info, symbol: "leaf.fill", title: "Turn on Low Power Mode when on battery",
                         summary: "Cooler, quieter and longer battery life when unplugged.",
                         body: ["On this Intel MacBook Pro, Low Power Mode lowers the CPU's clock speed and brightness. Turning it on only for battery keeps full speed when plugged in, and helps the worn battery cope."],
                         fix: .command("pmset -b lowpowermode 1", admin: true, confirm: "Turns on Low Power Mode on battery power only. macOS asks for your password."),
                         fixTitle: "Turn On for Battery"))
        }

        // 15. Reduce transparency.
        if !c.reduceTransparency {
            t.append(Tip(id: "transparency", severity: .info, symbol: "square.on.square.dashed", title: "Turn on Reduce Transparency",
                         summary: "Less work for WindowServer and the GPU.",
                         body: ["Translucent menus, the Dock and sidebars blur what's behind them on every frame. On an Intel GPU driving a Retina display, turning this off makes animations smoother and lowers WindowServer's CPU use."],
                         steps: ["System Settings → Accessibility → Display → Reduce transparency."],
                         fix: .url("x-apple.systempreferences:com.apple.Accessibility-Settings.extension?Display"), fixTitle: "Open Display Accessibility"))
        }

        // 16. Spotlight indexing developer folders.
        if let scan = AppState.shared.scan, scan.nodeModules.count > 0 || c.spotlightBusy > 20 {
            t.append(Tip(id: "spotlight", severity: c.spotlightBusy > 40 ? .warning : .info, symbol: "magnifyingglass",
                         title: "Stop Spotlight from indexing your code projects",
                         summary: "\(scan.nodeModules.count) node_modules folders get re-indexed after every install.",
                         body: ["Spotlight indexes every file in your projects, including hundreds of thousands in node_modules. Each `npm install` or build makes mds and mdworker re-index them, which keeps the CPU and SSD busy. Add your projects folder (for example ~/Desktop) to Spotlight's privacy list; your editor's own search keeps working."],
                         steps: ["System Settings → Spotlight → Search Privacy… → add the folders that hold your projects."],
                         fix: .url("x-apple.systempreferences:com.apple.Spotlight-Settings.extension"), fixTitle: "Open Spotlight Settings"))
        }

        // 17. Local Time Machine snapshots.
        if c.localSnapshots > 0 {
            t.append(Tip(id: "snapshots", severity: .info, symbol: "clock.badge.checkmark", title: "\(c.localSnapshots) local Time Machine snapshot\(c.localSnapshots == 1 ? "" : "s") on the SSD",
                         summary: "They hold on to space from deleted files.",
                         body: ["macOS removes these automatically when space runs low, but until then, space from deleted files isn't actually free. Thinning them makes cleanups show up straight away."],
                         fix: .command("tmutil thinlocalsnapshots / 999999999999 4", admin: true, confirm: "Removes local snapshots (your Time Machine backup drive isn't touched). macOS asks for your password."),
                         fixTitle: "Thin Local Snapshots"))
        }

        // 18. Disk.
        let freeShare = s.diskFree / max(s.diskTotal, 1)
        if freeShare < 0.15 {
            t.append(Tip(id: "disk", severity: .critical, symbol: "internaldrive.fill", title: "Only \(Fmt.bytes(s.diskFree)) free on the SSD",
                         summary: "macOS needs room for swap and updates.",
                         body: ["With heavy swap, macOS needs tens of GB free. Clean developer caches and old files."],
                         fix: .screen { JunkScreen() }, fixTitle: "Clean Developer Junk"))
        } else {
            t.append(Tip(id: "diskok", severity: .good, symbol: "internaldrive.fill", title: "Storage is fine: \(Fmt.bytes(s.diskFree)) free (\(Fmt.pct(freeShare)))",
                         summary: "Cleaning caches frees space but won't make the Mac faster by itself.",
                         body: ["Free space only affects speed when it drops below about 15%. Your slowdowns come from memory and heat, not storage. Still, Developer Junk & Caches can recover tens of GB (Docker, npm, simulators)."],
                         fix: .screen { JunkScreen() }, fixTitle: "Clean Developer Junk"))
        }

        // 19. Login items (apps).
        t.append(Tip(id: "loginitems", severity: .info, symbol: "power", title: "Review apps that open at login",
                     summary: "Teams, Google Drive, Docker and updaters all start with your Mac.",
                     body: ["Each app that starts at login uses memory from the moment you sign in. Keep only what you use every day; open the rest when needed."],
                     fix: .url("x-apple.systempreferences:com.apple.LoginItems-Settings.extension"), fixTitle: "Open Login Items"))

        // 20. Last macOS for this Mac.
        if Machine.isThisLaptop {
            t.append(Tip(id: "macos", severity: .good, symbol: "apple.logo", title: "macOS Sequoia is the last version for this MacBook Pro",
                         summary: "Keep installing 15.x security updates.",
                         body: ["The 2018 15\" MacBook Pro isn't supported by macOS 26. Stay on Sequoia and keep installing its updates; they still bring security and stability fixes."],
                         fix: .url("x-apple.systempreferences:com.apple.Software-Update-Settings.extension"), fixTitle: "Check for Updates"))
        }

        return t.sorted { $0.severity.rawValue < $1.severity.rawValue }
    }
}

// MARK: - Tips screen

final class TipsScreen: ListScreen {
    override var title: String { "Speed Tips for This Mac" }
    override var symbol: String { "bolt.fill" }
    override var tint: NSColor { Palette.yellow }
    override var searchPlaceholder: String { "Search tips…" }
    override var detailWidth: CGFloat { 430 }
    override var rowHeight: CGFloat { 44 }
    private var tips: [Tip] = []
    private var loading = true

    override func didAppear() { load() }
    override func refresh() { load() }

    private func load() {
        loading = true
        Tips.gather { [weak self] tips in
            guard let self else { return }
            self.loading = false
            self.tips = tips
            self.setRows(tips.map { tip in
                let (sec, color): (String, NSColor) = {
                    switch tip.severity {
                    case .critical: return ("Fix now", Palette.red)
                    case .warning: return ("Recommended", Palette.orange)
                    case .info: return ("Worth doing", Palette.blue)
                    case .good: return ("Looks good", Palette.green)
                    }
                }()
                return Row(id: tip.id, section: sec, icon: Icon.tile(tip.symbol, color), title: tip.title, subtitle: "",
                           tag: tip.impact.isEmpty ? nil : (tip.impact, color), keywords: tip.summary + " " + tip.body.joined(separator: " "))
            })
        }
    }

    override func emptyState() -> (symbol: String, title: String, subtitle: String, loading: Bool) {
        loading ? ("bolt", "Checking this Mac…", "Reading sensors, processes, power settings and startup items.", true) : ("checkmark.seal", "No tips match", "", false)
    }

    override func sectionSummary(_ section: String, rows: [Row]) -> String { "\(rows.count)" }

    private func tip(_ r: Row) -> Tip? { tips.first { $0.id == r.id } }

    override func detail(for r: Row) -> NSView? {
        guard let tip = tip(r) else { return nil }
        let d = DetailBuilder(width: detailWidth)
        d.header(r.icon, tip.summary)
        d.text(tip.title, size: 14, color: .labelColor)
        for p in tip.body { d.text(p, size: 12.5, color: .secondaryLabelColor) }
        if !tip.steps.isEmpty { d.heading("What to do").bullets(tip.steps) }
        if case .command(let c, let admin, _) = tip.fix {
            d.heading(admin ? "Pulse runs (asks for your password)" : "Pulse runs").code(c)
        }
        if !tip.fixTitle.isEmpty { d.heading("Press ↵").text(tip.fixTitle, size: 12.5, color: Palette.blue) }
        return d.view
    }

    override func actions() -> [Action] {
        guard let r = selectedRow, let tip = tip(r) else { return [] }
        var acts: [Action] = []
        if let fix = tip.fix {
            acts.append(Action(title: tip.fixTitle.isEmpty ? "Fix" : tip.fixTitle, symbol: "wand.and.stars", shortcut: "↵") { [weak self] in self?.apply(fix, tip) })
        }
        acts.append(Action(title: "Copy Tip", symbol: "doc.on.doc", shortcut: "⇧⌘C", key: "c", modifiers: [.command, .shift], section: 1) { [weak self] in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(([tip.title] + tip.body + tip.steps.map { "• " + $0 }).joined(separator: "\n\n"), forType: .string)
            self?.host?.toast("Copied")
        })
        acts.append(Action(title: "Check Again", symbol: "arrow.clockwise", shortcut: "⌘R", section: 1) { [weak self] in self?.load() })
        return acts
    }

    private func apply(_ fix: Tip.Fix, _ tip: Tip) {
        switch fix {
        case .screen(let make): host?.push(make())
        case .url(let u): if let url = URL(string: u) { NSWorkspace.shared.open(url) }
        case .restart:
            host?.confirm(title: "Restart this Mac?", message: "macOS shows its own restart dialog next. Save your work first.", confirmTitle: "Continue",
                          destructive: false, symbol: "arrow.clockwise") {
                Shell.run("osascript -e 'tell application \"loginwindow\" to «event aevtrrst»'") { _, _ in }
            }
        case .command(let cmd, let admin, let confirm):
            host?.confirm(title: tip.fixTitle + "?", message: confirm, confirmTitle: tip.fixTitle, destructive: false, symbol: tip.symbol) { [weak self] in
                self?.host?.pinned = admin
                self?.host?.toast("Working…", style: Palette.blue, symbol: "hourglass")
                Shell.run(cmd, admin: admin) { code, out in
                    self?.host?.pinned = false
                    self?.host?.toast(code == 0 ? "Done" : (out.contains("canceled") ? "Cancelled" : "Failed: \(out.prefix(90))"),
                                      style: code == 0 ? Palette.green : Palette.orange, symbol: code == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.load() }
                }
            }
        }
    }
}
