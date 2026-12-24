import AppKit
import Carbon.HIToolbox
import ServiceManagement

/// ⌃⌥P opens Pulse from anywhere (Carbon hotkey — needs no permissions).
final class HotKey {
    private var ref: EventHotKeyRef?
    private let handler: () -> Void
    init(handler: @escaping () -> Void) { self.handler = handler }
    func register() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, ctx in
            guard let ctx else { return noErr }
            Unmanaged<HotKey>.fromOpaque(ctx).takeUnretainedValue().handler()
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        let id = EventHotKeyID(signature: OSType(0x5055_4C53), id: 1) // 'PULS'
        RegisterEventHotKey(UInt32(kVK_ANSI_P), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &ref)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var window: PulseWindow!
    private var hotKey: HotKey!
    private var statusItem: NSStatusItem!
    private var statusTimer: Timer?
    private var infoItems: [NSMenuItem] = []
    private var loginItem: NSMenuItem!

    func applicationDidFinishLaunching(_ note: Notification) {
        window = PulseWindow()
        window.setRoot(RootScreen())
        hotKey = HotKey { [weak self] in self?.window.toggle() }
        hotKey.register()
        setupStatusItem()
        Sampler.shared.sample(full: true)
        // Warm the home-folder scan in the background a little after launch, at low priority.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { AppState.shared.startScan() }
        // Testing aids: PULSE_SCREEN=<id> opens a screen at launch; PULSE_DUMP=1 prints the view tree.
        let env = ProcessInfo.processInfo.environment
        if let id = env["PULSE_SCREEN"] {
            let s: Screen? = ["vitals": VitalsScreen(), "procs": ProcessesScreen(), "unused": FilesScreen(mode: .unused),
                              "large": FilesScreen(mode: .large), "junk": JunkScreen(), "trash": TrashScreen(),
                              "startup": StartupScreen(), "tips": TipsScreen()][id]
            if let s { window.push(s) }
            if env["PULSE_SCAN_NOW"] != nil { AppState.shared.startScan() }
            window.pinned = true
        }
        if !CommandLine.arguments.contains("--background") { window.show() }
        if env["PULSE_DUMP"] != nil { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.window.dumpViews(); exit(0) } }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window.show(); return false
    }

    // MARK: Menu bar: live CPU temperature and load

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageLeading
        statusItem.button?.image = Icon.symbol("waveform.path.ecg", .labelColor, size: 12, weight: .semibold)
        statusItem.button?.image?.isTemplate = true
        statusItem.button?.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)

        let menu = NSMenu()
        menu.delegate = self
        let open = NSMenuItem(title: "Open Pulse", action: #selector(openPulse), keyEquivalent: "p")
        open.keyEquivalentModifierMask = [.control, .option]
        open.target = self
        menu.addItem(open)
        menu.addItem(.separator())
        for _ in 0..<5 {
            let i = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            i.isEnabled = false
            infoItems.append(i); menu.addItem(i)
        }
        menu.addItem(.separator())
        for (title, screen) in [("System Vitals", "vitals"), ("Processes", "procs"), ("Developer Junk & Caches", "junk"), ("Speed Tips", "tips")] {
            let i = NSMenuItem(title: title, action: #selector(openScreen(_:)), keyEquivalent: "")
            i.representedObject = screen; i.target = self
            menu.addItem(i)
        }
        menu.addItem(.separator())
        loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
        loginItem.target = self
        menu.addItem(loginItem)
        menu.addItem(NSMenuItem(title: "Quit Pulse", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu

        let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in self?.updateStatus() }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        statusTimer = t
        updateStatus()
    }

    private func updateStatus() {
        // When the panel is open, the visible screen already samples; reuse its reading.
        let s = window.isVisible ? Sampler.shared.last : Sampler.shared.sample(full: false)
        let temp = s.cpuTemp.map { "\(Int($0.rounded()))°" } ?? ""
        let title = " \(temp) \(Int((s.cpuTotal * 100).rounded()))%"
        let hot = (s.cpuTemp ?? 0) >= 90 || s.mem.pressure >= 4
        statusItem.button?.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: hot ? Palette.red : NSColor.labelColor,
        ])
    }

    func menuWillOpen(_ menu: NSMenu) {
        let s = Sampler.shared.sample(full: true)
        let lines = [
            "CPU  \(Fmt.pct(s.cpuTotal)) · load \(String(format: "%.1f", s.load.0)) · \(Fmt.temp(s.cpuTemp))",
            "Fans  " + s.fans.map { "\(Int($0.rpm)) rpm" }.joined(separator: " · ") + (s.systemWatts.map { String(format: " · %.0f W", $0) } ?? ""),
            "Memory  \(Fmt.bytes(s.mem.used)) of 16 GB · swap \(Fmt.bytes(s.mem.swapUsed))",
            s.battery.map { "Battery  \(Fmt.pct($0.percent)) · health \(Fmt.pct($0.health)) · \($0.cycles) cycles" } ?? "Battery  –",
            "Disk  \(Fmt.bytes(s.diskFree)) free · up \(Fmt.duration(s.uptime))",
        ]
        for (i, l) in lines.enumerated() {
            infoItems[i].attributedTitle = NSAttributedString(string: l, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular),
                                                                                      .foregroundColor: NSColor.secondaryLabelColor])
        }
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func openPulse() { DispatchQueue.main.async { self.window.show() } }

    @objc private func openScreen(_ sender: NSMenuItem) {
        DispatchQueue.main.async {
            self.window.setRoot(RootScreen())
            let s: Screen
            switch sender.representedObject as? String {
            case "procs": s = ProcessesScreen()
            case "junk": s = JunkScreen()
            case "tips": s = TipsScreen()
            default: s = VitalsScreen()
            }
            self.window.push(s)
            self.window.show()
        }
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch { NSLog("Pulse login item: \(error)") }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
