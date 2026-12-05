import AppKit

/// What package panels are told about a window: the folder its active pane shows and the items
/// selected there. Kept per window, since a sidebar panel belongs to one window.
@MainActor
enum PackageContext {
    struct Value: Equatable {
        var folder: URL?
        var selection: [URL]
    }

    private static var values: [ObjectIdentifier: Value] = [:]

    static func value(for window: NSWindow?) -> Value {
        window.flatMap { values[ObjectIdentifier($0)] } ?? Value(folder: nil, selection: [])
    }

    /// A list's folder or selection changed (or it took the keyboard): its window's panels follow it.
    static func set(_ v: Value, window: NSWindow?) {
        guard let window else { return }
        let key = ObjectIdentifier(window)
        guard values[key] != v else { return }
        values[key] = v
        NotificationCenter.default.post(name: .rfPackageContextChanged, object: window)
    }
}

extension Notification.Name {
    /// PackageContext changed for the window that is the notification's object.
    static let rfPackageContextChanged = Notification.Name("rustyfiles.packageContextChanged")
}

/// The limits a panel's program must keep to (marketplace/README.md): rustyfiles enforces them,
/// so one package can never make the window slow, however it is written.
enum PackagePanelLimits {
    /// Controls in one panel's tree.
    static let nodes = 300
    /// Bytes in one line the program writes.
    static let messageBytes = 256 * 1024
    /// Selected items the program is told about (and how many there are in all).
    static let selection = 1000
    /// A context change is sent at most this often (seconds): a fast run of selection changes
    /// (holding an arrow key) becomes one message.
    static let contextInterval = 0.1
    /// A panel hidden this long has its program ended (seconds); shown again, it starts again.
    static let idleStop: TimeInterval = 30
    /// A slider marked `live` sends at most this many `input` events a second.
    static let liveRate = 20.0
}

/// One running panel program: started when its panel is shown, ended when the panel has been
/// hidden a while, the package is turned off, or the app quits. It speaks JSON lines:
///   rustyfiles → {"type":"context","folder","selection","count","appearance"}
///   rustyfiles → {"type":"event","id","kind","value"}
///   program → {"type":"view","body":[nodes]} | {"type":"update","id","props"} | task and created lines
/// Reading and writing happen off the main thread; a program that breaks a limit is ended and
/// its panel says why, and one that crashes only takes its own panel down.
@MainActor
final class PackagePanelSession {
    let package: InstalledPackage
    let panel: PackageManifest.Panel
    var key: String { "\(package.manifest.id)/\(panel.id)" }

    /// The program sent a new tree (`body`).
    var onView: (([[String: Any]]) -> Void)?
    /// The program changed one control's properties.
    var onUpdate: ((String, [String: Any]) -> Void)?
    /// The program ended or was ended; the text says why when it was not asked to.
    var onEnded: ((String?) -> Void)?
    /// Files the program made or changed (names), to select once the folder is listed again.
    var onCreated: (([String]) -> Void)?

    private var process: Process?
    private var input: FileHandle?
    private var stopping = false
    private var errorTail = ErrorTail()
    private var lastContext: [String: Any]?
    private var contextPending = false
    private var contextDirty = false
    private var idleTimer: Timer?
    /// The Status Center cards of the program's tasks, by the task's id.
    private var tasks: [String: StatusCenter.Card] = [:]
    var isRunning: Bool { process?.isRunning == true }
    private(set) var startedAt: Date?

    init(package: InstalledPackage, panel: PackageManifest.Panel) {
        self.package = package
        self.panel = panel
    }

    /// The panel is on screen: the program runs (started if it was not).
    func shown() {
        idleTimer?.invalidate()
        idleTimer = nil
        start()
    }

    /// The panel left the screen: its program ends if it stays hidden (PackagePanelLimits.idleStop).
    func hidden() {
        guard isRunning, idleTimer == nil else { return }
        idleTimer = Timer.scheduledTimer(withTimeInterval: PackagePanelLimits.idleStop, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.idleTimer = nil
                // a task under way (a save the user started) is finished first, not cut off
                // because another file was selected meanwhile
                if self.tasks.isEmpty { self.stop() } else { self.hidden() }
            }
        }
    }

    @discardableResult
    func start() -> Bool {
        if isRunning { return true }
        signal(SIGPIPE, SIG_IGN)
        let p = Process()
        p.executableURL = package.program(panel.program)
        p.arguments = panel.args ?? []
        p.currentDirectoryURL = package.dir
        var env = ProcessInfo.processInfo.environment
        env["RF_PACKAGE_DIR"] = package.dir.path
        p.environment = env
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = stderr
        let lines = PanelLineBuffer(limit: PackagePanelLimits.messageBytes)
        stdout.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            let (got, overflow) = lines.take(data)
            let messages = got.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            guard !messages.isEmpty || overflow else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if overflow { return self.fail(String(localized: "The panel sent a message larger than 256 KB.")) }
                    messages.forEach(self.receive)
                }
            }
        }
        let tail = errorTail
        stderr.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            tail.add(data)
            // and on rustyfiles' own stderr, for whoever is writing the package
            FileHandle.standardError.write(data)
        }
        p.terminationHandler = { [weak self] p in
            let status = p.terminationStatus
            let signalled = p.terminationReason == .uncaughtSignal
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.ended(p, status: status, signalled: signalled) } }
        }
        do {
            try p.run()
        } catch {
            onEnded?(error.localizedDescription)
            return false
        }
        process = p
        input = stdin.fileHandleForWriting
        stopping = false
        startedAt = Date()
        // the program learns where it is before anything else
        if let lastContext { send(lastContext) }
        return true
    }

    func stop() {
        idleTimer?.invalidate()
        idleTimer = nil
        guard let process else { return }
        stopping = true
        // closing stdin asks it to end; terminate makes sure
        try? input?.close()
        process.terminate()
        self.process = nil
        input = nil
    }

    private func send(_ message: [String: Any]) {
        guard isRunning, let input, var data = try? JSONSerialization.data(withJSONObject: message) else { return }
        data.append(0x0A)
        // a program that has just ended fails this write (EPIPE), which is not ours to crash on
        do { try input.write(contentsOf: data) } catch {}
    }

    /// Where the panel is: sent at once, then at most every PackagePanelLimits.contextInterval
    /// (only the latest), so a fast run of selection changes is one message, not hundreds.
    func context(_ v: PackageContext.Value, dark: Bool) {
        let sel = v.selection.prefix(PackagePanelLimits.selection).map(\.path)
        var m: [String: Any] = ["type": "context", "selection": Array(sel), "count": v.selection.count,
                                "appearance": dark ? "dark" : "light"]
        if let f = v.folder { m["folder"] = f.path }
        lastContext = m
        contextDirty = true
        flushContext()
    }

    private func flushContext() {
        guard contextDirty, !contextPending, let m = lastContext else { return }
        contextDirty = false
        contextPending = true
        send(m)
        DispatchQueue.main.asyncAfter(deadline: .now() + PackagePanelLimits.contextInterval) { [weak self] in
            MainActor.assumeIsolated {
                self?.contextPending = false
                self?.flushContext()
            }
        }
    }

    /// The user used a control.
    func event(id: String, kind: String, value: Any? = nil) {
        var m: [String: Any] = ["type": "event", "id": id, "kind": kind]
        if let value { m["value"] = value }
        send(m)
    }

    private func receive(_ msg: [String: Any]) {
        switch msg["type"] as? String {
        case "view":
            let body = msg["body"] as? [[String: Any]] ?? []
            if PackageNode.count(body) > PackagePanelLimits.nodes {
                return fail(String(localized: "The panel has more than \(PackagePanelLimits.nodes) controls."))
            }
            onView?(body)
        case "update":
            if let id = msg["id"] as? String, let props = msg["props"] as? [String: Any] { onUpdate?(id, props) }
        case "created":
            if let path = msg["path"] as? String { onCreated?([URL(fileURLWithPath: path).lastPathComponent]) }
        case "task":
            task(msg)
        default:
            break
        }
    }

    /// A task of the program's on a Status Center card:
    ///   {"type":"task","id","title"} starts it, {"type":"task","id","done","total"} moves it,
    ///   {"type":"task","id","end":"ok"|"error","message"} ends it. Stopping the card sends the
    ///   program {"type":"event","id":<task id>,"kind":"cancel"}.
    private func task(_ m: [String: Any]) {
        guard let id = m["id"] as? String else { return }
        if let title = m["title"] as? String, tasks[id] == nil {
            tasks[id] = StatusCenter.shared.add(title: "\(package.manifest.name): \(title)", folder: nil, cancel: { [weak self] in
                MainActor.assumeIsolated { self?.event(id: id, kind: "cancel") }
            })
        }
        guard let card = tasks[id] else { return }
        if let d = (m["done"] as? NSNumber)?.uint64Value, let t = (m["total"] as? NSNumber)?.uint64Value { card.update(done: d, total: t) }
        switch m["end"] as? String {
        case "ok": card.succeed(); tasks[id] = nil
        case "error": card.fail(m["message"] as? String ?? String(localized: "\(package.manifest.name) could not finish.")); tasks[id] = nil
        case "cancelled": card.cancelled(); tasks[id] = nil
        default: break
        }
    }

    private func fail(_ why: String) {
        stop()
        onEnded?(why)
    }

    private func ended(_ p: Process, status: Int32, signalled: Bool) {
        // a program started again since is not the one that ended
        guard process === p || process == nil else { return }
        process = nil
        input = nil
        for card in tasks.values { card.fail(String(localized: "\(package.manifest.name)'s panel stopped.")) }
        tasks = [:]
        // ended because rustyfiles asked (hidden, turned off, a broken limit already reported)
        if stopping { stopping = false; return }
        let text = errorTail.text
        if !text.isEmpty { onEnded?(text); return }
        // a status that is a signal (a crash, or something else ended it) says so, not "code 11"
        onEnded?(signalled ? String(localized: "The panel's program was ended (signal \(Int(status))).")
                           : String(localized: "The panel stopped (code \(Int(status)))."))
    }
}

/// A panel's tree as the program sends it: nodes with a `type`, an optional `id` and `children`.
enum PackageNode {
    static func count(_ nodes: [[String: Any]]) -> Int {
        nodes.reduce(0) { n, node in
            n + 1 + count(node["children"] as? [[String: Any]] ?? []) + (node["items"] as? [[String: Any]] ?? []).count
        }
    }
}

/// Splits a pipe's bytes into lines; a line longer than `limit` is an overflow (the rest of it
/// is dropped), so a program can never make rustyfiles hold an endless line.
private final class PanelLineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()
    private let limit: Int

    init(limit: Int) { self.limit = limit }

    func take(_ data: Data) -> ([Data], Bool) {
        lock.lock(); defer { lock.unlock() }
        pending.append(data)
        var lines: [Data] = []
        while let nl = pending.firstIndex(of: 0x0A) {
            lines.append(pending[pending.startIndex..<nl])
            pending.removeSubrange(pending.startIndex...nl)
        }
        let overflow = pending.count > limit || lines.contains { $0.count > limit }
        if overflow { pending.removeAll() }
        return (overflow ? [] : lines.map { Data($0) }, overflow)
    }
}

/// The last few lines a program wrote on stderr, to say why it stopped.
private final class ErrorTail: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func add(_ d: Data) {
        lock.lock(); defer { lock.unlock() }
        data.append(d)
        if data.count > 8192 { data = data.suffix(4096) }
    }

    var text: String {
        lock.lock(); defer { lock.unlock() }
        let s = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.split(separator: "\n").suffix(3).joined(separator: "\n")
    }
}
