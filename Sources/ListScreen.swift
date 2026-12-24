import AppKit
import QuickLookThumbnailing

struct Row {
    var id: String
    var section: String? = nil
    var icon: NSImage? = nil
    var title: String
    var subtitle: String = ""
    var accessory: String = ""
    var accessoryColor: NSColor = .secondaryLabelColor
    var tag: (String, NSColor)? = nil
    var checkable = false
    var keywords: String = ""
}

private enum Entry { case header(String, String), row(Int) }

private final class RowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.1).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 8, dy: 1), xRadius: 8, yRadius: 8).fill()
    }
    override var isEmphasized: Bool { get { false } set {} }
}

private final class RowCell: NSTableCellView {
    let check = NSImageView(), icon = NSImageView()
    let title = label(""), subtitle = label("", color: .secondaryLabelColor), accessory = label("", size: 12, color: .secondaryLabelColor, mono: true)
    var tagView: TagView?
    private var iconLeading: NSLayoutConstraint!

    override init(frame: NSRect) {
        super.init(frame: frame)
        icon.imageScaling = .scaleProportionallyUpOrDown
        check.imageScaling = .scaleProportionallyUpOrDown
        title.font = .systemFont(ofSize: 13)
        subtitle.font = .systemFont(ofSize: 12.5)
        accessory.alignment = .right
        for v in [check, icon, title, subtitle, accessory] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        // Title truncates before the accessory or tag does; subtitle gives way first.
        title.setContentCompressionResistancePriority(.init(260), for: .horizontal)
        subtitle.setContentCompressionResistancePriority(.init(250), for: .horizontal)
        accessory.setContentCompressionResistancePriority(.required, for: .horizontal)
        title.setContentHuggingPriority(.required, for: .horizontal)
        iconLeading = icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18)
        NSLayoutConstraint.activate([
            check.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            check.centerYAnchor.constraint(equalTo: centerYAnchor),
            check.widthAnchor.constraint(equalToConstant: 16), check.heightAnchor.constraint(equalToConstant: 16),
            iconLeading, icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 20), icon.heightAnchor.constraint(equalToConstant: 20),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            subtitle.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 8),
            subtitle.centerYAnchor.constraint(equalTo: centerYAnchor),
            accessory.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            accessory.centerYAnchor.constraint(equalTo: centerYAnchor),
            subtitle.trailingAnchor.constraint(lessThanOrEqualTo: accessory.leadingAnchor, constant: -10),
            title.trailingAnchor.constraint(lessThanOrEqualTo: accessory.leadingAnchor, constant: -10),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ r: Row, checked: Bool, showChecks: Bool) {
        check.isHidden = !showChecks
        iconLeading.constant = showChecks ? 44 : 18
        check.image = checked ? Icon.symbol("checkmark.circle.fill", Palette.blue, size: 15, weight: .semibold)
                              : Icon.symbol("circle", .tertiaryLabelColor, size: 15)
        icon.image = r.icon
        title.stringValue = r.title
        subtitle.stringValue = r.subtitle
        accessory.stringValue = r.accessory
        accessory.textColor = r.accessoryColor
        tagView?.removeFromSuperview(); tagView = nil
        if let (t, c) = r.tag {
            let tv = TagView(t, color: c)
            tv.translatesAutoresizingMaskIntoConstraints = false
            addSubview(tv)
            NSLayoutConstraint.activate([
                tv.trailingAnchor.constraint(equalTo: r.accessory.isEmpty ? trailingAnchor : accessory.leadingAnchor, constant: r.accessory.isEmpty ? -20 : -8),
                tv.centerYAnchor.constraint(equalTo: centerYAnchor),
                tv.leadingAnchor.constraint(greaterThanOrEqualTo: subtitle.trailingAnchor, constant: 6),
                tv.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 8),
            ])
            tv.setContentCompressionResistancePriority(.required, for: .horizontal)
            tagView = tv
        }
    }
}

private final class HeaderCell: NSTableCellView {
    let title = label("", size: 11.5, weight: .semibold, color: .secondaryLabelColor)
    let right = label("", size: 11.5, color: .tertiaryLabelColor, mono: true)
    override init(frame: NSRect) {
        super.init(frame: frame)
        for v in [title, right] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            title.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            right.centerYAnchor.constraint(equalTo: title.centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// Raycast-style list (optionally with a detail pane on the right).
class ListScreen: Screen, NSTableViewDataSource, NSTableViewDelegate {
    var rows: [Row] = []
    var checked = Set<String>()
    var showsDetail: Bool { true }
    var detailWidth: CGFloat { 380 }
    var showsChecks: Bool { false }
    var rowHeight: CGFloat { 40 }

    let table = NSTableView()
    private let listScroll = NSScrollView()
    private let detailScroll = NSScrollView()
    private let detailDoc = FlippedDocView()
    private let empty = NSStackView()
    private let emptyIcon = NSImageView()
    private let emptyTitle = label("", size: 14, weight: .semibold, color: .secondaryLabelColor)
    private let emptySub = wrappingLabel("", size: 12, color: .tertiaryLabelColor)
    private let spinner = NSProgressIndicator()
    private var entries: [Entry] = []
    private var detailToken = 0

    // Subclass hooks
    func rowVisible(_ r: Row) -> Bool { true }
    func detail(for r: Row) -> NSView? { nil }
    func emptyState() -> (symbol: String, title: String, subtitle: String, loading: Bool) {
        ("magnifyingglass", "No results", "", false)
    }
    func sectionSummary(_ section: String, rows: [Row]) -> String { "\(rows.count)" }
    func selectionChanged() {}

    override func makeBody() -> NSView {
        let root = NSView()
        let col = NSTableColumn(identifier: .init("c"))
        table.addTableColumn(col)
        table.headerView = nil
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.style = .plain
        table.selectionHighlightStyle = .regular
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        listScroll.documentView = table
        listScroll.drawsBackground = false
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        listScroll.scrollerStyle = .overlay
        listScroll.contentInsets = NSEdgeInsets(top: 6, left: 0, bottom: 8, right: 0)

        detailScroll.documentView = detailDoc
        detailScroll.drawsBackground = false
        detailScroll.hasVerticalScroller = true
        detailScroll.autohidesScrollers = true
        detailScroll.scrollerStyle = .overlay

        empty.orientation = .vertical
        empty.alignment = .centerX
        empty.spacing = 8
        emptyIcon.imageScaling = .scaleProportionallyUpOrDown
        spinner.style = .spinning; spinner.controlSize = .small
        emptySub.alignment = .center
        for v in [spinner, emptyIcon, emptyTitle, emptySub] { empty.addArrangedSubview(v) }

        let sep = NSBox(); sep.boxType = .separator
        for v in [listScroll, detailScroll, sep, empty] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        detailScroll.isHidden = !showsDetail
        sep.isHidden = !showsDetail
        NSLayoutConstraint.activate([
            listScroll.topAnchor.constraint(equalTo: root.topAnchor), listScroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            listScroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            listScroll.trailingAnchor.constraint(equalTo: showsDetail ? sep.leadingAnchor : root.trailingAnchor),
            sep.topAnchor.constraint(equalTo: root.topAnchor), sep.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sep.widthAnchor.constraint(equalToConstant: 1),
            sep.trailingAnchor.constraint(equalTo: detailScroll.leadingAnchor),
            detailScroll.topAnchor.constraint(equalTo: root.topAnchor), detailScroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            detailScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            detailScroll.widthAnchor.constraint(equalToConstant: showsDetail ? detailWidth : 0),
            empty.centerXAnchor.constraint(equalTo: listScroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: listScroll.centerYAnchor, constant: -10),
            empty.widthAnchor.constraint(lessThanOrEqualTo: listScroll.widthAnchor, constant: -60),
            emptyIcon.widthAnchor.constraint(equalToConstant: 36), emptyIcon.heightAnchor.constraint(equalToConstant: 36),
            emptySub.widthAnchor.constraint(lessThanOrEqualToConstant: 380),
        ])
        rebuild(keepSelection: false)
        return root
    }

    // MARK: Data

    var visibleRows: [Row] { entries.compactMap { if case .row(let i) = $0 { return rows[i] } else { return nil } } }

    var selectedRow: Row? {
        let i = table.selectedRow
        guard i >= 0, i < entries.count, case .row(let r) = entries[i] else { return nil }
        return rows[r]
    }

    /// Rows the bulk actions apply to: the checked ones, or the selected one if none are checked.
    var targetRows: [Row] {
        let c = rows.filter { checked.contains($0.id) }
        return c.isEmpty ? (selectedRow.map { [$0] } ?? []) : c
    }

    func setRows(_ new: [Row], keepSelection: Bool = true) {
        rows = new
        let ids = Set(new.map(\.id))
        checked = checked.intersection(ids)
        rebuild(keepSelection: keepSelection)
    }

    func rebuild(keepSelection: Bool = true) {
        let keep = keepSelection ? selectedRow?.id : nil
        let q = searchText.lowercased().trimmingCharacters(in: .whitespaces)
        var order: [String] = []
        var groups: [String: [Int]] = [:]
        for (i, r) in rows.enumerated() where rowVisible(r) {
            if !q.isEmpty {
                let hay = (r.title + " " + r.subtitle + " " + r.keywords + " " + (r.section ?? "")).lowercased()
                if !q.split(separator: " ").allSatisfy({ hay.contains($0) }) { continue }
            }
            let s = r.section ?? ""
            if groups[s] == nil { order.append(s) }
            groups[s, default: []].append(i)
        }
        entries = []
        for s in order {
            let idx = groups[s]!
            if !s.isEmpty { entries.append(.header(s, sectionSummary(s, rows: idx.map { rows[$0] }))) }
            entries.append(contentsOf: idx.map { .row($0) })
        }
        table.reloadData()
        var sel = entries.firstIndex { if case .row = $0 { return true } else { return false } }
        if let keep, let i = entries.firstIndex(where: { if case .row(let r) = $0 { return rows[r].id == keep } else { return false } }) { sel = i }
        if let sel {
            table.selectRowIndexes([sel], byExtendingSelection: false)
            // Keep the first section header in view when the first row is selected.
            table.scrollRowToVisible(sel <= 1 ? 0 : sel)
        }
        let e = emptyState()
        let isEmpty = visibleRows.isEmpty
        empty.isHidden = !isEmpty
        emptyIcon.image = Icon.symbol(e.symbol, .tertiaryLabelColor, size: 28)
        emptyIcon.isHidden = e.loading
        spinner.isHidden = !e.loading
        if e.loading { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        emptyTitle.stringValue = e.title
        emptySub.stringValue = e.subtitle
        emptySub.isHidden = e.subtitle.isEmpty
        updateDetail()
        host?.updateChrome()
    }

    override func searchChanged() { rebuild(keepSelection: false) }
    override func tabChanged() { rebuild(keepSelection: false) }

    // MARK: Selection & checks

    override func moveSelection(_ delta: Int, jump: Bool) {
        guard !entries.isEmpty else { return }
        let rowIdx = entries.indices.filter { if case .row = entries[$0] { return true } else { return false } }
        guard !rowIdx.isEmpty else { return }
        var target: Int
        if jump { target = delta < 0 ? rowIdx.first! : rowIdx.last! }
        else {
            let cur = table.selectedRow
            let pos = rowIdx.firstIndex(of: cur) ?? 0
            target = rowIdx[max(0, min(rowIdx.count - 1, pos + delta))]
        }
        table.selectRowIndexes([target], byExtendingSelection: false)
        table.scrollRowToVisible(target)
        if target == rowIdx.first, let firstHeader = entries.firstIndex(where: { if case .header = $0 { return true } else { return false } }), firstHeader < target {
            table.scrollRowToVisible(firstHeader)
        }
    }

    override func spacePressed() -> Bool {
        guard showsChecks, let r = selectedRow, r.checkable else { return false }
        if checked.contains(r.id) { checked.remove(r.id) } else { checked.insert(r.id) }
        reloadVisibleCells()
        moveSelection(1, jump: false)
        return true
    }

    override func selectAll() {
        guard showsChecks else { return }
        let vis = visibleRows.filter(\.checkable).map(\.id)
        if Set(vis).isSubset(of: checked) { checked.subtract(vis) } else { checked.formUnion(vis) }
        reloadVisibleCells()
    }

    func reloadVisibleCells() {
        let range = table.rows(in: table.visibleRect)
        table.reloadData(forRowIndexes: IndexSet(integersIn: range.location..<(range.location + range.length)), columnIndexes: [0])
        host?.updateChrome()
    }

    var checkedSize: String? { nil }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .header = entries[row] { return row == 0 ? 26 : 34 }
        return rowHeight
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { RowView() }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .row = entries[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch entries[row] {
        case .header(let t, let right):
            let c = tableView.makeView(withIdentifier: .init("h"), owner: nil) as? HeaderCell ?? {
                let h = HeaderCell(); h.identifier = .init("h"); return h
            }()
            c.title.stringValue = t
            c.right.stringValue = right
            return c
        case .row(let i):
            let c = tableView.makeView(withIdentifier: .init("r"), owner: nil) as? RowCell ?? {
                let r = RowCell(); r.identifier = .init("r"); return r
            }()
            let r = rows[i]
            c.configure(r, checked: checked.contains(r.id), showChecks: showsChecks && r.checkable)
            return c
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateDetail()
        selectionChanged()
        host?.updateChrome()
    }

    @objc private func doubleClicked() {
        let row = table.clickedRow
        guard row >= 0 else { return }
        actions().first?.handler()
    }

    // Click on the checkbox area toggles it.
    func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {}

    // MARK: Detail

    func updateDetail() {
        guard showsDetail else { return }
        detailDoc.subviews.forEach { $0.removeFromSuperview() }
        guard let r = selectedRow, let v = detail(for: r) else { return }
        v.translatesAutoresizingMaskIntoConstraints = false
        detailDoc.addSubview(v)
        detailDoc.frame = NSRect(x: 0, y: 0, width: detailWidth, height: 10)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: detailDoc.topAnchor),
            v.leadingAnchor.constraint(equalTo: detailDoc.leadingAnchor),
            v.widthAnchor.constraint(equalToConstant: detailWidth),
        ])
        detailDoc.layoutSubtreeIfNeeded()
        let h = max(v.fittingSize.height, detailScroll.contentSize.height)
        detailDoc.frame = NSRect(x: 0, y: 0, width: detailWidth, height: h)
        detailScroll.contentView.scroll(to: .zero)
    }

    /// Async QuickLook thumbnail into an image view (used by file detail panes).
    func loadThumbnail(for url: URL, into iv: NSImageView, size: CGFloat = 160) {
        detailToken += 1
        let token = detailToken
        let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size),
                                               scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .all)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak self] rep, _ in
            DispatchQueue.main.async {
                guard let self, token == self.detailToken, let rep else { return }
                iv.image = rep.nsImage
            }
        }
    }
}

final class FlippedDocView: NSView { override var isFlipped: Bool { true } }

// MARK: - Detail builder

/// Builds a Raycast-style detail pane: header, optional preview, markdown-ish text, metadata.
final class DetailBuilder {
    let stack = NSStackView()
    private let width: CGFloat
    init(width: CGFloat) {
        self.width = width
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 20, right: 20)
    }
    private var inner: CGFloat { width - 40 }

    @discardableResult
    func header(_ icon: NSImage?, _ title: String, _ subtitle: String = "") -> Self {
        let iv = NSImageView(image: icon ?? NSImage())
        iv.translatesAutoresizingMaskIntoConstraints = false
        let t = label(title, size: 15, weight: .semibold); t.lineBreakMode = .byTruncatingMiddle
        let s = label(subtitle, size: 12, color: .secondaryLabelColor); s.lineBreakMode = .byTruncatingMiddle
        let v = NSStackView(views: subtitle.isEmpty ? [t] : [t, s]); v.orientation = .vertical; v.alignment = .leading; v.spacing = 2
        let h = NSStackView(views: [iv, v]); h.spacing = 12; h.alignment = .centerY
        NSLayoutConstraint.activate([iv.widthAnchor.constraint(equalToConstant: 32), iv.heightAnchor.constraint(equalToConstant: 32),
                                     t.widthAnchor.constraint(lessThanOrEqualToConstant: inner - 44)])
        stack.addArrangedSubview(h)
        return self
    }

    @discardableResult
    func preview(_ iv: NSImageView, height: CGFloat = 150) -> Self {
        iv.imageScaling = .scaleProportionallyDown
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.wantsLayer = true
        NSLayoutConstraint.activate([iv.widthAnchor.constraint(equalToConstant: inner), iv.heightAnchor.constraint(equalToConstant: height)])
        stack.addArrangedSubview(iv)
        return self
    }

    @discardableResult
    func text(_ s: String, size: CGFloat = 12.5, color: NSColor = .labelColor) -> Self {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = .systemFont(ofSize: size)
        l.textColor = color
        l.isSelectable = true
        l.preferredMaxLayoutWidth = inner
        l.translatesAutoresizingMaskIntoConstraints = false
        l.widthAnchor.constraint(equalToConstant: inner).isActive = true
        stack.addArrangedSubview(l)
        return self
    }

    @discardableResult
    func code(_ s: String) -> Self {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        l.textColor = .secondaryLabelColor
        l.isSelectable = true
        l.preferredMaxLayoutWidth = inner - 16
        let box = NSView(); box.wantsLayer = true
        box.layer?.cornerRadius = 6
        box.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
        l.translatesAutoresizingMaskIntoConstraints = false; box.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(l)
        NSLayoutConstraint.activate([
            l.topAnchor.constraint(equalTo: box.topAnchor, constant: 8), l.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8),
            l.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8), l.widthAnchor.constraint(equalToConstant: inner - 16),
            box.widthAnchor.constraint(equalToConstant: inner),
        ])
        stack.addArrangedSubview(box)
        return self
    }

    @discardableResult
    func heading(_ s: String) -> Self {
        let l = label(s.uppercased(), size: 10.5, weight: .semibold, color: .tertiaryLabelColor)
        stack.addArrangedSubview(l)
        stack.setCustomSpacing(6, after: l)
        if let prev = stack.arrangedSubviews.dropLast().last { stack.setCustomSpacing(16, after: prev) }
        return self
    }

    @discardableResult
    func kv(_ k: String, _ v: String, color: NSColor = .labelColor) -> Self {
        let r = KVRow(k, v, valueColor: color)
        r.translatesAutoresizingMaskIntoConstraints = false
        r.widthAnchor.constraint(equalToConstant: inner).isActive = true
        stack.addArrangedSubview(r)
        stack.setCustomSpacing(4, after: r)
        return self
    }

    @discardableResult
    func bullets(_ items: [String]) -> Self {
        for i in items { text("•  " + i, size: 12) ; stack.setCustomSpacing(5, after: stack.arrangedSubviews.last!) }
        return self
    }

    @discardableResult
    func custom(_ v: NSView, height: CGFloat) -> Self {
        v.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([v.widthAnchor.constraint(equalToConstant: inner), v.heightAnchor.constraint(equalToConstant: height)])
        stack.addArrangedSubview(v)
        return self
    }

    @discardableResult
    func separator() -> Self {
        let s = separatorLine()
        s.widthAnchor.constraint(equalToConstant: inner).isActive = true
        stack.addArrangedSubview(s)
        return self
    }

    var view: NSView { stack }
}
