import AppKit

/// Live dashboard: CPU, thermals, fans, memory, GPU, battery, storage, network and the hardware profile.
final class VitalsScreen: Screen {
    override var title: String { "System Vitals" }
    override var symbol: String { "waveform.path.ecg" }
    override var tint: NSColor { Palette.red }
    override var searchPlaceholder: String { "Live vitals — updated every second" }

    private var timer: Timer?
    private var tick = 0
    private var topApps: [AppUsage] = []

    // CPU
    private let cpuBig = label("–", size: 30, weight: .semibold, mono: true)
    private let cpuSub = label("", size: 12, color: .secondaryLabelColor, mono: true)
    private let cpuSpark = SparklineView()
    private let cpuBars = BarsView()
    private let loadRow = KVRow("Load (1 / 5 / 15 min)", "–")
    private let limitRow = KVRow("CPU speed limit", "–")
    // Thermals
    private let tempRing = RingView()
    private let coreBars = BarsView()
    private let gpuTempRow = KVRow("Radeon GPU die", "–")
    private let palmRow = KVRow("Palm rest", "–")
    private let ssdRow = KVRow("SSD", "–")
    private let stateRow = KVRow("macOS thermal state", "–")
    private let tempSpark = SparklineView()
    // Fans & power
    private var fanRows: [(KVRow, StackBar)] = []
    private let wattsRow = KVRow("Whole-system power", "–")
    private let adapterRow = KVRow("Power adapter", "–")
    private let fanNote = wrappingLabel("", size: 11, color: .tertiaryLabelColor)
    // Memory
    private let memBig = label("–", size: 22, weight: .semibold, mono: true)
    private let memPressure = TagView("Normal", color: Palette.green)
    private let memBar = StackBar()
    private let memLegend = NSStackView()
    private let swapRow = KVRow("Swap used", "–")
    private let swapBar = StackBar()
    private let memTop = wrappingLabel("", size: 11.5, color: .secondaryLabelColor)
    // GPU
    private var gpuRows: [String: (KVRow, StackBar)] = [:]
    private let gpuNote = wrappingLabel("", size: 11, color: .tertiaryLabelColor)
    // Battery
    private let battRing = RingView()
    private let healthRow = KVRow("Health", "–"), cyclesRow = KVRow("Cycles", "–"), condRow = KVRow("Condition", "–")
    private let battTempRow = KVRow("Temperature", "–"), sourceRow = KVRow("Power source", "–")
    // Storage & network
    private let diskBar = StackBar()
    private let diskRow = KVRow("Macintosh HD free", "–")
    private let ioRow = KVRow("Disk read / write", "–")
    private let netRow = KVRow("Network down / up", "–")
    private let uptimeRow = KVRow("Uptime", "–")

    private var cards: [CardView] = []
    private var cpuCard: CardView!, thermCard: CardView!, memCard: CardView!, fanCard: CardView!
    private var gpuCard: CardView!, battCard: CardView!, diskCard: CardView!, macCard: CardView!

    override func makeBody() -> NSView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let doc = FlippedDocView()
        scroll.documentView = doc

        cpuCard = CardView(title: "Processor", symbol: "cpu.fill", color: Palette.blue)
        thermCard = CardView(title: "Temperatures", symbol: "thermometer.medium", color: Palette.orange)
        memCard = CardView(title: "Memory", symbol: "memorychip.fill", color: Palette.purple)
        fanCard = CardView(title: "Fans & Power", symbol: "fan.fill", color: Palette.teal)
        gpuCard = CardView(title: "Graphics", symbol: "display", color: Palette.pink)
        battCard = CardView(title: "Battery", symbol: "battery.75percent", color: Palette.green)
        diskCard = CardView(title: "Storage & Network", symbol: "internaldrive.fill", color: Palette.indigo)
        macCard = CardView(title: "This Mac", symbol: "laptopcomputer", color: Palette.gray)
        cards = [cpuCard, thermCard, memCard, fanCard, gpuCard, battCard, diskCard, macCard]

        buildCPU(); buildThermals(); buildMemory(); buildFans(); buildGPU(); buildBattery(); buildDisk(); buildMac()

        // Grid: 3 columns, fixed frames inside a flipped document view.
        let pad: CGFloat = 14, gap: CGFloat = 12
        let colW = (PulseWindow.W - pad * 2 - gap * 2) / 3
        let layout: [(CardView, Int, Int, CGFloat)] = [   // card, column, span, height
            (cpuCard, 0, 2, 262), (thermCard, 2, 1, 262),
            (memCard, 0, 2, 214), (fanCard, 2, 1, 214),
            (gpuCard, 0, 1, 176), (battCard, 1, 1, 176), (diskCard, 2, 1, 176),
            (macCard, 0, 3, 128),
        ]
        var y = pad
        var rowH: CGFloat = 0
        var lastCol = -1
        for (card, col, span, h) in layout {
            if col <= lastCol { y += rowH + gap; rowH = 0 }
            card.frame = NSRect(x: pad + CGFloat(col) * (colW + gap), y: y, width: colW * CGFloat(span) + gap * CGFloat(span - 1), height: h)
            doc.addSubview(card)
            rowH = max(rowH, h)
            lastCol = col + span - 1
        }
        doc.frame = NSRect(x: 0, y: 0, width: PulseWindow.W, height: y + rowH + pad)
        update()
        return scroll
    }

    // MARK: Card builders

    private func place(_ views: [NSView], in card: CardView, spacing: CGFloat = 6, top: CGFloat = 10) -> NSStackView {
        let st = NSStackView(views: views)
        st.orientation = .vertical; st.alignment = .leading; st.spacing = spacing
        st.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(st)
        NSLayoutConstraint.activate([
            st.topAnchor.constraint(equalTo: card.contentTop, constant: top),
            st.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            st.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
        ])
        for v in views { v.widthAnchor.constraint(equalTo: st.widthAnchor).isActive = true }
        return st
    }

    private func fixedHeight(_ v: NSView, _ h: CGFloat) -> NSView {
        v.translatesAutoresizingMaskIntoConstraints = false
        v.heightAnchor.constraint(equalToConstant: h).isActive = true
        return v
    }

    private func buildCPU() {
        cpuSpark.color = Palette.blue
        cpuBars.labels = (1...Machine.logicalCores).map { "\($0)" }
        let head = NSStackView(views: [cpuBig, cpuSub]); head.alignment = .firstBaseline; head.spacing = 10
        let st = place([head, fixedHeight(cpuSpark, 62), fixedHeight(cpuBars, 46), loadRow, limitRow], in: cpuCard, spacing: 7, top: 4)
        st.setCustomSpacing(10, after: cpuBars)
        cpuCard.valueLabel.stringValue = "\(Machine.physicalCores) cores · \(Machine.logicalCores) threads"
    }

    private func buildThermals() {
        tempRing.caption = "CPU"
        coreBars.labels = (1...Machine.physicalCores).map { "C\($0)" }
        coreBars.colorFor = { Palette.temp($0 * 100) }
        tempSpark.color = Palette.orange; tempSpark.minValue = 30; tempSpark.maxValue = 100
        let ring = fixedHeight(tempRing, 74); ring.widthAnchor.constraint(equalToConstant: 74).isActive = true
        let bars = fixedHeight(coreBars, 74)
        let top = NSStackView(views: [ring, bars]); top.spacing = 12; top.alignment = .centerY
        _ = place([fixedHeight(top, 76), gpuTempRow, palmRow, ssdRow, stateRow], in: thermCard, spacing: 3, top: 8)
    }

    private func buildFans() {
        var views: [NSView] = []
        let names = ["Left fan", "Right fan"]
        for i in 0..<2 {
            let r = KVRow(names[i], "–"); let b = StackBar()
            fanRows.append((r, b))
            views.append(r); views.append(fixedHeight(b, 6))
        }
        views += [wattsRow, adapterRow, fanNote]
        let st = place(views, in: fanCard, spacing: 4, top: 8)
        st.setCustomSpacing(10, after: views[1]); st.setCustomSpacing(12, after: views[3])
    }

    private func buildMemory() {
        let head = NSStackView(views: [memBig, memPressure]); head.alignment = .centerY; head.spacing = 10
        memLegend.orientation = .horizontal; memLegend.spacing = 14
        let st = place([head, fixedHeight(memBar, 10), memLegend, swapRow, fixedHeight(swapBar, 6), memTop], in: memCard, spacing: 7, top: 6)
        st.setCustomSpacing(12, after: memLegend); st.setCustomSpacing(10, after: swapBar)
        memCard.valueLabel.stringValue = "16 GB DDR4 · 2400 MHz"
    }

    private func buildGPU() {
        var views: [NSView] = []
        for name in ["Radeon Pro 560X", "Intel UHD Graphics 630"] {
            let r = KVRow(name, "–"); let b = StackBar()
            gpuRows[name] = (r, b)
            views.append(r); views.append(fixedHeight(b, 6))
        }
        views.append(gpuNote)
        let st = place(views, in: gpuCard, spacing: 4, top: 8)
        st.setCustomSpacing(12, after: views[1])
    }

    private func buildBattery() {
        battRing.caption = "charge"
        let ring = fixedHeight(battRing, 62); ring.widthAnchor.constraint(equalToConstant: 62).isActive = true
        let kv = NSStackView(views: [healthRow, cyclesRow, condRow]); kv.orientation = .vertical; kv.spacing = 2; kv.alignment = .leading
        for v in [healthRow, cyclesRow, condRow] { v.widthAnchor.constraint(equalTo: kv.widthAnchor).isActive = true }
        let top = NSStackView(views: [ring, kv]); top.spacing = 12; top.alignment = .centerY
        _ = place([fixedHeight(top, 66), battTempRow, sourceRow], in: battCard, spacing: 3, top: 8)
    }

    private func buildDisk() {
        _ = place([diskRow, fixedHeight(diskBar, 6), ioRow, netRow, uptimeRow], in: diskCard, spacing: 5, top: 8)
    }

    private func buildMac() {
        let left = [KVRow("Model", "MacBook Pro 15\" 2018 (\(Machine.model))"),
                    KVRow("Processor", "Core i7-8850H · 2.6 GHz, Turbo 4.3 GHz · 45 W"),
                    KVRow("Memory", "16 GB DDR4 2400 MHz (soldered)")]
        let right = [KVRow("Graphics", "Radeon Pro 560X 4 GB + Intel UHD 630"),
                     KVRow("Storage", "512 GB Apple SSD (AP0512M) · APFS"),
                     KVRow("Security chip / OS", "Apple T2 · macOS \(ProcessInfo.processInfo.operatingSystemVersion.majorVersion).\(ProcessInfo.processInfo.operatingSystemVersion.minorVersion)")]
        func col(_ rows: [KVRow]) -> NSStackView {
            let s = NSStackView(views: rows); s.orientation = .vertical; s.spacing = 3; s.alignment = .leading
            for r in rows { r.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true }
            return s
        }
        let l = col(left), r = col(right)
        let h = NSStackView(views: [l, r]); h.distribution = .fillEqually; h.spacing = 24; h.alignment = .top
        _ = place([h], in: macCard, top: 10)
        macCard.valueLabel.stringValue = Machine.isThisLaptop ? "Pulse is tuned for this model" : Machine.model
    }

    // MARK: Live update

    override func didAppear() {
        timer?.invalidate()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.update() }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
        update()
    }

    override func willDisappear() { timer?.invalidate(); timer = nil }

    private func update() {
        tick += 1
        let s = Sampler.shared.sample(full: true)
        if tick % 3 == 1 {
            DispatchQueue.global(qos: .utility).async {
                let apps = Processes.snapshot().sorted { $0.rss > $1.rss }
                DispatchQueue.main.async { self.topApps = apps }
            }
        }
        // CPU
        cpuBig.stringValue = Fmt.pct(s.cpuTotal)
        cpuBig.textColor = Palette.level(s.cpuTotal, warn: 0.7, bad: 0.9) == Palette.green ? .labelColor : Palette.level(s.cpuTotal, warn: 0.7, bad: 0.9)
        cpuSub.stringValue = "user \(Fmt.pct(s.cpuUser)) · system \(Fmt.pct(s.cpuSystem))"
        cpuSpark.values = Sampler.shared.history
        cpuBars.values = s.perCore
        let threads = Double(Machine.logicalCores)
        loadRow.set(String(format: "%.1f / %.1f / %.1f  of %d", s.load.0, s.load.1, s.load.2, Machine.logicalCores),
                    color: s.load.0 > threads ? Palette.red : s.load.0 > threads * 0.7 ? Palette.orange : .labelColor)
        if let l = s.speedLimit {
            limitRow.set(l >= 100 ? "100% · not throttled" : "\(l)% · throttled by heat or power",
                         color: l >= 100 ? Palette.green : Palette.red)
        }
        // Thermals
        let cpuT = s.cpuTemp ?? 0
        tempRing.value = cpuT / Machine.tjMax
        tempRing.color = Palette.temp(s.cpuTemp)
        tempRing.text = Fmt.temp(s.cpuTemp)
        coreBars.values = s.coreTemps.map { $0 / 100 }
        coreBars.labels = s.coreTemps.map { "\(Int($0))°" }
        gpuTempRow.set(Fmt.temp(s.gpuTemp), color: Palette.temp(s.gpuTemp))
        palmRow.set(Fmt.temp(s.palmTemp), color: Palette.temp((s.palmTemp ?? 0) + 25))
        ssdRow.set(Fmt.temp(s.ssdTemp), color: Palette.temp(s.ssdTemp))
        let ts: (String, NSColor) = {
            switch s.thermalState {
            case .nominal: return ("Nominal", Palette.green)
            case .fair: return ("Fair (warm)", Palette.yellow)
            case .serious: return ("Serious (slowed)", Palette.orange)
            case .critical: return ("Critical", Palette.red)
            @unknown default: return ("Unknown", .secondaryLabelColor)
            }
        }()
        stateRow.set(ts.0, color: ts.1)
        thermCard.valueLabel.stringValue = "limit \(Int(Machine.tjMax))°C"
        // Fans
        for (i, f) in s.fans.prefix(2).enumerated() {
            fanRows[i].0.set("\(Int(f.rpm)) rpm · \(Fmt.pct(f.percent))", color: f.percent > 0.85 ? Palette.red : f.percent > 0.5 ? Palette.orange : .labelColor)
            fanRows[i].1.segments = [(f.rpm - f.min, Palette.level(f.percent, warn: 0.5, bad: 0.85))]
            fanRows[i].1.total = f.max - f.min
        }
        if let w = s.systemWatts { wattsRow.set(String(format: "%.0f W", w), color: w > 60 ? Palette.orange : .labelColor) }
        if let b = s.battery {
            adapterRow.set(b.onAC ? (b.adapterWatts.map { "\($0) W USB-C" } ?? "Connected") : "On battery", color: b.onAC ? .labelColor : Palette.orange)
        }
        let maxFan = s.fans.map(\.percent).max() ?? 0
        fanNote.stringValue = maxFan > 0.85 && s.cpuTotal < 0.35 && cpuT < 85
            ? "Fans are at full speed while the CPU is lightly loaded. See Speed Tips → fans."
            : "Fans speed up from ~2,000 rpm as the CPU passes ~70°C."
        // Memory
        let m = s.mem
        memBig.stringValue = "\(Fmt.bytes(m.used)) used of 16 GB"
        let p: (String, NSColor) = m.pressure >= 4 ? ("Pressure: critical", Palette.red) : m.pressure >= 2 ? ("Pressure: high", Palette.orange) : ("Pressure: normal", Palette.green)
        memPressure.text = p.0; memPressure.color = p.1; memPressure.invalidateIntrinsicContentSize(); memPressure.needsDisplay = true
        let segs: [(String, Double, NSColor)] = [("App", m.app, Palette.purple), ("Wired", m.wired, Palette.orange),
                                                 ("Compressed", m.compressed, Palette.pink), ("Cached", m.cached, Palette.teal.withAlphaComponent(0.6)),
                                                 ("Free", m.free, NSColor.labelColor.withAlphaComponent(0.15))]
        memBar.total = m.total
        memBar.segments = segs.dropLast().map { ($0.1, $0.2) }
        memLegend.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (n, v, c) in segs {
            let dot = NSImageView(image: Icon.symbol("circle.fill", c, size: 7)!)
            let l = label("\(n) \(Fmt.bytes(v))", size: 11, color: .secondaryLabelColor, mono: true)
            let h = NSStackView(views: [dot, l]); h.spacing = 4
            memLegend.addArrangedSubview(h)
        }
        swapRow.set("\(Fmt.bytes(m.swapUsed)) of \(Fmt.bytes(m.swapTotal))",
                    color: m.swapUsed > 4 * 1073741824 ? Palette.red : m.swapUsed > 1073741824 ? Palette.orange : .labelColor)
        swapBar.total = max(m.swapTotal, 1); swapBar.segments = [(m.swapUsed, m.swapUsed > 4 * 1073741824 ? Palette.red : Palette.orange)]
        let top = topApps.prefix(4).map { "\($0.name) \(Fmt.bytes($0.rss))" }.joined(separator: "  ·  ")
        memTop.stringValue = top.isEmpty ? "" : "Biggest: " + top
        // GPU
        for g in s.gpus {
            if let (r, b) = gpuRows[g.name] {
                r.set(Fmt.pct(g.utilization)); b.total = 1; b.segments = [(g.utilization, g.discrete ? Palette.pink : Palette.blue)]
            }
        }
        let dActive = s.gpus.first(where: { $0.discrete })?.utilization ?? 0 > 0.005
        gpuNote.stringValue = dActive ? "The Radeon is working: more heat and power. External displays and some apps keep it on."
                                      : "Running on Intel graphics: cooler and more efficient."
        gpuCard.valueLabel.stringValue = "auto-switching"
        // Battery
        if let b = s.battery {
            battRing.value = b.percent; battRing.text = Fmt.pct(b.percent)
            battRing.color = b.percent < 0.2 ? Palette.red : Palette.green
            healthRow.set("\(Fmt.pct(b.health)) of new", color: b.health < 0.8 ? Palette.red : .labelColor)
            cyclesRow.set("\(b.cycles) / \(Machine.ratedCycles)", color: b.cycles >= Machine.ratedCycles * 8 / 10 ? Palette.orange : .labelColor)
            condRow.set(b.condition, color: b.condition == "Normal" ? Palette.green : Palette.red)
            battTempRow.set(String(format: "%.0f°C", b.temperatureC), color: b.temperatureC > 40 ? Palette.orange : .labelColor)
            sourceRow.set(b.onAC ? (b.isCharging ? "Charging" : "Plugged in, not charging") : (b.minutesRemaining.map { "Battery · \(Fmt.duration(Double($0 * 60))) left" } ?? "Battery"))
            battCard.valueLabel.stringValue = String(format: "%.0f / %.0f mAh", b.maxMAh, b.designMAh)
        }
        // Disk & network
        let used = s.diskTotal - s.diskFree
        diskBar.total = max(s.diskTotal, 1); diskBar.segments = [(used, s.diskFree / max(s.diskTotal, 1) < 0.15 ? Palette.red : Palette.indigo)]
        diskRow.set("\(Fmt.bytes(s.diskFree)) of \(Fmt.bytes(s.diskTotal))", color: s.diskFree / max(s.diskTotal, 1) < 0.15 ? Palette.red : .labelColor)
        ioRow.set("\(Fmt.rate(s.diskReadRate)) / \(Fmt.rate(s.diskWriteRate))")
        netRow.set("\(Fmt.rate(s.netIn)) / \(Fmt.rate(s.netOut))")
        uptimeRow.set(Fmt.duration(s.uptime), color: s.uptime > 3 * 86400 ? Palette.orange : .labelColor)
        diskCard.valueLabel.stringValue = "SSD"
        host?.updateChrome()
    }

    override func footerStatus() -> String? {
        let s = Sampler.shared.last
        return "CPU \(Fmt.pct(s.cpuTotal)) · \(Fmt.temp(s.cpuTemp)) · swap \(Fmt.bytes(s.mem.swapUsed))"
    }

    override func actions() -> [Action] {
        [
            Action(title: "Show Processes", symbol: "list.bullet.rectangle", shortcut: "↵") { [weak self] in self?.host?.push(ProcessesScreen()) },
            Action(title: "Speed Tips", symbol: "bolt.fill", shortcut: "⌘T", key: "t", modifiers: [.command]) { [weak self] in self?.host?.push(TipsScreen()) },
            Action(title: "Copy Vitals Summary", symbol: "doc.on.doc", shortcut: "⇧⌘C", key: "c", modifiers: [.command, .shift]) { [weak self] in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(Self.summary(), forType: .string)
                self?.host?.toast("Vitals copied")
            },
            Action(title: "Open Activity Monitor", symbol: "gauge.with.dots.needle.67percent", shortcut: "⌘O", key: "o", modifiers: [.command], section: 1) {
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"), configuration: .init())
            },
        ]
    }

    static func summary() -> String {
        let s = Sampler.shared.last
        var out = "Pulse — \(Machine.model), \(Machine.cpuName)\n"
        out += "CPU \(Fmt.pct(s.cpuTotal)), load \(String(format: "%.1f", s.load.0)), \(Fmt.temp(s.cpuTemp)), speed limit \(s.speedLimit.map { "\($0)%" } ?? "?")\n"
        out += "Fans: " + s.fans.map { "\(Int($0.rpm)) rpm" }.joined(separator: ", ") + (s.systemWatts.map { String(format: ", %.0f W", $0) } ?? "") + "\n"
        out += "Memory: \(Fmt.bytes(s.mem.used)) used, swap \(Fmt.bytes(s.mem.swapUsed)) / \(Fmt.bytes(s.mem.swapTotal))\n"
        if let b = s.battery { out += "Battery: \(Fmt.pct(b.percent)), health \(Fmt.pct(b.health)), \(b.cycles) cycles, \(b.condition)\n" }
        out += "Disk: \(Fmt.bytes(s.diskFree)) free of \(Fmt.bytes(s.diskTotal)); uptime \(Fmt.duration(s.uptime))"
        return out
    }
}
