import AppKit
import Carbon.HIToolbox

// MARK: - Screen & Action

struct Action {
    var title: String
    var symbol: String
    var shortcut: String = ""          // shown in the menu / footer
    var key: String? = nil             // charactersIgnoringModifiers to match
    var keyCode: UInt16? = nil
    var modifiers: NSEvent.ModifierFlags = []
    var destructive = false
    var section = 0
    var handler: () -> Void
}

/// One page in the navigation stack (Raycast "command view").
class Screen: NSObject {
    weak var host: PulseWindow?
    var title: String { "" }
    var symbol: String { "circle" }
    var tint: NSColor { Palette.blue }
    var searchPlaceholder: String { "Search…" }
    var tabTitles: [String] { [] }
    var selectedTab = 0
    var searchText = ""
    var bodyView: NSView?

    func makeBody() -> NSView { NSView() }
    func didAppear() {}
    func willDisappear() {}
    func searchChanged() {}
    func tabChanged() {}
    func moveSelection(_ delta: Int, jump: Bool) {}
    func spacePressed() -> Bool { false }
    func selectAll() {}
    /// First action is the primary one (↵).
    func actions() -> [Action] { [] }
    func footerStatus() -> String? { nil }
    func refresh() {}
}

// MARK: - Panel

final class KeyPanel: NSPanel {
    var keyHandler: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func sendEvent(_ e: NSEvent) {
        if e.type == .keyDown, let h = keyHandler, h(e) { return }
        super.sendEvent(e)
    }
}

private final class FlippedView: NSView { override var isFlipped: Bool { true } }

final class PulseWindow: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    static let W: CGFloat = 860, H: CGFloat = 560
    private let headerH: CGFloat = 56, tabsH: CGFloat = 38, footerH: CGFloat = 40

    let panel: KeyPanel
    private let bg = NSVisualEffectView()
    private let back = NSButton()
    let search = NSTextField()
    private let headerAccessory = NSStackView()
    private let tabsBar = NSStackView()
    private let tabsContainer = NSView()
    private let body = NSView()
    private let footerIcon = NSImageView()
    private let footerTitle = label("", size: 12, weight: .medium, color: .secondaryLabelColor)
    private let footerStatus = label("", size: 12, color: .tertiaryLabelColor)
    private let primaryTitle = label("", size: 12, weight: .medium, color: .labelColor)
    private let primaryKey = KeyCap("↵")
    private let actionsTitle = label("Actions", size: 12, weight: .medium, color: .secondaryLabelColor)
    private let actionsKey = KeyCap("⌘K")
    private let footerDivider = NSBox()
    private var bodyTop: NSLayoutConstraint!
    private var overlay: ConfirmOverlay?
    private var toastTimer: Timer?
    private(set) var stack: [Screen] = []
    var pinned = false
    var current: Screen? { stack.last }

    override init() {
        panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: Self.W, height: Self.H),
                         styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: true)
        super.init()
        build()
    }

    // MARK: Build

    private func build() {
        panel.isFloatingPanel = true
        panel.level = .modalPanel
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.animationBehavior = .utilityWindow
        panel.delegate = self
        panel.keyHandler = { [weak self] e in self?.handleKey(e) ?? false }

        bg.material = .popover
        bg.blendingMode = .behindWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 14
        bg.layer?.masksToBounds = true
        bg.maskImage = Self.roundedMask(radius: 14)
        panel.contentView = bg

        // Header: back chevron + search + accessory
        back.bezelStyle = .regularSquare
        back.isBordered = false
        back.image = Icon.symbol("chevron.left", .secondaryLabelColor, size: 13, weight: .semibold)
        back.target = self; back.action = #selector(goBack)
        back.wantsLayer = true
        back.layer?.cornerRadius = 6
        back.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
        back.toolTip = "Back (Esc)"

        search.isBordered = false
        search.drawsBackground = false
        search.focusRingType = .none
        search.font = .systemFont(ofSize: 19, weight: .regular)
        search.delegate = self
        search.cell?.usesSingleLineMode = true
        search.cell?.isScrollable = true

        headerAccessory.orientation = .horizontal
        headerAccessory.spacing = 8

        tabsBar.orientation = .horizontal
        tabsBar.spacing = 4
        tabsBar.alignment = .centerY

        footerIcon.imageScaling = .scaleProportionallyUpOrDown
        footerDivider.boxType = .separator
        let primaryClick = NSClickGestureRecognizer(target: self, action: #selector(runPrimary))
        primaryTitle.addGestureRecognizer(primaryClick)
        let actionsClick = NSClickGestureRecognizer(target: self, action: #selector(showActions))
        actionsTitle.addGestureRecognizer(actionsClick)

        let headerSep = separatorLine(), footerSep = separatorLine(), tabsSep = separatorLine()
        tabsContainer.addSubview(tabsBar)
        tabsContainer.addSubview(tabsSep)
        for v in [back, search, headerAccessory, headerSep, tabsContainer, body, footerSep, footerIcon, footerTitle, footerStatus,
                  primaryTitle, primaryKey, footerDivider, actionsTitle, actionsKey] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            if v !== tabsBar && v !== tabsSep { bg.addSubview(v) }
        }
        tabsBar.translatesAutoresizingMaskIntoConstraints = false
        tabsSep.translatesAutoresizingMaskIntoConstraints = false
        footerTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        footerStatus.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        bodyTop = body.topAnchor.constraint(equalTo: headerSep.bottomAnchor)
        NSLayoutConstraint.activate([
            // Fixed window size, so Auto Layout never shrinks the panel to its content.
            bg.widthAnchor.constraint(equalToConstant: Self.W),
            bg.heightAnchor.constraint(equalToConstant: Self.H),
            back.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 16),
            back.centerYAnchor.constraint(equalTo: bg.topAnchor, constant: headerH / 2),
            back.widthAnchor.constraint(equalToConstant: 26), back.heightAnchor.constraint(equalToConstant: 24),
            search.leadingAnchor.constraint(equalTo: back.trailingAnchor, constant: 12),
            search.centerYAnchor.constraint(equalTo: back.centerYAnchor),
            search.trailingAnchor.constraint(equalTo: headerAccessory.leadingAnchor, constant: -10),
            headerAccessory.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -16),
            headerAccessory.centerYAnchor.constraint(equalTo: back.centerYAnchor),
            headerSep.topAnchor.constraint(equalTo: bg.topAnchor, constant: headerH),
            headerSep.leadingAnchor.constraint(equalTo: bg.leadingAnchor), headerSep.trailingAnchor.constraint(equalTo: bg.trailingAnchor),

            tabsContainer.topAnchor.constraint(equalTo: headerSep.bottomAnchor),
            tabsContainer.leadingAnchor.constraint(equalTo: bg.leadingAnchor), tabsContainer.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
            tabsContainer.heightAnchor.constraint(equalToConstant: tabsH),
            tabsBar.leadingAnchor.constraint(equalTo: tabsContainer.leadingAnchor, constant: 12),
            tabsBar.centerYAnchor.constraint(equalTo: tabsContainer.centerYAnchor),
            tabsBar.trailingAnchor.constraint(lessThanOrEqualTo: tabsContainer.trailingAnchor, constant: -12),
            tabsSep.bottomAnchor.constraint(equalTo: tabsContainer.bottomAnchor),
            tabsSep.leadingAnchor.constraint(equalTo: tabsContainer.leadingAnchor), tabsSep.trailingAnchor.constraint(equalTo: tabsContainer.trailingAnchor),

            bodyTop,
            body.leadingAnchor.constraint(equalTo: bg.leadingAnchor), body.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
            body.bottomAnchor.constraint(equalTo: footerSep.topAnchor),
            footerSep.bottomAnchor.constraint(equalTo: bg.bottomAnchor, constant: -footerH),
            footerSep.leadingAnchor.constraint(equalTo: bg.leadingAnchor), footerSep.trailingAnchor.constraint(equalTo: bg.trailingAnchor),

            footerIcon.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 16),
            footerIcon.centerYAnchor.constraint(equalTo: bg.bottomAnchor, constant: -footerH / 2),
            footerIcon.widthAnchor.constraint(equalToConstant: 16), footerIcon.heightAnchor.constraint(equalToConstant: 16),
            footerTitle.leadingAnchor.constraint(equalTo: footerIcon.trailingAnchor, constant: 8),
            footerTitle.centerYAnchor.constraint(equalTo: footerIcon.centerYAnchor),
            footerStatus.leadingAnchor.constraint(equalTo: footerTitle.trailingAnchor, constant: 10),
            footerStatus.centerYAnchor.constraint(equalTo: footerIcon.centerYAnchor),
            footerStatus.trailingAnchor.constraint(lessThanOrEqualTo: primaryTitle.leadingAnchor, constant: -12),

            actionsKey.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -14),
            actionsKey.centerYAnchor.constraint(equalTo: footerIcon.centerYAnchor),
            actionsTitle.trailingAnchor.constraint(equalTo: actionsKey.leadingAnchor, constant: -6),
            actionsTitle.centerYAnchor.constraint(equalTo: footerIcon.centerYAnchor),
            footerDivider.trailingAnchor.constraint(equalTo: actionsTitle.leadingAnchor, constant: -10),
            footerDivider.centerYAnchor.constraint(equalTo: footerIcon.centerYAnchor),
            footerDivider.widthAnchor.constraint(equalToConstant: 1), footerDivider.heightAnchor.constraint(equalToConstant: 14),
            primaryKey.trailingAnchor.constraint(equalTo: footerDivider.leadingAnchor, constant: -10),
            primaryKey.centerYAnchor.constraint(equalTo: footerIcon.centerYAnchor),
            primaryTitle.trailingAnchor.constraint(equalTo: primaryKey.leadingAnchor, constant: -6),
            primaryTitle.centerYAnchor.constraint(equalTo: footerIcon.centerYAnchor),
        ])
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let d = radius * 2 + 1
        let img = NSImage(size: NSSize(width: d, height: d), flipped: false) { r in
            NSColor.black.setFill(); NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill(); return true
        }
        img.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        img.resizingMode = .stretch
        return img
    }

    // MARK: Show / hide

    var isVisible: Bool { panel.isVisible }
    func toggle() { isVisible ? hide() : show() }

    func show() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let vf = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: (vf.midX - Self.W / 2).rounded(), y: (vf.maxY - vf.height * 0.16 - Self.H).rounded()))
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(search)
        current?.didAppear()
        updateChrome()
    }

    func hide() {
        guard panel.isVisible else { return }
        dismissOverlay()
        current?.willDisappear()
        panel.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        if !pinned && overlay == nil { hide() }
    }

    // MARK: Navigation

    func setRoot(_ s: Screen) {
        stack.forEach { $0.willDisappear() }
        stack = []
        push(s, animated: false)
    }

    func push(_ s: Screen, animated: Bool = true) {
        current?.willDisappear()
        current?.searchText = search.stringValue
        s.host = self
        stack.append(s)
        install(s)
        if isVisible { s.didAppear() }
    }

    @objc func goBack() {
        guard stack.count > 1 else { return }
        let old = stack.removeLast()
        old.willDisappear()
        if let s = current { install(s); if isVisible { s.didAppear() } }
    }

    private func install(_ s: Screen) {
        body.subviews.forEach { $0.removeFromSuperview() }
        // Each screen builds its view once; going back re-shows the same view with its state.
        let v = s.bodyView ?? s.makeBody()
        s.bodyView = v
        v.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(v)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: body.topAnchor), v.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            v.leadingAnchor.constraint(equalTo: body.leadingAnchor), v.trailingAnchor.constraint(equalTo: body.trailingAnchor),
        ])
        search.stringValue = s.searchText
        search.placeholderString = s.searchPlaceholder
        panel.makeFirstResponder(search)
        rebuildTabs()
        updateChrome()
    }

    func rebuildTabs() {
        tabsBar.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let s = current else { return }
        let titles = s.tabTitles
        tabsContainer.isHidden = titles.isEmpty
        bodyTop.constant = titles.isEmpty ? 0 : tabsH
        for (i, t) in titles.enumerated() {
            let b = TabButton(title: t, selected: i == s.selectedTab) { [weak self] in self?.selectTab(i) }
            tabsBar.addArrangedSubview(b)
        }
    }

    func selectTab(_ i: Int) {
        guard let s = current, !s.tabTitles.isEmpty else { return }
        let n = s.tabTitles.count
        s.selectedTab = (i + n) % n
        s.tabChanged()
        rebuildTabs()
        updateChrome()
    }

    func setHeaderAccessory(_ views: [NSView]) {
        headerAccessory.arrangedSubviews.forEach { $0.removeFromSuperview() }
        views.forEach { headerAccessory.addArrangedSubview($0) }
    }

    /// Refreshes back button, footer and primary action.
    func updateChrome() {
        guard let s = current else { return }
        back.isHidden = stack.count <= 1
        footerIcon.image = Icon.tile(s.symbol, s.tint, size: 16)
        if toastTimer == nil {
            footerTitle.stringValue = s.title
            footerTitle.textColor = .secondaryLabelColor
            footerStatus.stringValue = s.footerStatus() ?? ""
        }
        let acts = s.actions()
        if let p = acts.first {
            primaryTitle.stringValue = p.title
            primaryTitle.textColor = p.destructive ? Palette.red : .labelColor
            primaryTitle.isHidden = false; primaryKey.isHidden = false
        } else {
            primaryTitle.isHidden = true; primaryKey.isHidden = true
        }
        footerDivider.isHidden = acts.count < 2
        actionsTitle.isHidden = acts.count < 2; actionsKey.isHidden = acts.count < 2
    }

    // MARK: Toast

    func toast(_ text: String, style: NSColor = Palette.green, symbol: String = "checkmark.circle.fill") {
        toastTimer?.invalidate()
        footerIcon.image = Icon.symbol(symbol, style, size: 14, weight: .semibold)
        footerTitle.stringValue = text
        footerTitle.textColor = .labelColor
        footerStatus.stringValue = ""
        toastTimer = Timer.scheduledTimer(withTimeInterval: 3.5, repeats: false) { [weak self] _ in
            self?.toastTimer = nil
            self?.updateChrome()
        }
    }

    // MARK: Confirmation overlay (in-window, like Raycast's alerts)

    func confirm(title: String, message: String, confirmTitle: String, destructive: Bool = true,
                 symbol: String = "trash.fill", onConfirm: @escaping () -> Void) {
        dismissOverlay()
        let o = ConfirmOverlay(title: title, message: message, confirmTitle: confirmTitle, destructive: destructive, symbol: symbol)
        o.onDone = { [weak self] ok in
            self?.dismissOverlay()
            if ok { onConfirm() }
        }
        o.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(o)
        NSLayoutConstraint.activate([
            o.topAnchor.constraint(equalTo: bg.topAnchor), o.bottomAnchor.constraint(equalTo: bg.bottomAnchor),
            o.leadingAnchor.constraint(equalTo: bg.leadingAnchor), o.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
        ])
        overlay = o
    }

    private func dismissOverlay() {
        overlay?.removeFromSuperview()
        overlay = nil
        panel.makeFirstResponder(search)
    }

    // MARK: Actions menu (⌘K)

    @objc func showActions() {
        guard let s = current else { return }
        let acts = s.actions()
        guard !acts.isEmpty else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        var lastSection = acts.first?.section ?? 0
        for a in acts {
            if a.section != lastSection { menu.addItem(.separator()); lastSection = a.section }
            let item = NSMenuItem(title: a.title, action: #selector(menuAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = ActionBox(a)
            item.image = Icon.symbol(a.symbol, a.destructive ? Palette.red : .labelColor, size: 13)
            if a.destructive {
                item.attributedTitle = NSAttributedString(string: a.title, attributes: [.foregroundColor: Palette.red, .font: NSFont.menuFont(ofSize: 13)])
            }
            if !a.shortcut.isEmpty {
                // Display-only shortcut, right-aligned like Raycast.
                let t = NSMutableAttributedString(attributedString: item.attributedTitle ?? NSAttributedString(string: a.title, attributes: [.font: NSFont.menuFont(ofSize: 13)]))
                t.append(NSAttributedString(string: "\t" + a.shortcut, attributes: [.foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.menuFont(ofSize: 12)]))
                let ps = NSMutableParagraphStyle(); ps.tabStops = [NSTextTab(textAlignment: .right, location: 260)]
                t.addAttribute(.paragraphStyle, value: ps, range: NSRange(location: 0, length: t.length))
                item.attributedTitle = t
            }
            menu.addItem(item)
        }
        let p = NSPoint(x: Self.W - 290, y: footerH + 4)
        menu.popUp(positioning: nil, at: p, in: bg)
    }

    @objc private func menuAction(_ sender: NSMenuItem) {
        (sender.representedObject as? ActionBox)?.action.handler()
    }

    @objc private func runPrimary() { current?.actions().first?.handler() }

    // MARK: Keys

    private func handleKey(_ e: NSEvent) -> Bool {
        if let o = overlay { return o.handleKey(e) }
        guard let s = current else { return false }
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
        let chars = e.charactersIgnoringModifiers?.lowercased() ?? ""

        switch Int(e.keyCode) {
        case kVK_Escape:
            if !search.stringValue.isEmpty { search.stringValue = ""; s.searchText = ""; s.searchChanged(); return true }
            if stack.count > 1 { goBack() } else { hide() }
            return true
        case kVK_UpArrow: s.moveSelection(-1, jump: mods.contains(.command)); return true
        case kVK_DownArrow: s.moveSelection(1, jump: mods.contains(.command)); return true
        case kVK_Tab where !s.tabTitles.isEmpty:
            selectTab(s.selectedTab + (mods.contains(.shift) ? -1 : 1)); return true
        case kVK_LeftArrow where mods == [.command] && stack.count > 1 && search.stringValue.isEmpty:
            goBack(); return true
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if mods.isEmpty { s.actions().first?.handler(); return true }
        case kVK_Space where mods.isEmpty && search.stringValue.isEmpty:
            if s.spacePressed() { updateChrome(); return true }
        default: break
        }
        if mods == [.command] && chars == "k" { showActions(); return true }
        if mods == [.command] && chars == "a", search.stringValue.isEmpty || search.currentEditor()?.selectedRange.length == search.stringValue.count {
            s.selectAll(); updateChrome(); return true
        }
        if mods == [.command] && chars == "w" { hide(); return true }
        if mods == [.command, .shift] && chars == "p" { pinned.toggle(); toast(pinned ? "Window stays open" : "Window closes when you click away", style: Palette.blue, symbol: "pin.fill"); return true }
        if mods == [.command] && chars == "r" { s.refresh(); toast("Refreshing…", style: Palette.blue, symbol: "arrow.clockwise"); return true }
        for a in s.actions() where !a.modifiers.isEmpty || a.keyCode != nil {
            if let kc = a.keyCode, kc == e.keyCode, mods == a.modifiers { a.handler(); return true }
            if let k = a.key, k == chars, mods == a.modifiers { a.handler(); return true }
        }
        return false
    }

    // MARK: Search

    func controlTextDidChange(_ obj: Notification) {
        current?.searchText = search.stringValue
        current?.searchChanged()
        updateChrome()
    }
}

private final class ActionBox { let action: Action; init(_ a: Action) { action = a } }

// MARK: - Tab pill

final class TabButton: NSView {
    private let onClick: () -> Void
    private let text: String
    private let selected: Bool
    init(title: String, selected: Bool, onClick: @escaping () -> Void) {
        self.text = title; self.selected = selected; self.onClick = onClick
        super.init(frame: .zero)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }
    private var attrs: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: 12, weight: selected ? .semibold : .regular),
         .foregroundColor: selected ? NSColor.labelColor : NSColor.secondaryLabelColor]
    }
    override var intrinsicContentSize: NSSize { NSSize(width: ceil((text as NSString).size(withAttributes: attrs).width) + 20, height: 24) }
    override func draw(_ r: NSRect) {
        if selected {
            NSColor.labelColor.withAlphaComponent(0.12).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        let s = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: NSPoint(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2), withAttributes: attrs)
    }
    override func mouseDown(with event: NSEvent) { onClick() }
}

// MARK: - Confirmation overlay

final class ConfirmOverlay: NSView {
    var onDone: ((Bool) -> Void)?
    init(title: String, message: String, confirmTitle: String, destructive: Bool, symbol: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.35).cgColor

        let card = NSVisualEffectView()
        card.material = .popover; card.state = .active; card.blendingMode = .withinWindow
        card.wantsLayer = true; card.layer?.cornerRadius = 12; card.layer?.masksToBounds = true
        let icon = NSImageView(image: Icon.tile(symbol, destructive ? Palette.red : Palette.blue, size: 34))
        let t = label(title, size: 15, weight: .semibold); t.alignment = .center
        t.lineBreakMode = .byWordWrapping; t.maximumNumberOfLines = 2
        let m = wrappingLabel(message, size: 12.5); m.alignment = .center
        let cancel = OverlayButton(title: "Cancel", key: "Esc", primary: false, destructive: false) { [weak self] in self?.onDone?(false) }
        let ok = OverlayButton(title: confirmTitle, key: "↵", primary: true, destructive: destructive) { [weak self] in self?.onDone?(true) }
        let buttons = NSStackView(views: [cancel, ok]); buttons.distribution = .fillEqually; buttons.spacing = 10
        let st = NSStackView(views: [icon, t, m, buttons])
        st.orientation = .vertical; st.spacing = 10; st.alignment = .centerX
        st.setCustomSpacing(18, after: m)
        st.edgeInsets = NSEdgeInsets(top: 22, left: 22, bottom: 18, right: 22)
        for v in [card, st] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        addSubview(card); card.addSubview(st)
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor), card.centerYAnchor.constraint(equalTo: centerYAnchor),
            card.widthAnchor.constraint(equalToConstant: 340),
            st.topAnchor.constraint(equalTo: card.topAnchor), st.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            st.leadingAnchor.constraint(equalTo: card.leadingAnchor), st.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            m.widthAnchor.constraint(equalToConstant: 296), t.widthAnchor.constraint(equalToConstant: 296),
            buttons.widthAnchor.constraint(equalToConstant: 296),
            icon.widthAnchor.constraint(equalToConstant: 34), icon.heightAnchor.constraint(equalToConstant: 34),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func mouseDown(with event: NSEvent) {}   // swallow clicks behind the card

    func handleKey(_ e: NSEvent) -> Bool {
        switch Int(e.keyCode) {
        case kVK_Escape: onDone?(false)
        case kVK_Return, kVK_ANSI_KeypadEnter: onDone?(true)
        default: break
        }
        return true
    }
}

private final class OverlayButton: NSView {
    private let onClick: () -> Void
    init(title: String, key: String, primary: Bool, destructive: Bool, onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.backgroundColor = (primary ? (destructive ? Palette.red : Palette.blue) : NSColor.labelColor.withAlphaComponent(0.1)).cgColor
        let t = label(title, size: 13, weight: .semibold, color: primary ? .white : .labelColor)
        let k = label(key, size: 11, weight: .medium, color: primary ? NSColor.white.withAlphaComponent(0.75) : .secondaryLabelColor)
        let st = NSStackView(views: [t, k]); st.spacing = 6
        st.translatesAutoresizingMaskIntoConstraints = false
        addSubview(st)
        NSLayoutConstraint.activate([
            st.centerXAnchor.constraint(equalTo: centerXAnchor), st.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 32),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func mouseDown(with event: NSEvent) { onClick() }
}

// MARK: - Debug (PULSE_DUMP=1 prints the view tree after showing)
extension PulseWindow {
    func dumpViews() {
        func walk(_ v: NSView, _ d: Int) {
            guard d < 9 else { return }
            print(String(repeating: "  ", count: d) + "\(type(of: v)) \(NSStringFromRect(v.frame))\(v.isHidden ? " hidden" : "")")
            v.subviews.forEach { walk($0, d + 1) }
        }
        if let c = panel.contentView { walk(c, 0) }
    }
}
