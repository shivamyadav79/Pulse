import Foundation
import CoreServices
import UniformTypeIdentifiers

// MARK: - Model

enum FileCategory: String, CaseIterable {
    case folders = "Folders", projects = "Projects", documents = "Documents", images = "Images", videos = "Videos",
         audio = "Audio", archives = "Archives", installers = "Installers", apps = "Apps", code = "Code", other = "Other"

    var symbol: String {
        switch self {
        case .folders: return "folder.fill"
        case .projects: return "hammer.fill"
        case .documents: return "doc.text.fill"
        case .images: return "photo.fill"
        case .videos: return "film.fill"
        case .audio: return "waveform"
        case .archives: return "archivebox.fill"
        case .installers: return "shippingbox.fill"
        case .apps: return "app.fill"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .other: return "doc.fill"
        }
    }
}

struct FileItem {
    let url: URL
    let size: Int64
    let lastUsed: Date          // newest of: last opened (Spotlight), modified, added
    let lastOpened: Date?       // Spotlight kMDItemLastUsedDate, if macOS recorded one
    let modified: Date
    let category: FileCategory
    let isDirectory: Bool
    var name: String { url.lastPathComponent }
}

struct NodeModulesDir { let url: URL; let size: Int64; let projectLastUsed: Date }

struct ScanResult {
    var items: [FileItem] = []      // files, packages and project folders (no overlap)
    var folders: [FileItem] = []    // first-level folders inside each root (aggregates; overlap with items)
    var nodeModules: [NodeModulesDir] = []
    var filesSeen = 0
    var date = Date()
}

// MARK: - Scanner

enum Scanner {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    private static let skipRoots: Set<String> = ["Library", "Applications", "Public"]
    private static let skipPackages: Set<String> = ["photoslibrary", "musiclibrary", "tvlibrary", "photolibrary", "aplibrary"]
    private static let projectMarkers = [".git", "package.json", "Package.swift", "pyproject.toml", "requirements.txt",
                                         "go.mod", "Cargo.toml", "pom.xml", "build.gradle", "Gemfile", "composer.json",
                                         "manage.py", "Podfile", ".xcodeproj"]
    private static let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey,
                                                 .fileAllocatedSizeKey, .contentModificationDateKey, .addedToDirectoryDateKey]

    static var roots: [URL] {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: home.path)) ?? []
        return names.filter { !$0.hasPrefix(".") && !skipRoots.contains($0) }.sorted().compactMap {
            let u = home.appendingPathComponent($0)
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: u.path, isDirectory: &isDir) && isDir.boolValue ? u : nil
        }
    }

    /// Paths → "last opened" dates that macOS recorded (Finder, Open dialogs, apps). One Spotlight query.
    static func spotlightLastUsed(in scope: URL) -> [String: Date] {
        var out: [String: Date] = [:]
        guard let q = MDQueryCreate(kCFAllocatorDefault, "kMDItemLastUsedDate == *" as CFString,
                                    [kMDItemPath!, kMDItemLastUsedDate!] as CFArray, nil) else { return out }
        MDQuerySetSearchScope(q, [scope.path] as CFArray, 0)
        guard MDQueryExecute(q, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return out }
        let n = MDQueryGetResultCount(q)
        for i in 0..<n {
            guard let p = MDQueryGetAttributeValueOfResultAtIndex(q, kMDItemPath, i),
                  let d = MDQueryGetAttributeValueOfResultAtIndex(q, kMDItemLastUsedDate, i) else { continue }
            let path = Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String
            let date = Unmanaged<CFDate>.fromOpaque(d).takeUnretainedValue() as Date
            out[path] = date
        }
        MDQueryStop(q)
        return out
    }

    static func category(for url: URL, isDirectory: Bool, isPackage: Bool) -> FileCategory {
        let ext = url.pathExtension.lowercased()
        if isPackage { return ext == "app" ? .apps : .other }
        if isDirectory { return .folders }
        switch ext {
        case "dmg", "pkg", "mpkg", "iso", "exe", "msi", "deb", "rpm", "apk", "ipa", "xip": return .installers
        case "zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst": return .archives
        case "pdf", "doc", "docx", "pages", "xls", "xlsx", "numbers", "csv", "ppt", "pptx", "key", "txt", "rtf", "md", "odt", "epub": return .documents
        case "js", "ts", "tsx", "jsx", "py", "swift", "java", "kt", "go", "rs", "rb", "php", "c", "h", "cpp", "cs", "html", "css",
             "scss", "json", "yml", "yaml", "toml", "sql", "sh", "ipynb", "xml", "lock", "env": return .code
        default: break
        }
        guard let t = UTType(filenameExtension: ext) else { return .other }
        if t.conforms(to: .image) { return .images }
        if t.conforms(to: .movie) || t.conforms(to: .video) { return .videos }
        if t.conforms(to: .audio) { return .audio }
        if t.conforms(to: .archive) { return .archives }
        if t.conforms(to: .sourceCode) || t.conforms(to: .script) { return .code }
        if t.conforms(to: .text) || t.conforms(to: .presentation) || t.conforms(to: .spreadsheet) { return .documents }
        return .other
    }

    private static func isProject(_ url: URL) -> Bool {
        let fm = FileManager.default
        for m in projectMarkers {
            if m.hasPrefix(".") && m != ".git" {
                if let c = try? fm.contentsOfDirectory(atPath: url.path), c.contains(where: { $0.hasSuffix(m) }) { return true }
            } else if fm.fileExists(atPath: url.appendingPathComponent(m).path) { return true }
        }
        return false
    }

    /// Total allocated size and newest modification inside a folder. `node_modules` and `.git` count toward
    /// size but not toward "last used", so a project you haven't touched isn't kept "fresh" by an install.
    static func aggregate(_ dir: URL, collectNodeModules: ((URL, Int64) -> Void)? = nil, counter: ((Int) -> Void)? = nil) -> (size: Int64, newest: Date) {
        var size: Int64 = 0
        var newest = (try? dir.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) else {
            return (0, newest)
        }
        var n = 0
        for case let u as URL in e {
            n += 1
            if n & 4095 == 0 { counter?(4096) }
            let name = u.lastPathComponent
            if name == "node_modules" || name == ".git" {
                let s = dirSize(u)
                size += s
                if name == "node_modules" { collectNodeModules?(u, s) }
                e.skipDescendants()
                continue
            }
            guard let v = try? u.resourceValues(forKeys: Set(keys)) else { continue }
            if v.isSymbolicLink == true { continue }
            size += Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
            if v.isDirectory != true, let m = v.contentModificationDate, m > newest, m <= Date() { newest = m }
        }
        counter?(n & 4095)
        return (size, newest)
    }

    static func dirSize(_ dir: URL) -> Int64 {
        var size: Int64 = 0
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey],
                                                     options: [], errorHandler: { _, _ in true }) else { return 0 }
        for case let u as URL in e {
            let v = try? u.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey])
            size += Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? 0)
        }
        return size
    }

    /// Walks every visible folder in the home folder (except Library and Applications).
    /// Phase 1 lists files quickly; phase 2 measures projects, app bundles and node_modules in parallel
    /// (one worker per physical core), which is where almost all the time goes.
    static func scanHome(progress: @escaping (Int, String) -> Void) -> ScanResult {
        var result = ScanResult()
        let opened = spotlightLastUsed(in: home)
        var folderAgg: [String: (size: Int64, newest: Date)] = [:]
        let now = Date()
        let lock = NSLock()
        var seen = 0
        var lastReported = 0
        func count(_ n: Int, _ where_: String) {      // thread-safe progress, reported every ~2,000 files
            lock.lock(); seen += n
            let report = seen - lastReported >= 2000
            if report { lastReported = seen }
            let value = seen
            lock.unlock()
            if report { progress(value, where_) }
        }

        func addToTopFolder(root: URL, url: URL, size: Int64, used: Date) {
            let rel = url.path.dropFirst(root.path.count + 1)
            guard let slash = rel.firstIndex(of: "/") else { return } // item is itself first-level
            let key = root.path + "/" + rel[..<slash]
            var a = folderAgg[key] ?? (0, .distantPast)
            a.size += size; if used > a.newest { a.newest = used }
            folderAgg[key] = a
        }

        enum Heavy { case project, package, nodeModules }
        struct Pending { let url: URL; let root: URL; let kind: Heavy; let lastOpened: Date?; let added: Date; let mod: Date }
        var pending: [Pending] = []

        // Phase 1: fast walk.
        for root in roots {
            progress(seen, root.lastPathComponent)
            guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                         options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                                         errorHandler: { _, _ in true }) else { continue }
            for case let u as URL in e {
                count(1, root.lastPathComponent)
                guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isSymbolicLink != true else { continue }
                let isDir = v.isDirectory == true, isPkg = v.isPackage == true
                let mod = min(v.contentModificationDate ?? .distantPast, now)
                let added = min(v.addedToDirectoryDate ?? .distantPast, now)
                let lastOpened = opened[u.path]

                if isDir && !isPkg {
                    if u.lastPathComponent == "node_modules" {
                        pending.append(Pending(url: u, root: root, kind: .nodeModules, lastOpened: nil, added: added, mod: mod))
                        e.skipDescendants()
                    } else if isProject(u) {
                        pending.append(Pending(url: u, root: root, kind: .project, lastOpened: lastOpened, added: added, mod: mod))
                        e.skipDescendants()
                    }
                    continue
                }
                if isPkg {
                    if !skipPackages.contains(u.pathExtension.lowercased()) {
                        pending.append(Pending(url: u, root: root, kind: .package, lastOpened: lastOpened, added: added, mod: mod))
                    }
                    continue
                }
                let size = Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
                let used = max(mod, added, lastOpened ?? .distantPast)
                result.items.append(FileItem(url: u, size: size, lastUsed: used, lastOpened: lastOpened, modified: mod,
                                             category: category(for: u, isDirectory: false, isPackage: false), isDirectory: false))
                addToTopFolder(root: root, url: u, size: size, used: used)
            }
        }

        // Phase 2: measure the heavy folders in parallel.
        var measured: [(Pending, Int64, Date, [(URL, Int64)])] = []
        let q = OperationQueue()
        q.maxConcurrentOperationCount = Machine.physicalCores
        q.qualityOfService = .utility
        for p in pending {
            q.addOperation {
                var nms: [(URL, Int64)] = []
                let size: Int64, newest: Date
                if p.kind == .nodeModules {
                    size = dirSize(p.url); newest = p.mod
                    count(1000, p.url.deletingLastPathComponent().lastPathComponent)
                } else {
                    let agg = aggregate(p.url, collectNodeModules: { nms.append(($0, $1)) },
                                        counter: { count($0, p.url.lastPathComponent) })
                    size = agg.size; newest = agg.newest
                }
                lock.lock(); measured.append((p, size, newest, nms)); lock.unlock()
            }
        }
        q.waitUntilAllOperationsAreFinished()

        // Phase 3: merge.
        for (p, size, newest, nms) in measured {
            switch p.kind {
            case .nodeModules:
                result.nodeModules.append(NodeModulesDir(url: p.url, size: size, projectLastUsed: p.mod))
            case .project, .package:
                let used = max(newest, p.lastOpened ?? .distantPast, p.added)
                result.items.append(FileItem(url: p.url, size: size, lastUsed: used, lastOpened: p.lastOpened, modified: newest,
                                             category: p.kind == .project ? .projects : category(for: p.url, isDirectory: true, isPackage: true),
                                             isDirectory: true))
                addToTopFolder(root: p.root, url: p.url, size: size, used: used)
                for (nm, s) in nms { result.nodeModules.append(NodeModulesDir(url: nm, size: s, projectLastUsed: used)) }
            }
        }
        let itemDirs = Set(result.items.filter(\.isDirectory).map(\.url.path))
        for (path, a) in folderAgg where !itemDirs.contains(path) {   // a first-level project/package is already an item
            let u = URL(fileURLWithPath: path)
            let used = max(a.newest, opened[path] ?? .distantPast)
            result.folders.append(FileItem(url: u, size: a.size, lastUsed: used, lastOpened: opened[path], modified: a.newest,
                                           category: .folders, isDirectory: true))
        }
        result.filesSeen = seen
        result.date = Date()
        return result
    }
}

// MARK: - Trash

struct TrashState {
    var items: [FileItem] = []
    var total: Int64 = 0
    var needsFullDiskAccess = false
}

enum Trash {
    static let url = Scanner.home.appendingPathComponent(".Trash")

    static func load() -> TrashState {
        var st = TrashState()
        do {
            let names = try FileManager.default.contentsOfDirectory(atPath: url.path)
            for n in names where n != ".DS_Store" && n != ".localized" {
                let u = url.appendingPathComponent(n)
                let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .addedToDirectoryDateKey, .contentModificationDateKey,
                                                         .totalFileAllocatedSizeKey, .isPackageKey])
                let isDir = v?.isDirectory == true
                let size = isDir ? Scanner.dirSize(u) : Int64(v?.totalFileAllocatedSize ?? 0)
                let added = v?.addedToDirectoryDate ?? v?.contentModificationDate ?? Date()
                st.items.append(FileItem(url: u, size: size, lastUsed: added, lastOpened: nil, modified: v?.contentModificationDate ?? added,
                                         category: Scanner.category(for: u, isDirectory: isDir, isPackage: v?.isPackage == true),
                                         isDirectory: isDir))
                st.total += size
            }
        } catch {
            st.needsFullDiskAccess = true
        }
        st.items.sort { $0.size > $1.size }
        return st
    }

    /// Asks Finder to empty the Trash (works without Full Disk Access; macOS asks once for Automation permission).
    static func emptyViaFinder(completion: @escaping (Bool, String) -> Void) {
        Shell.run("osascript -e 'tell application \"Finder\" to empty trash'") { code, out in
            completion(code == 0, out)
        }
    }
}

// MARK: - Developer junk & caches

struct JunkItem {
    enum Kind { case trashPath, command(String) }
    var title: String
    var detail: String
    var url: URL?
    var size: Int64 = -1          // -1 = not measured yet
    var kind: Kind
    var symbol: String
    var safety: String           // what happens if you remove it
    var group: String
    var upTo = false             // the command frees part of the measured size, not all of it
}

enum Junk {
    static func candidates(nodeModules: [NodeModulesDir]) -> [JunkItem] {
        let h = Scanner.home
        let fm = FileManager.default
        var out: [JunkItem] = []
        func add(_ title: String, _ path: String, _ symbol: String, _ group: String, _ detail: String, _ safety: String, command: String? = nil) {
            let u = h.appendingPathComponent(path)
            guard fm.fileExists(atPath: u.path) else { return }
            // Commands that only remove unused parts (prune, cleanup, delete unavailable) free "up to" the folder size.
            let partial = command.map { $0.contains("prune -af") || $0.contains("cleanup") || $0.contains("delete unavailable") } ?? false
            out.append(JunkItem(title: title, detail: detail, url: u, kind: command.map { .command($0) } ?? .trashPath,
                                symbol: symbol, safety: safety, group: group, upTo: partial))
        }
        // Developer tools (this Mac runs Docker, Node, Python, Xcode and Homebrew)
        add("Docker disk image", "Library/Containers/com.docker.docker/Data/vms/0/data", "shippingbox.fill", "Developer",
            "Images, stopped containers and build cache inside Docker's Linux VM.",
            "Removes unused images, stopped containers and build cache with `docker system prune -a`. Volumes (your databases) are kept. Docker must be running.",
            command: "docker system prune -af && docker builder prune -af")
        add("npm cache", ".npm/_cacache", "cube.box.fill", "Developer", "Downloaded npm packages.",
            "Safe. npm downloads packages again when needed.", command: "npm cache clean --force")
        add("Homebrew cache & old versions", "Library/Caches/Homebrew", "mug.fill", "Developer", "Downloaded bottles and outdated formula versions.",
            "Safe. Runs `brew cleanup -s --prune=all`.", command: "brew cleanup -s --prune=all")
        add("pip cache", "Library/Caches/pip", "chevron.left.forwardslash.chevron.right", "Developer", "Downloaded Python wheels.",
            "Safe. Runs `pip3 cache purge`.", command: "pip3 cache purge || rm -rf ~/Library/Caches/pip")
        add("Yarn cache", "Library/Caches/Yarn", "cube.box.fill", "Developer", "Downloaded Yarn packages.", "Safe. Yarn downloads again when needed.")
        add("pnpm store", "Library/pnpm/store", "cube.box.fill", "Developer", "pnpm content-addressable store.", "Safe. Runs `pnpm store prune`.", command: "pnpm store prune")
        add("Xcode DerivedData", "Library/Developer/Xcode/DerivedData", "hammer.fill", "Developer", "Xcode build products and indexes.",
            "Safe. Xcode rebuilds them on the next build.")
        add("Xcode Archives", "Library/Developer/Xcode/Archives", "archivebox.fill", "Developer", "Archived app builds.",
            "Only remove if you no longer need old builds or their debug symbols.")
        add("iOS DeviceSupport", "Library/Developer/Xcode/iOS DeviceSupport", "iphone", "Developer", "Debug symbols copied from connected iPhones.",
            "Safe. Copied again when you connect a device.")
        add("Simulator caches", "Library/Developer/CoreSimulator/Caches", "iphone.gen3", "Developer", "Simulator dyld and runtime caches.",
            "Safe. Rebuilt when a simulator boots.")
        add("iOS Simulators", "Library/Developer/CoreSimulator/Devices", "iphone.slash", "Developer",
            "All simulator devices. Cleaning removes only the ones for iOS versions that are no longer installed.", "Runs `xcrun simctl delete unavailable`; simulators you can still use are kept.",
            command: "xcrun simctl delete unavailable")
        add("Gradle caches", ".gradle/caches", "cube.fill", "Developer", "Gradle dependency and build caches.", "Safe. Downloaded again when needed.")
        add("CocoaPods cache", "Library/Caches/CocoaPods", "cube.fill", "Developer", "Downloaded pods.", "Safe. Downloaded again when needed.")
        add("~/.cache", ".cache", "tray.full.fill", "Developer", "Caches used by command-line tools (Hugging Face, Puppeteer, pre-commit…).",
            "Usually safe; tools download again. Check the folder first if you use large local AI models.")
        // System & apps
        add("Logs", "Library/Logs", "doc.plaintext.fill", "System", "Diagnostic logs written by apps.", "Safe.")
        add("Mail attachments cache", "Library/Containers/com.apple.mail/Data/Library/Mail Downloads", "envelope.fill", "System",
            "Attachments you opened from Mail.", "Safe; the originals stay in Mail.")
        if let caches = try? fm.contentsOfDirectory(atPath: h.appendingPathComponent("Library/Caches").path) {
            for c in caches where !c.hasPrefix(".") && !["Homebrew", "pip", "Yarn", "CocoaPods"].contains(c) {
                let u = h.appendingPathComponent("Library/Caches").appendingPathComponent(c)
                let pretty = c.components(separatedBy: ".").last.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? c
                out.append(JunkItem(title: "\(pretty) cache", detail: c, url: u, kind: .trashPath, symbol: "internaldrive.fill",
                                    safety: "Safe. Quit the app first; it rebuilds its cache when needed.", group: "App caches"))
            }
        }
        // node_modules in projects that haven't been touched for 30+ days
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        for nm in nodeModules where nm.projectLastUsed < cutoff {
            let project = nm.url.deletingLastPathComponent()
            var j = JunkItem(title: "\(project.lastPathComponent)/node_modules", detail: project.path.replacingOccurrences(of: h.path, with: "~"),
                             url: nm.url, kind: .trashPath, symbol: "folder.badge.minus",
                             safety: "Project untouched since \(Fmt.ago(nm.projectLastUsed)). Run `npm install` to restore.", group: "Old node_modules")
            j.size = nm.size
            out.append(j)
        }
        return out
    }
}

// MARK: - Startup items

struct StartupItem {
    enum Scope: String { case userAgent = "Your login agent", globalAgent = "Agent for all users", daemon = "System daemon" }
    var label: String
    var url: URL
    var program: String
    var scope: Scope
    var runAtLoad: Bool
    var keepAlive: Bool
    var running: Bool
    var disabled: Bool
    var brewService: String?

    var vendor: String {
        let l = label.lowercased()
        if l.hasPrefix("homebrew.mxcl.") || l.hasPrefix("sh.brew.") { return "Homebrew service" }
        if l.contains("google") { return "Google" }
        if l.contains("microsoft") { return "Microsoft" }
        if l.contains("docker") { return "Docker" }
        if l.contains("adobe") { return "Adobe" }
        if l.contains("zoom") { return "Zoom" }
        return label.components(separatedBy: ".").dropFirst().first?.capitalized ?? label
    }
}

enum Startup {
    static func load() -> [StartupItem] {
        let running = runningLabels()
        let disabled = disabledLabels()
        var out: [StartupItem] = []
        let dirs: [(String, StartupItem.Scope)] = [
            (Scanner.home.appendingPathComponent("Library/LaunchAgents").path, .userAgent),
            ("/Library/LaunchAgents", .globalAgent),
            ("/Library/LaunchDaemons", .daemon),
        ]
        for (dir, scope) in dirs {
            for n in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where n.hasSuffix(".plist") {
                let u = URL(fileURLWithPath: dir).appendingPathComponent(n)
                guard let d = NSDictionary(contentsOf: u) as? [String: Any] else { continue }
                let label = d["Label"] as? String ?? n.replacingOccurrences(of: ".plist", with: "")
                let prog = d["Program"] as? String ?? (d["ProgramArguments"] as? [String])?.first ?? ""
                var brew: String?
                if label.hasPrefix("homebrew.mxcl.") { brew = String(label.dropFirst("homebrew.mxcl.".count)) }
                if label.hasPrefix("sh.brew.") { brew = String(label.dropFirst("sh.brew.".count)) }
                out.append(StartupItem(label: label, url: u, program: prog, scope: scope,
                                       runAtLoad: d["RunAtLoad"] as? Bool ?? false,
                                       keepAlive: d["KeepAlive"] != nil && (d["KeepAlive"] as? Bool) != false,
                                       running: running.contains(label), disabled: disabled.contains(label), brewService: brew))
            }
        }
        return out.sorted { ($0.running ? 0 : 1, $0.label) < ($1.running ? 0 : 1, $1.label) }
    }

    private static func runningLabels() -> Set<String> {
        let out = Shell.runSync("/bin/launchctl list")
        var s = Set<String>()
        for line in out.split(separator: "\n").dropFirst() {
            let f = line.split(separator: "\t")
            if f.count == 3, f[0] != "-" { s.insert(String(f[2])) }
        }
        return s
    }

    private static func disabledLabels() -> Set<String> {
        let out = Shell.runSync("/bin/launchctl print-disabled gui/\(getuid())")
        var s = Set<String>()
        for line in out.split(separator: "\n") where line.contains("=> disabled") || line.contains("=> true") {
            if let a = line.firstIndex(of: "\""), let b = line[line.index(after: a)...].firstIndex(of: "\"") {
                s.insert(String(line[line.index(after: a)..<b]))
            }
        }
        return s
    }
}

// MARK: - Shell

enum Shell {
    /// Runs through a login shell so Homebrew, npm, docker and xcrun are on PATH.
    static func run(_ command: String, admin: Bool = false, completion: @escaping (Int32, String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            if admin {
                // macOS shows its own password dialog; Pulse never sees the password.
                let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                p.arguments = ["-e", "do shell script \"\(escaped)\" with administrator privileges"]
            } else {
                p.executableURL = URL(fileURLWithPath: "/bin/zsh")
                p.arguments = ["-lc", command]
            }
            let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
            var code: Int32 = -1
            var output = ""
            if (try? p.run()) != nil {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                code = p.terminationStatus
                output = String(decoding: data, as: UTF8.self)
            } else {
                output = "Could not start the command."
            }
            DispatchQueue.main.async { completion(code, output.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
    }

    static func runSync(_ command: String) -> String {
        let parts = command.split(separator: " ").map(String.init)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: parts[0])
        p.arguments = Array(parts.dropFirst())
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
