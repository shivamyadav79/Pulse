import AppKit

extension Notification.Name {
    static let pulseScan = Notification.Name("PulseScanChanged")
    static let pulseTrash = Notification.Name("PulseTrashChanged")
}

/// Shared, lazily-loaded data. Everything slow runs on a background queue.
final class AppState {
    static let shared = AppState()
    private let queue = DispatchQueue(label: "pulse.scan", qos: .utility)

    // Home scan
    private(set) var scan: ScanResult?
    private(set) var scanning = false
    private(set) var scanProgress = (count: 0, folder: "")

    // Trash
    private(set) var trash: TrashState?
    private(set) var trashLoading = false

    // Last batch moved to Trash, for ⌘Z
    private(set) var lastTrashed: [(original: URL, trashed: URL)] = []

    func startScan(force: Bool = false) {
        guard !scanning, force || scan == nil else { return }
        scanning = true
        scanProgress = (0, "")
        NotificationCenter.default.post(name: .pulseScan, object: nil)
        queue.async {
            let r = Scanner.scanHome { n, folder in
                // Called from several scanner threads; all state changes happen on the main thread.
                DispatchQueue.main.async {
                    guard n >= self.scanProgress.count else { return }
                    self.scanProgress = (n, folder)
                    NotificationCenter.default.post(name: .pulseScan, object: nil)
                }
            }
            DispatchQueue.main.async {
                self.scan = r
                self.scanning = false
                NotificationCenter.default.post(name: .pulseScan, object: nil)
            }
        }
    }

    func loadTrash() {
        guard !trashLoading else { return }
        trashLoading = true
        queue.async {
            let t = Trash.load()
            DispatchQueue.main.async {
                self.trash = t
                self.trashLoading = false
                NotificationCenter.default.post(name: .pulseTrash, object: nil)
            }
        }
    }

    /// Moves items to the Trash (reversible with ⌘Z / Finder's Put Back).
    func moveToTrash(_ urls: [URL], completion: @escaping (_ moved: Int, _ bytes: Int64, _ failed: [String]) -> Void) {
        let sizes = Dictionary(uniqueKeysWithValues: (scan?.items ?? []).map { ($0.url.path, $0.size) } + (scan?.folders ?? []).map { ($0.url.path, $0.size) })
        DispatchQueue.global(qos: .userInitiated).async {
            var moved: [(URL, URL)] = []
            var failed: [String] = []
            var bytes: Int64 = 0
            // Parents first, so children of a trashed folder are skipped instead of failing.
            for u in urls.sorted(by: { $0.path.count < $1.path.count }) {
                if moved.contains(where: { u.path.hasPrefix($0.0.path + "/") }) { continue }
                guard FileManager.default.fileExists(atPath: u.path) else { continue }
                var out: NSURL?
                do {
                    try FileManager.default.trashItem(at: u, resultingItemURL: &out)
                    moved.append((u, (out as URL?) ?? u))
                    bytes += sizes[u.path] ?? 0
                } catch {
                    failed.append(u.lastPathComponent)
                }
            }
            DispatchQueue.main.async {
                self.lastTrashed = moved.map { (original: $0.0, trashed: $0.1) }
                self.forget(moved.map { $0.0 })
                self.trash = nil
                completion(moved.count, bytes, failed)
            }
        }
    }

    /// Puts the last batch back where it was.
    func undoLastTrash(completion: @escaping (Int) -> Void) {
        let batch = lastTrashed
        lastTrashed = []
        var n = 0
        for (orig, trashed) in batch {
            try? FileManager.default.createDirectory(at: orig.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? FileManager.default.moveItem(at: trashed, to: orig)) != nil { n += 1 }
        }
        if n > 0 { startScan(force: true) }
        completion(n)
    }

    /// Permanently deletes items (only used inside the Trash view, always after confirmation).
    func deletePermanently(_ urls: [URL], completion: @escaping (Int, [String]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var n = 0; var failed: [String] = []
            for u in urls {
                do { try FileManager.default.removeItem(at: u); n += 1 } catch { failed.append(u.lastPathComponent) }
            }
            DispatchQueue.main.async { completion(n, failed) }
        }
    }

    /// Drops removed paths (and anything inside them) from the cached scan.
    private func forget(_ removed: [URL]) {
        guard var s = scan else { return }
        let paths = removed.map(\.path)
        func gone(_ u: URL) -> Bool { paths.contains { u.path == $0 || u.path.hasPrefix($0 + "/") } }
        s.items.removeAll { gone($0.url) }
        s.folders.removeAll { gone($0.url) }
        s.nodeModules.removeAll { gone($0.url) }
        scan = s
        NotificationCenter.default.post(name: .pulseScan, object: nil)
    }
}

// MARK: - Shared file helpers

enum Files {
    private static var iconCache: [String: NSImage] = [:]

    static func icon(for item: FileItem, size: CGFloat = 20) -> NSImage {
        let key: String
        if item.isDirectory { key = item.url.pathExtension.isEmpty ? (item.category == .projects ? "#project" : "#folder") : item.url.path }
        else { key = "." + item.url.pathExtension.lowercased() }
        if let i = iconCache[key] { return i }
        let img: NSImage
        if item.category == .projects { img = Icon.tile("hammer.fill", Palette.indigo, size: size) }
        else if item.isDirectory { img = NSWorkspace.shared.icon(forFile: item.url.path) }
        else if let t = UTType(filenameExtension: item.url.pathExtension) { img = NSWorkspace.shared.icon(for: t) }
        else { img = NSWorkspace.shared.icon(for: .data) }
        img.size = NSSize(width: size, height: size)
        iconCache[key] = img
        return img
    }

    static func shortPath(_ u: URL) -> String {
        u.deletingLastPathComponent().path.replacingOccurrences(of: Scanner.home.path, with: "~")
    }

    static func reveal(_ urls: [URL]) { NSWorkspace.shared.activateFileViewerSelecting(urls) }
}

import UniformTypeIdentifiers
