import AppKit
import UniformTypeIdentifiers

/// Marketplace packages' right-click actions (contributes.contextActions): rustyfiles draws
/// them in the files' menu and runs the package's program with the selected paths, off the
/// main thread, with a Status Center card for its progress and its errors.
///
/// THE PROGRAM'S SIDE (marketplace/README.md): "{paths}" in its args stands for the selected
/// paths, one argument each, and "{folder}" for the folder shown. It may print JSON lines on
/// stdout: {"type":"progress","done":3,"total":10} moves the card, {"type":"created","path":…}
/// names a file it made, selected once the folder is listed again. It ends with exit code 0, or
/// another one with the reason on stderr.
@MainActor
enum PackageActions {
    struct Offer {
        let package: InstalledPackage
        let action: PackageManifest.ContextAction
    }

    /// The actions of the packages that are on which take every one of `urls`.
    static func offers(for urls: [URL]) -> [Offer] {
        guard !urls.isEmpty else { return [] }
        let types = contentTypes(urls)
        var out: [Offer] = []
        for p in EnabledPackages.all {
            for a in p.manifest.contributes.contextActions ?? [] where takes(types, fileTypes: a.fileTypes, multiple: a.multiple) {
                out.append(Offer(package: p, action: a))
            }
        }
        return out
    }

    static func contentTypes(_ urls: [URL]) -> [UTType?] {
        urls.map { u in (try? u.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? UTType(filenameExtension: u.pathExtension) }
    }

    /// Whether a contribution with these `fileTypes` and `multiple` takes files of `types`.
    static func takes(_ types: [UTType?], fileTypes: [String]?, multiple: Bool?) -> Bool {
        guard !types.isEmpty, types.count == 1 || multiple == true else { return false }
        let wanted = (fileTypes ?? []).compactMap { UTType($0) }
        return wanted.isEmpty || types.allSatisfy { t in t.map { t in wanted.contains { t.conforms(to: $0) } } ?? false }
    }

    /// The packages' part of the files' Quick Actions submenu: their actions one after another,
    /// as Finder lists its own, those that share a `submenu` title together in that submenu.
    static func addSection(to b: MenuBuilder, urls: [URL], folder: URL?, done: @escaping ([String]) -> Void) {
        let offers = offers(for: urls)
        func add(_ o: Offer, to m: MenuBuilder) {
            m.add(o.action.title, Marketplace.icon(o.action.icon)) { run(o, urls: urls, folder: folder, done: done) }
        }
        var shown: Set<String> = []
        for o in offers {
            guard let sub = o.action.submenu else { add(o, to: b); continue }
            let key = o.package.manifest.id + "/" + sub
            guard shown.insert(key).inserted else { continue }
            let mine = offers.filter { $0.package.manifest.id == o.package.manifest.id && $0.action.submenu == sub }
            b.sub(sub, Marketplace.icon(mine[0].action.icon)) { m in mine.forEach { add($0, to: m) } }
        }
    }

    /// `template` with "{paths}" (the files), "{folder}" and "{choice}" put in.
    static func arguments(_ template: [String]?, urls: [URL], folder: URL?, choice: String = "", toggle: String? = nil) -> [String] {
        var args: [String] = []
        for a in template ?? ["{paths}"] {
            switch a {
            case "{paths}": args += urls.map(\.path)
            case "{folder}": args.append((folder ?? urls[0].deletingLastPathComponent()).path)
            case "{choice}": args.append(choice)
            case "{toggle}": if let toggle { args.append(toggle) }
            default: args.append(a)
            }
        }
        return args
    }

    /// Runs the action's program on `urls`; `done` gets the names of the files it made.
    static func run(_ o: Offer, urls: [URL], folder: URL?, done: @escaping ([String]) -> Void) {
        let name = o.action.submenu.map { "\($0) › \(o.action.title)" } ?? o.action.title
        run(o.package, program: o.action.program, args: o.action.args, name: name, urls: urls, folder: folder, done: done)
    }

    /// Runs a package's `program` on `urls` with a Status Center card named `name`. In `args`
    /// "{paths}" is the files, "{folder}" the folder and "{choice}" `choice` (a details-pane
    /// section's chosen option); "{toggle}" is `toggle` (a section's ticked checkbox), left out
    /// when it is nil.
    static func run(_ package: InstalledPackage, program: String, args template: [String]?, name: String, choice: String = "",
                    toggle: String? = nil, urls: [URL], folder: URL?, done: @escaping ([String]) -> Void) {
        let args = arguments(template, urls: urls, folder: folder, choice: choice, toggle: toggle)
        let process = Process()
        process.executableURL = package.program(program)
        process.arguments = args
        process.currentDirectoryURL = folder ?? urls[0].deletingLastPathComponent()
        var env = ProcessInfo.processInfo.environment
        env["RF_PACKAGE_DIR"] = package.dir.path
        process.environment = env
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice

        let title = urls.count == 1 ? "\(name): \(urls[0].lastPathComponent)" : String(localized: "\(name): \(urls.count) items")
        let log = PackageOutput()
        let card = StatusCenter.shared.add(title: title, folder: nil, cancel: { log.stopped = true; process.terminate() })
        out.fileHandleForReading.readabilityHandler = { h in
            let lines = log.takeLines(h.availableData)
            for line in lines {
                guard let msg = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                switch msg["type"] as? String {
                case "progress":
                    let d = (msg["done"] as? NSNumber)?.uint64Value ?? 0, t = (msg["total"] as? NSNumber)?.uint64Value ?? 0
                    DispatchQueue.main.async { card.update(done: d, total: t) }
                case "created":
                    if let p = msg["path"] as? String { log.created(URL(fileURLWithPath: p).lastPathComponent) }
                default: break
                }
            }
        }
        err.fileHandleForReading.readabilityHandler = { h in log.addError(h.availableData) }
        process.terminationHandler = { p in
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            log.addError(err.fileHandleForReading.readDataToEndOfFile())
            let status = p.terminationStatus, reason = p.terminationReason
            let made = log.createdNames, message = log.errorText
            DispatchQueue.main.async {
                if reason == .uncaughtSignal && log.stopped {
                    card.cancelled()
                } else if status == 0 {
                    card.succeed()
                } else {
                    card.fail(message.isEmpty ? String(localized: "\(package.manifest.name) stopped with code \(Int(status)).") : message)
                }
                // the folder is listed again either way: a failed run may have made some files
                done(made)
            }
        }
        do {
            try process.run()
        } catch {
            card.fail(error.localizedDescription)
        }
    }
}

/// What a package's program has said so far, gathered from its pipes' threads.
private final class PackageOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()
    private var errors = Data()
    private var made: [String] = []
    /// Stopped from its card.
    var stopped: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _stopped }
        set { lock.lock(); _stopped = newValue; lock.unlock() }
    }
    private var _stopped = false

    func takeLines(_ data: Data) -> [String] {
        lock.lock(); defer { lock.unlock() }
        pending.append(data)
        var lines: [String] = []
        while let nl = pending.firstIndex(of: 0x0A) {
            lines.append(String(decoding: pending[pending.startIndex..<nl], as: UTF8.self))
            pending.removeSubrange(pending.startIndex...nl)
        }
        return lines
    }

    func addError(_ data: Data) { lock.lock(); errors.append(data); lock.unlock() }
    func created(_ name: String) { lock.lock(); made.append(name); lock.unlock() }
    var createdNames: [String] { lock.lock(); defer { lock.unlock() }; return made }
    /// The last lines of stderr, enough for a card.
    var errorText: String {
        lock.lock(); defer { lock.unlock() }
        let text = String(decoding: errors, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.split(separator: "\n").suffix(3).joined(separator: "\n")
    }
}
