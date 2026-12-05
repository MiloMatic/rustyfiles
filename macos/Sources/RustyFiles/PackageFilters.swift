import AppKit
import UniformTypeIdentifiers

/// Marketplace packages' toolbar filters (contributes.toolbarFilters): a dropdown in the
/// command bar that rustyfiles draws, backed by a program of the package that keeps running
/// and speaks JSON lines on stdin/stdout (marketplace/README.md):
///   host → {"type":"folder","entries":[{"name","ext","uti","isDir"}]}   the folder shown changed
///   package → {"type":"options","options":[{"id","label","count","children"}]}   children: a submenu
///   host → {"type":"select","ids":[…]}
///   package → {"type":"predicate","extensions":[…]}   (empty: no filter)
/// The predicate is declarative so the list is filtered in the Rust core with the name filter,
/// never by asking the package about each file.
enum PackageFilterRules {
    /// Whether a filter's choice stays when the tab goes to another folder. Off: each folder
    /// starts unfiltered (marketplace/README.md says so); turning it on keeps the choice per tab.
    static let keepAcrossFolders = false
}

struct PackageFilterOption: Equatable {
    let id: String
    let label: String
    let count: Int?
    /// Shown as a submenu of this option (Images ▸ All, JPEG, PNG); the option itself is then
    /// only its title, not something to tick.
    let children: [PackageFilterOption]

    init?(_ o: [String: Any]) {
        guard let id = o["id"] as? String else { return nil }
        self.id = id
        label = o["label"] as? String ?? id
        count = (o["count"] as? NSNumber)?.intValue
        children = (o["children"] as? [[String: Any]] ?? []).compactMap(PackageFilterOption.init)
    }
}

/// One running filter program, for one list (each pane has its own, so their folders never mix).
@MainActor
final class PackageFilterSession {
    let package: InstalledPackage
    let filter: PackageManifest.ToolbarFilter
    var key: String { "\(package.manifest.id)/\(filter.id)" }
    private(set) var options: [PackageFilterOption] = []
    /// The extensions the package's last predicate kept ([]: all).
    var onPredicate: (([String]) -> Void)?
    var onOptions: (() -> Void)?
    private var process: Process?
    private var input: FileHandle?
    var isRunning: Bool { process?.isRunning == true }

    init(package: InstalledPackage, filter: PackageManifest.ToolbarFilter) {
        self.package = package
        self.filter = filter
    }

    /// Starts the program (on first use, or again after it ended). False when it can't start.
    @discardableResult
    func start() -> Bool {
        if isRunning { return true }
        PackageFilterSession.ignoreBrokenPipes
        let p = Process()
        p.executableURL = package.program(filter.program)
        p.arguments = filter.args ?? []
        p.currentDirectoryURL = package.dir
        var env = ProcessInfo.processInfo.environment
        env["RF_PACKAGE_DIR"] = package.dir.path
        p.environment = env
        let stdin = Pipe(), stdout = Pipe()
        p.standardInput = stdin
        p.standardOutput = stdout
        // what it says on stderr goes to rustyfiles' own, for whoever is writing a package
        p.standardError = FileHandle.standardError
        let lines = LineBuffer()
        stdout.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            let messages = lines.take(data).compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            guard !messages.isEmpty else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { messages.forEach { self?.receive($0) } } }
        }
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.ended() } }
        }
        do {
            try p.run()
        } catch {
            NSLog("rustyfiles: package filter %@ could not start: %@", key, error.localizedDescription)
            return false
        }
        process = p
        input = stdin.fileHandleForWriting
        return true
    }

    func stop() {
        // closing stdin asks it to end; terminate makes sure
        try? input?.close()
        process?.terminate()
        process = nil
        input = nil
        options = []
    }

    func send(_ message: [String: Any]) {
        guard isRunning, let input, var data = try? JSONSerialization.data(withJSONObject: message) else { return }
        data.append(0x0A)
        // a program that has just ended fails this write (EPIPE), which is not ours to crash on
        do { try input.write(contentsOf: data) } catch { ended() }
    }

    /// The folder shown, as the package is told it: each item's name, extension (lower case,
    /// as the list filters by it), type and whether it is a folder.
    func sendFolder(_ items: [FileItem]) {
        var types: [String: String] = [:]
        let entries: [[String: Any]] = items.map { i in
            let uti: String
            if i.isDir {
                uti = UTType.folder.identifier
            } else if let known = types[i.ext] {
                uti = known
            } else {
                uti = (i.ext.isEmpty ? UTType.data : UTType(filenameExtension: i.ext) ?? .data).identifier
                types[i.ext] = uti
            }
            return ["name": i.name, "ext": i.ext, "uti": uti, "isDir": i.isDir]
        }
        options = []
        send(["type": "folder", "entries": entries])
    }

    func select(_ ids: [String]) { send(["type": "select", "ids": ids]) }

    private func receive(_ msg: [String: Any]) {
        switch msg["type"] as? String {
        case "options":
            let list = msg["options"] as? [[String: Any]] ?? []
            options = list.compactMap(PackageFilterOption.init)
            onOptions?()
        case "predicate":
            onPredicate?((msg["extensions"] as? [String] ?? []).map { $0.lowercased() })
        default:
            break
        }
    }

    private func ended() {
        guard process != nil, !isRunning else { return }
        // it crashed or quit: started again the next time it is needed
        process = nil
        input = nil
        options = []
        onOptions?()
    }

    /// Writing to a program that has ended raises SIGPIPE, which ends rustyfiles unless ignored.
    private static let ignoreBrokenPipes: Void = { signal(SIGPIPE, SIG_IGN) }()
}

/// The package filters of one list: their buttons in its command bar, their programs, and the
/// choice made in each tab (the list is shared by the tabs of its pane).
@MainActor
final class PackageFilterBar {
    private weak var list: FileListController?
    private(set) var sessions: [PackageFilterSession] = []
    /// The tab the list shows now (set by the window before it shows a tab).
    var tab: ObjectIdentifier?
    private struct Choice { var url: URL?; var ids: [String: [String]] = [:]; var extensions: [String: [String]] = [:] }
    private var choices: [ObjectIdentifier: Choice] = [:]
    private var choice: Choice {
        get { choices[tab ?? ObjectIdentifier(self)] ?? Choice() }
        set { choices[tab ?? ObjectIdentifier(self)] = newValue }
    }
    /// A dropdown clicked before its program had sent options: opened when they come.
    private var waiting: (session: PackageFilterSession, button: IconButton, until: Date)?

    init(list: FileListController) {
        self.list = list
        NotificationCenter.default.addObserver(forName: .rfMarketplaceChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sessions.forEach { $0.stop() } }
        }
        reload()
    }

    /// The packages that are on changed: their sessions made again (a package turned off or
    /// uninstalled has its program stopped and its filter dropped).
    func reload() {
        let wanted = EnabledPackages.all.flatMap { p in (p.manifest.contributes.toolbarFilters ?? []).map { (p, $0) } }
        var kept: [PackageFilterSession] = []
        for (p, f) in wanted {
            if let s = sessions.first(where: { $0.key == "\(p.manifest.id)/\(f.id)" && $0.package.dir == p.dir }) {
                kept.append(s)
            } else {
                let s = PackageFilterSession(package: p, filter: f)
                s.onPredicate = { [weak self, weak s] ext in if let s { self?.predicate(ext, from: s) } }
                s.onOptions = { [weak self, weak s] in if let s { self?.optionsCame(s) } }
                kept.append(s)
            }
        }
        for s in sessions where !kept.contains(where: { $0 === s }) { s.stop() }
        sessions = kept
        let keys = Set(kept.map(\.key))
        for (t, var c) in choices {
            c.ids = c.ids.filter { keys.contains($0.key) }
            c.extensions = c.extensions.filter { keys.contains($0.key) }
            choices[t] = c
        }
        apply()
        makeButtons()
    }

    /// Before the list shows `url`: another folder starts unfiltered (unless the rules say to
    /// keep it), and the programs already running are told what is in it.
    func willShow(_ folder: Folder, at url: URL, showHidden: Bool) {
        var c = choice
        if c.url != url {
            if !PackageFilterRules.keepAcrossFolders { c.ids = [:]; c.extensions = [:] }
            c.url = url
            choice = c
        }
        list?.typeFilter = combined(c)
        let running = sessions.filter(\.isRunning)
        if !running.isEmpty {
            let items = folder.allItems(showHidden: showHidden)
            for s in running {
                s.sendFolder(items)
                if let ids = c.ids[s.key], !ids.isEmpty { s.select(ids) }
            }
        }
        updateButtons()
    }

    /// The lists of every filter that has a choice, kept together: an item must pass them all.
    private func combined(_ c: Choice) -> [String] {
        let lists = c.extensions.values.filter { !$0.isEmpty }
        guard var out = lists.first.map(Set.init) else { return [] }
        for l in lists.dropFirst() { out.formIntersection(l) }
        // two filters that have nothing in common keep nothing ("\0" is no extension)
        return out.isEmpty ? ["\0"] : out.sorted()
    }

    private func apply() {
        guard let list else { return }
        let ext = combined(choice)
        if list.typeFilter != ext {
            list.typeFilter = ext
            list.refilter()
        }
        updateButtons()
    }

    private func predicate(_ extensions: [String], from s: PackageFilterSession) {
        var c = choice
        c.extensions[s.key] = (c.ids[s.key] ?? []).isEmpty ? [] : extensions
        choice = c
        apply()
    }

    private func optionsCame(_ s: PackageFilterSession) {
        updateButtons()
        if let w = waiting, w.session === s {
            waiting = nil
            if Date() < w.until, !s.options.isEmpty { open(s, from: w.button) }
        }
    }

    // MARK: the buttons

    private var buttons: [IconButton] = []

    private func makeButtons() {
        guard let bar = list?.commandBar else { return }
        buttons = sessions.map { s in
            let b = IconButton(icon: Marketplace.icon(s.filter.icon ?? "funnel"), size: NSSize(width: 0, height: 32), tooltip: s.filter.title)
            b.label = s.filter.title
            b.chevron = true
            b.action = { [weak self, weak s] btn in if let s { self?.clicked(s, btn) } }
            return b
        }
        bar.packageFilters = buttons
        updateButtons()
    }

    /// A button with a choice is shown on, with how many are chosen.
    private func updateButtons() {
        let c = choice
        for (s, b) in zip(sessions, buttons) {
            let n = c.ids[s.key]?.count ?? 0
            b.isOn = n > 0
            let label = n > 0 ? "\(s.filter.title) (\(n))" : s.filter.title
            if b.label != label { b.label = label; list?.commandBar.needsLayout = true }
        }
    }

    private func clicked(_ s: PackageFilterSession, _ button: IconButton) {
        guard let list, let folder = list.folder else { return }
        if !s.isRunning || s.options.isEmpty {
            guard s.start() else {
                StatusCenter.shared.failed(title: s.filter.title, message: String(localized: "\(s.package.manifest.name)'s filter could not start."))
                return
            }
            s.sendFolder(folder.allItems(showHidden: list.showHidden))
            if let ids = choice.ids[s.key], !ids.isEmpty { s.select(ids) }
            // its options come back in a moment: the menu opens then
            waiting = (s, button, Date().addingTimeInterval(2))
            return
        }
        open(s, from: button)
    }

    private func open(_ s: PackageFilterSession, from button: IconButton) {
        let chosen = Set(choice.ids[s.key] ?? [])
        let b = MenuBuilder()
        func add(_ o: PackageFilterOption, to m: MenuBuilder) {
            let title = o.count.map { "\(o.label)  (\($0))" } ?? o.label
            guard o.children.isEmpty else {
                // a submenu with something ticked in it gets a mark too, so a choice is never hidden
                let item = m.sub(title) { sub in o.children.forEach { add($0, to: sub) } }
                item.state = o.children.contains { chosen.contains($0.id) } ? .mixed : .off
                return
            }
            m.add(title, checked: chosen.contains(o.id)) { [weak self] in
                var ids = chosen
                if ids.contains(o.id) { ids.remove(o.id) } else { ids.insert(o.id) }
                self?.choose(Array(ids).sorted(), in: s)
            }
        }
        s.options.forEach { add($0, to: b) }
        if s.options.isEmpty { b.add(String(localized: "Nothing to filter here"), enabled: false) {} }
        b.separator()
        b.add(String(localized: "Clear"), "x", enabled: !chosen.isEmpty) { [weak self] in self?.choose([], in: s) }
        button.pop(b.done())
    }

    func choose(_ ids: [String], in s: PackageFilterSession) {
        var c = choice
        c.ids[s.key] = ids
        if ids.isEmpty { c.extensions[s.key] = [] }
        choice = c
        s.select(ids)
        apply()
    }
}

/// Lines from a pipe, put together across reads.
private final class LineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()

    func take(_ data: Data) -> [String] {
        lock.lock(); defer { lock.unlock() }
        pending.append(data)
        var lines: [String] = []
        while let nl = pending.firstIndex(of: 0x0A) {
            lines.append(String(decoding: pending[pending.startIndex..<nl], as: UTF8.self))
            pending.removeSubrange(pending.startIndex...nl)
        }
        return lines
    }
}
