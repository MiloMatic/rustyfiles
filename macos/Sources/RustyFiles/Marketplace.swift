import AppKit
import CryptoKit

extension Notification.Name {
    /// A package was installed, removed, updated, turned on or off.
    static let rfMarketplaceChanged = Notification.Name("rustyfiles.marketplaceChanged")
    /// PackageUpdates changed: how many there are, or whether they have been seen.
    static let rfPackageUpdatesChanged = Notification.Name("rustyfiles.packageUpdatesChanged")
}

/// The installed packages a source offers a newer version of: Settings shows how many beside
/// Marketplace ("Marketplace (1)"). Read off the main thread when Settings opens, and again
/// whenever the Marketplace page reads its sources or changes a package.
@MainActor
enum PackageUpdates {
    /// "id@version" of each update offered.
    private static var offered: Set<String> = []
    private static var checking = false
    /// The updates offered when the Marketplace page was last opened. Kept in the defaults so
    /// an update looked at but left alone stops drawing attention, also after a restart, until
    /// a version that was not there then is offered.
    private static let seenKey = "packageUpdatesSeen"

    static var count: Int { offered.count }

    /// Whether an update is offered that the Marketplace page has not been opened on since.
    static var unseen: Bool {
        !offered.isSubset(of: Set(UserDefaults.standard.stringArray(forKey: seenKey) ?? []))
    }

    static func check() {
        guard !checking else { return }
        checking = true
        Task.detached(priority: .utility) {
            let u = updates(offered: Marketplace.list().listings, installed: Marketplace.installed())
            await MainActor.run {
                checking = false
                set(u)
            }
        }
    }

    nonisolated static func updates(offered: [PackageListing], installed: [InstalledPackage]) -> Set<String> {
        Set(installed.compactMap { have in
            offered.first { $0.manifest.id == have.manifest.id && Addons.newer($0.manifest.version, than: have.manifest.version) }
                .map { "\($0.manifest.id)@\($0.manifest.version)" }
        })
    }

    static func set(_ u: Set<String>) {
        guard u != offered else { return }
        offered = u
        NotificationCenter.default.post(name: .rfPackageUpdatesChanged, object: nil)
    }

    /// The Marketplace page is open: the updates it shows have been seen.
    static func markSeen() {
        guard unseen else { return }
        UserDefaults.standard.set(offered.sorted(), forKey: seenKey)
        NotificationCenter.default.post(name: .rfPackageUpdatesChanged, object: nil)
    }
}

/// Marketplace packages (marketplace/README.md): like add-ons, never code loaded into
/// rustyfiles. A package is a package.json that says what it adds (right-click actions,
/// toolbar filters, sections in the details pane) and the programs of its own that do it;
/// rustyfiles draws every menu and control itself and only runs those programs.
///
/// WHERE THEY COME FROM: a `PackageSource`. The community's packages are listed by index.json in
/// the rustyfiles-packages repository on GitHub (`RemotePackageSource`); a folder of the user's
/// own, with one package per subfolder or .zip, is the other source (`LocalPackageSource`), for
/// a package being made or one passed on by hand.
///
/// WHERE THEY GO: marketplace/installed/<id>/<version>/, with state.json beside the versions
/// naming the one in use and whether it is on. As with add-ons, an update is unpacked next to
/// the old version before state.json switches, so a failed update leaves the old one working.
/// RF_MARKETPLACE_DIR names another marketplace folder (for testing).
struct PackageManifest: Codable, Sendable, Equatable {
    let id: String
    let name: String
    let version: String
    let description: String?
    let author: String?
    let minAppVersion: String?
    let contributes: Contributes
    /// What each version changed, so an update can say what it brings before it is installed.
    let changes: [Change]?

    struct Change: Codable, Sendable, Equatable {
        let version: String
        let notes: [String]
    }

    /// The changes of the versions after `installed`, newest first.
    func changes(since installed: String) -> [Change] {
        (changes ?? []).filter { Addons.newer($0.version, than: installed) }
            .sorted { Addons.newer($0.version, than: $1.version) }
    }

    struct Contributes: Codable, Sendable, Equatable {
        var contextActions: [ContextAction]?
        var toolbarFilters: [ToolbarFilter]?
        var detailSections: [DetailSection]?
        var panels: [Panel]?
        var webPanels: [WebPanel]?
    }

    /// A panel the package lays out itself from rustyfiles' controls (marketplace/README.md):
    /// its program keeps running while the panel is shown and sends the panel's contents as a
    /// tree of controls in JSON lines; rustyfiles draws them with AppKit, as its own, so a
    /// package can put any mix of them together without a new rustyfiles (PackagePanels.swift).
    struct Panel: Codable, Sendable, Equatable {
        let id: String
        let title: String
        let icon: String?
        /// "sidebar" (above Settings) or "details" (a card in the details pane)
        let place: String
        /// For "details": as for DetailSection, the files it is shown for; none: all files.
        let fileTypes: [String]?
        let multiple: Bool?
        let program: String
        let args: [String]?
    }

    /// A panel that is a web page of the package's (WKWebView). Only for packages installed
    /// from Local packages: a web view costs a process and memory a native panel does not, so
    /// the packages everyone installs from GitHub use `panels` (Marketplace.install refuses them).
    struct WebPanel: Codable, Sendable, Equatable {
        let id: String
        let title: String
        let icon: String?
        let place: String
        let fileTypes: [String]?
        let multiple: Bool?
        /// The page, a path inside the package.
        let html: String
        /// Its height in points until the page sets one (rustyfiles.setHeight); 200 when none.
        let height: Double?
    }

    /// A command in the right-click menu of files: `program` (a path inside the package) runs
    /// with `args`, where "{paths}" stands for the selected files, one argument each.
    struct ContextAction: Codable, Sendable, Equatable {
        let id: String
        let title: String
        let icon: String?
        /// UTType identifiers; an item matches when it conforms to one ("public.image"). None: all files.
        let fileTypes: [String]?
        /// Whether it is offered for more than one selected item.
        let multiple: Bool?
        /// Actions with the same submenu title are shown together in that submenu (Convert Image ▸).
        let submenu: String?
        let program: String
        let args: [String]?
    }

    /// A dropdown in the command bar, backed by a long-running program that speaks JSON lines.
    struct ToolbarFilter: Codable, Sendable, Equatable {
        let id: String
        let title: String
        let icon: String?
        let program: String
        let args: [String]?
    }

    /// A section in the details pane for the selected files: a dropdown of choices the
    /// package lists (in groups with a heading) and a button that runs `program` with `args`,
    /// where "{choice}" stands for the chosen option's id and "{paths}" for the files.
    struct DetailSection: Codable, Sendable, Equatable {
        let id: String
        let title: String
        let icon: String?
        /// as for ContextAction: UTType identifiers the files must conform to; none: all files
        let fileTypes: [String]?
        let multiple: Bool?
        let choices: [ChoiceGroup]?
        /// The button's title; "Run" when there is none.
        let button: String?
        let program: String
        let args: [String]?
        /// A program run when the card is shown, whose lines fill it (what it found, and whether
        /// the button has anything to do); none: the card has no report.
        let report: Report?
        /// A checkbox beside the button (off at first, then as it was last left for this
        /// section); while it is ticked "{toggle}" in `args` becomes its `value`.
        let toggle: Toggle?
    }

    struct Toggle: Codable, Sendable, Equatable {
        let title: String
        let value: String
    }

    struct Report: Codable, Sendable, Equatable {
        let program: String
        let args: [String]?
    }

    struct ChoiceGroup: Codable, Sendable, Equatable {
        /// The heading above the group's options; none: no heading.
        let title: String?
        let options: [Choice]
    }

    struct Choice: Codable, Sendable, Equatable {
        let id: String
        let title: String
        /// A line under the dropdown while this option is chosen (size, codec, what it is for).
        let detail: String?
    }

    var programs: [String] {
        (contributes.contextActions ?? []).map(\.program) + (contributes.toolbarFilters ?? []).map(\.program)
            + (contributes.detailSections ?? []).map(\.program) + (contributes.panels ?? []).map(\.program)
    }
}

/// A package a source offers: its manifest, where the source keeps it, and the source itself,
/// which installs it.
struct PackageListing: Sendable {
    let manifest: PackageManifest
    let location: URL
    let source: any PackageSource
    /// For a download: the zip's SHA-256 as listed, which the file must have, and its size.
    var sha256: String? = nil
    var size: UInt64? = nil
}

/// Where packages come from. Both calls block: they run off the main thread.
protocol PackageSource: Sendable {
    /// Where the page says a package comes from ("GitHub").
    var name: String { get }
    /// What the source offers (one listing per package; a package that cannot be read is left out).
    func list() throws -> [PackageListing]
    /// Puts the package's files (package.json at the top) into the empty folder `dir`.
    func fetch(_ listing: PackageListing, into dir: URL) throws
}

/// A folder with one package per subfolder (with package.json) or per .zip.
struct LocalPackageSource: PackageSource {
    let root: URL
    var name: String { String(localized: "Local packages") }

    func list() throws -> [PackageListing] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return [] }
        var out: [PackageListing] = []
        for name in try fm.contentsOfDirectory(atPath: root.path).sorted() where !name.hasPrefix(".") {
            let u = root.appendingPathComponent(name)
            if u.pathExtension.lowercased() == "zip" {
                // a zip's manifest is read from a copy unpacked for the moment
                let tmp = fm.temporaryDirectory.appendingPathComponent("rf-pkg-\(UUID().uuidString)", isDirectory: true)
                defer { try? fm.removeItem(at: tmp) }
                guard (try? Marketplace.unzip(u, into: tmp)) != nil, let m = try? Marketplace.manifest(in: Marketplace.packageTop(tmp)) else { continue }
                out.append(PackageListing(manifest: m, location: u, source: self))
            } else if let m = try? Marketplace.manifest(in: u) {
                out.append(PackageListing(manifest: m, location: u, source: self))
            }
        }
        return out
    }

    func fetch(_ listing: PackageListing, into dir: URL) throws {
        let fm = FileManager.default
        if listing.location.pathExtension.lowercased() == "zip" {
            try Marketplace.unpack(listing.location, into: dir)
        } else {
            for name in try fm.contentsOfDirectory(atPath: listing.location.path) {
                try fm.copyItem(at: listing.location.appendingPathComponent(name), to: dir.appendingPathComponent(name))
            }
        }
    }
}

/// The community's packages: index.json in the rustyfiles-packages repository lists each one's
/// package.json and its zip (a GitHub release) with the zip's SHA-256, as addons.json does for
/// add-ons. Only the index is read to list them; a zip is downloaded when the user clicks Install
/// or Update, and one whose SHA-256 is not the listed one is not installed.
struct RemotePackageSource: PackageSource {
    let index: URL
    var name: String { "GitHub" }

    private struct Index: Decodable { let packages: [Entry] }
    private struct Entry: Decodable {
        let manifest: PackageManifest
        let url: String
        let sha256: String
        let size: UInt64?
    }

    func list() throws -> [PackageListing] {
        let entries = try JSONDecoder().decode(Index.self, from: Addons.fetch(index)).packages
        // an entry whose id or version could not be a folder name is left out, as a local one is
        return entries.compactMap { e in
            guard let url = URL(string: e.url), (try? Marketplace.check(e.manifest)) != nil else { return nil }
            return PackageListing(manifest: e.manifest, location: url, source: self, sha256: e.sha256, size: e.size)
        }
    }

    func fetch(_ listing: PackageListing, into dir: URL) throws {
        let data = try Addons.fetch(listing.location, expected: listing.size ?? 0)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard let sha = listing.sha256, digest == sha.lowercased() else {
            throw FileOps.Failure(message: String(localized: "The download of \(listing.manifest.name) is not the one listed (SHA-256 differs); nothing was installed."))
        }
        let zip = FileManager.default.temporaryDirectory.appendingPathComponent("rf-pkg-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: zip) }
        try data.write(to: zip)
        try Marketplace.unpack(zip, into: dir)
    }
}

/// An installed package: its manifest, its folder and whether it is on.
struct InstalledPackage: Sendable {
    let manifest: PackageManifest
    let dir: URL
    let enabled: Bool

    /// A program the manifest names, inside the package's folder.
    func program(_ path: String) -> URL { dir.appendingPathComponent(path) }
}

enum Marketplace {
    private struct State: Codable { let version: String; let enabled: Bool }

    static var root: URL {
        if let dir = ProcessInfo.processInfo.environment["RF_MARKETPLACE_DIR"] { return URL(fileURLWithPath: dir, isDirectory: true) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("rustyfiles", isDirectory: true).appendingPathComponent("marketplace", isDirectory: true)
    }
    static var sourceDir: URL { root.appendingPathComponent("source", isDirectory: true) }
    static var installedDir: URL { root.appendingPathComponent("installed", isDirectory: true) }

    /// Where the community's packages and the guide for making them are; Settings › Marketplace
    /// links to it.
    static let packagesURL = URL(string: "https://github.com/MiloMatic/rustyfiles-packages")!
    /// The list of the community's packages. RF_MARKETPLACE_INDEX names another one (a URL or a
    /// file) for testing, and "none" leaves GitHub out.
    static var indexURL: URL? {
        guard let s = ProcessInfo.processInfo.environment["RF_MARKETPLACE_INDEX"] else {
            return URL(string: "https://raw.githubusercontent.com/MiloMatic/rustyfiles-packages/main/index.json")
        }
        if s == "none" { return nil }
        return s.hasPrefix("http") ? URL(string: s) : URL(fileURLWithPath: s)
    }

    /// The sources packages are listed from: the community's packages on GitHub and the user's
    /// own folder. No package comes with rustyfiles; every package is one the user adds.
    static var sources: [PackageSource] {
        (indexURL.map { [RemotePackageSource(index: $0)] } ?? []) + [LocalPackageSource(root: sourceDir)]
    }

    static var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// Every package the sources offer, the newest version of each id, and why a source could
    /// not be read: GitHub out of reach must not hide the user's own folder. Blocks.
    static func list() -> (listings: [PackageListing], problems: [(title: String, detail: String)]) {
        var best: [String: PackageListing] = [:]
        var problems: [(title: String, detail: String)] = []
        for source in sources {
            do {
                for l in try source.list() where best[l.manifest.id].map({ Addons.newer(l.manifest.version, than: $0.manifest.version) }) ?? true {
                    best[l.manifest.id] = l
                }
            } catch {
                // what happened in plain words, the system's own message under it
                problems.append((String(localized: "The packages on \(source.name) could not be loaded. Check the internet connection, then open this page again."), error.localizedDescription))
            }
        }
        return (best.values.sorted { $0.manifest.name.localizedStandardCompare($1.manifest.name) == .orderedAscending }, problems)
    }

    /// The installed packages, on or off. Blocks briefly (a few small files).
    static func installed() -> [InstalledPackage] {
        let fm = FileManager.default
        let ids = (try? fm.contentsOfDirectory(atPath: installedDir.path)) ?? []
        return ids.sorted().compactMap(installed)
    }

    static func installed(_ id: String) -> InstalledPackage? {
        let dir = installedDir.appendingPathComponent(id, isDirectory: true)
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("state.json")),
            let state = try? JSONDecoder().decode(State.self, from: data)
        else { return nil }
        let pkg = dir.appendingPathComponent(state.version, isDirectory: true)
        guard let m = try? manifest(in: pkg), m.id == id else { return nil }
        return InstalledPackage(manifest: m, dir: pkg, enabled: state.enabled)
    }

    /// Installs `listing` (or updates to it): unpacked beside the version in use, checked, then
    /// made the one in use. An update keeps the package on or off as it was. Blocks.
    static func install(_ listing: PackageListing) throws {
        let m = listing.manifest
        if let min = m.minAppVersion, Addons.newer(min, than: appVersion) {
            throw FileOps.Failure(message: String(localized: "\(m.name) needs rustyfiles \(min) or later."))
        }
        let fm = FileManager.default
        let dir = installedDir.appendingPathComponent(m.id, isDirectory: true)
        let target = dir.appendingPathComponent(m.version, isDirectory: true)
        // unpacked under a name no state.json points at, renamed once it is complete and checked
        let staging = dir.appendingPathComponent(".\(m.version)-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            try listing.source.fetch(listing, into: staging)
            let got = try manifest(in: staging)
            guard got.id == m.id, got.version == m.version else {
                throw FileOps.Failure(message: String(localized: "\(m.name)'s files are not the version listed; nothing was installed."))
            }
            try checkPrograms(got, in: staging)
            // web panels are for the user's own packages only: checked on what was downloaded,
            // which is what would run, not only on what the index says
            if !(listing.source is LocalPackageSource), !(got.contributes.webPanels ?? []).isEmpty {
                throw FileOps.Failure(message: String(localized: "\(m.name) has a web panel. Packages with web panels can only be installed from Local packages, not from \(listing.source.name)."))
            }
        } catch {
            try? fm.removeItem(at: staging)
            // a refused first install leaves no empty folder behind
            if (try? fm.contentsOfDirectory(atPath: dir.path))?.isEmpty == true { try? fm.removeItem(at: dir) }
            throw error
        }
        let enabled = installed(m.id)?.enabled ?? true
        try? fm.removeItem(at: target)
        try fm.moveItem(at: staging, to: target)
        try writeState(m.id, version: m.version, enabled: enabled)
        // older versions go once the new one is in use
        for old in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where old != m.version && old != "state.json" {
            try? fm.removeItem(at: dir.appendingPathComponent(old))
        }
    }

    static func setEnabled(_ id: String, _ on: Bool) throws {
        guard let p = installed(id) else { return }
        try writeState(id, version: p.manifest.version, enabled: on)
    }

    static func uninstall(_ id: String) throws {
        let dir = installedDir.appendingPathComponent(id, isDirectory: true)
        // a stray id ("..") must never reach outside the installed folder
        guard dir.standardizedFileURL.deletingLastPathComponent() == installedDir.standardizedFileURL else { return }
        try FileManager.default.removeItem(at: dir)
    }

    private static func writeState(_ id: String, version: String, enabled: Bool) throws {
        let dir = installedDir.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(State(version: version, enabled: enabled)).write(to: dir.appendingPathComponent("state.json"), options: .atomic)
    }

    // MARK: reading and checking a package

    /// The package.json in `dir`, checked: an id and a version that can be folder names.
    static func manifest(in dir: URL) throws -> PackageManifest {
        let data = try Data(contentsOf: dir.appendingPathComponent("package.json"))
        let m = try JSONDecoder().decode(PackageManifest.self, from: data)
        try check(m)
        return m
    }

    /// An id and a version that can be folder names (they become installed/<id>/<version>).
    static func check(_ m: PackageManifest) throws {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-_")
        for s in [m.id, m.version] where s.isEmpty || s.hasPrefix(".") || s.unicodeScalars.contains(where: { !allowed.contains($0) }) {
            throw FileOps.Failure(message: String(localized: "\(m.name)'s package.json has an id or version that is not allowed: \(s)"))
        }
    }

    /// Every program the manifest names is an executable file inside the package: a path that
    /// leads out of it (absolute, "..", a link) is refused, since rustyfiles would run it.
    static func checkPrograms(_ m: PackageManifest, in dir: URL) throws {
        let base = dir.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        for p in Set(m.programs) {
            let u = dir.appendingPathComponent(p).resolvingSymlinksInPath().standardizedFileURL
            guard !p.hasPrefix("/"), u.path.hasPrefix(base) else {
                throw FileOps.Failure(message: String(localized: "\(m.name) names a program outside its package: \(p)"))
            }
            guard FileManager.default.isExecutableFile(atPath: u.path) else {
                throw FileOps.Failure(message: String(localized: "\(m.name)'s program \(p) is missing or cannot run."))
            }
        }
        for w in m.contributes.webPanels ?? [] {
            let u = dir.appendingPathComponent(w.html).resolvingSymlinksInPath().standardizedFileURL
            guard !w.html.hasPrefix("/"), u.path.hasPrefix(base), FileManager.default.fileExists(atPath: u.path) else {
                throw FileOps.Failure(message: String(localized: "\(m.name)'s web panel \(w.html) is missing or outside its package."))
            }
        }
        for p in (m.contributes.panels ?? []).map(\.place) + (m.contributes.webPanels ?? []).map(\.place) where p != "sidebar" && p != "details" {
            throw FileOps.Failure(message: String(localized: "\(m.name) has a panel with an unknown place: \(p)"))
        }
    }

    /// The folder in an unpacked zip that holds package.json: the top, or the one folder in it.
    static func packageTop(_ dir: URL) throws -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: dir.appendingPathComponent("package.json").path) { return dir }
        let inside = try fm.contentsOfDirectory(atPath: dir.path).filter { !$0.hasPrefix(".") && $0 != "__MACOSX" }
        if inside.count == 1, fm.fileExists(atPath: dir.appendingPathComponent(inside[0]).appendingPathComponent("package.json").path) {
            return dir.appendingPathComponent(inside[0], isDirectory: true)
        }
        throw FileOps.Failure(message: String(localized: "There is no package.json in \(dir.lastPathComponent)."))
    }

    /// Puts a package zip's files (package.json at the top) into the folder `dir`.
    static func unpack(_ zip: URL, into dir: URL) throws {
        let fm = FileManager.default
        let tmp = dir.appendingPathComponent(".unpack", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        try unzip(zip, into: tmp)
        let top = try packageTop(tmp)
        for name in try fm.contentsOfDirectory(atPath: top.path) where !name.hasPrefix(".unpack") {
            try fm.moveItem(at: top.appendingPathComponent(name), to: dir.appendingPathComponent(name))
        }
    }

    /// Unpacks a zip with ditto, as add-ons are.
    static func unzip(_ zip: URL, into dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", zip.path, dir.path]
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw FileOps.Failure(message: String(localized: "\(zip.lastPathComponent) could not be unpacked.")) }
    }
}

/// The installed packages that are on, kept for the menus and the command bar (read again
/// whenever the Marketplace page changes something).
@MainActor
enum EnabledPackages {
    private(set) static var all: [InstalledPackage] = Marketplace.installed().filter(\.enabled)

    static func reload() {
        all = Marketplace.installed().filter(\.enabled)
        NotificationCenter.default.post(name: .rfMarketplaceChanged, object: nil)
    }
}

extension Marketplace {
    /// A package's icon (a Lucide name) when the app has it; only the icons in icons.txt are
    /// bundled, so any other name is drawn as a puzzle piece.
    @MainActor static func icon(_ name: String?) -> String {
        guard let name, Bundle.main.url(forResource: name, withExtension: "svg", subdirectory: "icons") != nil else { return "puzzle" }
        return name
    }
}
