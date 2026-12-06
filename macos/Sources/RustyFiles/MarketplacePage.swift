import AppKit

/// Settings › Marketplace: the packages the sources offer and the ones installed, each with
/// Install, Update and Uninstall (as other apps' extension managers).
@MainActor
enum MarketplacePage {
    /// The listings as last read: when the page is shown, and when the folder for the user's own
    /// packages changes.
    private static var listed: [PackageListing]?
    private static var reading = false
    private static var busy: String?
    /// What went wrong: an install or a change (`problem`), or a source that could not be read.
    private static var problem: String?
    private static var sourceProblems: [(title: String, detail: String)] = []
    /// Watches the folder for the user's own packages, so a package put there shows up without a button.
    private static var watcher: DispatchSourceFileSystemObject?

    private static func changed() {
        EnabledPackages.reload()
        if let listed { PackageUpdates.set(PackageUpdates.updates(offered: listed, installed: Marketplace.installed())) }
        NotificationCenter.default.post(name: .rfSettingsChanged, object: nil, userInfo: ["key": "marketplace"])
    }

    /// The page is shown: what the sources offer is read again (GitHub's list may have changed
    /// since), and the folder for the user's own packages is watched while the app runs.
    static func shown() {
        read()
        watch()
    }

    private static func watch() {
        guard watcher == nil else { return }
        try? FileManager.default.createDirectory(at: Marketplace.sourceDir, withIntermediateDirectories: true)
        let fd = open(Marketplace.sourceDir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let w = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        w.setEventHandler { MainActor.assumeIsolated { read() } }
        w.setCancelHandler { close(fd) }
        w.resume()
        watcher = w
    }

    private static func read() {
        // a read already under way is not started twice; the next change starts another
        guard !reading else { return }
        reading = true
        Task.detached(priority: .utility) {
            let (listings, problems) = Marketplace.list()
            await MainActor.run {
                reading = false
                listed = listings
                sourceProblems = problems
                changed()
            }
        }
    }

    private static func install(_ listing: PackageListing) {
        let name = listing.manifest.name
        busy = String(localized: "Installing \(name)…")
        changed()
        let card = StatusCenter.shared.add(title: String(localized: "Installing \(name)"), folder: nil, cancel: nil)
        Task.detached(priority: .userInitiated) {
            // from the source that offered it: downloaded from GitHub, or from the user's own folder
            let result = Result { try Marketplace.install(listing) }
            await MainActor.run {
                busy = nil
                switch result {
                case .success: card.succeed(); problem = nil
                case .failure(let e): card.fail(e.localizedDescription); problem = e.localizedDescription
                }
                changed()
            }
        }
    }

    /// Update all: the packages with an update, one after the other, each with its own Status
    /// Center card; one that fails does not stop the others.
    private static func updateAll(_ offers: [PackageListing]) {
        busy = String(localized: "Updating \(offers.count) packages…")
        changed()
        Task.detached(priority: .userInitiated) {
            var failed: [String] = []
            for offer in offers {
                let name = offer.manifest.name
                let card = await MainActor.run { StatusCenter.shared.add(title: String(localized: "Installing \(name)"), folder: nil, cancel: nil) }
                do {
                    try Marketplace.install(offer)
                    await MainActor.run { card.succeed() }
                } catch {
                    failed.append(error.localizedDescription)
                    await MainActor.run { card.fail(error.localizedDescription) }
                }
            }
            let problems = failed
            await MainActor.run {
                busy = nil
                problem = problems.isEmpty ? nil : problems.joined(separator: "\n")
                changed()
            }
        }
    }

    /// What the versions after the installed one changed, with the update itself one click away.
    private static func showChanges(_ offer: PackageListing, _ changes: [PackageManifest.Change]) {
        let alert = NSAlert()
        alert.messageText = String(localized: "What's new in \(offer.manifest.name)")
        alert.informativeText = changes.map { c in
            String(localized: "Version \(c.version)") + "\n" + c.notes.map { "• " + $0 }.joined(separator: "\n")
        }.joined(separator: "\n\n")
        alert.addButton(withTitle: String(localized: "Update to \(offer.manifest.version)"))
        alert.addButton(withTitle: String(localized: "Close"))
        let done: (NSApplication.ModalResponse) -> Void = { if $0 == .alertFirstButtonReturn { install(offer) } }
        if let window = NSApp.keyWindow { alert.beginSheetModal(for: window, completionHandler: done) } else { done(alert.runModal()) }
    }

    private static func attempt(_ work: () throws -> Void) {
        do { try work(); problem = nil } catch { problem = error.localizedDescription }
        changed()
    }

    static func rows() -> [SettingsRow] {
        if listed == nil && !reading { shown() }
        // what the Marketplace is, in general: a panel with the one button for the whole page,
        // what packages add, what to know before installing one, and a link to where packages
        // are made and explained
        var rows: [SettingsRow] = [.intro(
            icon: "store",
            title: String(localized: "Packages made by the community"),
            lead: String(localized: "Packages add right-click actions, cards in the details pane, panels in the sidebar and filters to rustyfiles. They are made by the community and other developers, not by rustyfiles."),
            points: [
                ("shield-check", String(localized: "A package runs programs of its own, never code inside rustyfiles, and can do anything you can. Install only packages you trust.")),
                // GitHub's packages are installed with Install and never land in Local packages,
                // so the text says what that folder is for
                ("download", String(localized: "Packages from GitHub are installed with Install below: there is nothing to download yourself.")),
                ("folder", String(localized: "A package of your own, or one you got from someone: put its folder or .zip in Local packages and it shows up under Available.")),
            ],
            button: (String(localized: "Local packages"), "folder-open", {
                try? FileManager.default.createDirectory(at: Marketplace.sourceDir, withIntermediateDirectories: true)
                // in rustyfiles itself, as a tab beside Settings (Finder only if no window is found)
                if let front = AppDelegate.shared.frontController {
                    front.openTab(Marketplace.sourceDir, activate: true)
                } else {
                    NSWorkspace.shared.open(Marketplace.sourceDir)
                }
            }),
            link: (String(localized: "Read more about the Marketplace on GitHub"), Marketplace.packagesURL))]
        if let problem { rows.append(.card(title: problem, detail: nil, icon: "triangle-alert", control: .none)) }
        for p in sourceProblems { rows.append(.card(title: p.title, detail: p.detail, icon: "triangle-alert", control: .none)) }
        if let busy { rows.append(.card(title: busy, detail: nil, icon: "download", control: .none)) }

        let installed = Marketplace.installed()
        let offered = listed ?? []

        // installed: they stay on the Mac until uninstalled; Update all is there while at least
        // one has an update
        let updates = installed.compactMap { have in
            offered.first { $0.manifest.id == have.manifest.id && Addons.newer($0.manifest.version, than: have.manifest.version) }
        }
        rows.append(.section(String(localized: "Installed"),
                             button: updates.isEmpty ? nil : (String(localized: "Update all"), "refresh-cw", { updateAll(updates) })))
        if installed.isEmpty {
            rows.append(.card(title: String(localized: "No packages installed"), detail: String(localized: "Install one from the available packages below."), icon: "package", control: .none))
        }
        for have in installed {
            let m = have.manifest, id = m.id
            var buttons: [(String, () -> Void)] = []
            // What's new is a text link under the Update button, not a button of its own
            var link: (under: Int, title: String, action: () -> Void)?
            let offer = offered.first { $0.manifest.id == id }
            // the card describes the package with the newest manifest known, so a description or
            // author changed since the installed version shows before the update too
            var about = m
            if let offer, Addons.newer(offer.manifest.version, than: m.version) {
                about = offer.manifest
                let changes = offer.manifest.changes(since: m.version)
                if !changes.isEmpty {
                    link = (buttons.count, String(localized: "What's new"), { showChanges(offer, changes) })
                }
                buttons.append((String(localized: "Update to \(offer.manifest.version)"), { install(offer) }))
            }
            buttons.append((String(localized: "Uninstall"), { attempt { try Marketplace.uninstall(id) } }))
            rows.append(card(m, about: about, buttons: buttons, link: link))
        }

        // available: what the sources offer that is not installed (an uninstalled package is
        // listed here again, to download and install once more)
        rows.append(.section(String(localized: "Available")))
        let available = offered.filter { o in !installed.contains { $0.manifest.id == o.manifest.id } }
        if available.isEmpty {
            let title = listed == nil ? String(localized: "Looking for packages…")
                : offered.isEmpty ? String(localized: "No packages are available") : String(localized: "Every available package is installed")
            rows.append(.card(title: title, detail: nil, icon: listed == nil ? "refresh-cw" : "package", control: .none))
        }
        for offer in available {
            let m = offer.manifest
            // a web panel is only for a package of the user's own (Marketplace.install refuses it
            // from anywhere else), so such a listing says so rather than offer a button that fails
            if !(offer.source is LocalPackageSource), !(m.contributes.webPanels ?? []).isEmpty {
                rows.append(card(m, note: String(localized: "Has a web panel: only from Local packages"), buttons: []))
                continue
            }
            rows.append(card(m, buttons: [(String(localized: "Install"), { install(offer) })]))
        }
        return rows
    }

    /// A package's card: its name and its description, nothing else (the version, the author and
    /// the changes are not part of it: what a new version changes is behind What's new).
    /// `about` gives the name and description (the newest manifest known), `m` the icon. `note`
    /// is a line that says why a package cannot be installed.
    private static func card(_ m: PackageManifest, about: PackageManifest? = nil, note: String? = nil, buttons: [(String, () -> Void)],
                             link: (under: Int, title: String, action: () -> Void)? = nil) -> SettingsRow {
        let about = about ?? m
        let detail = [about.description, note].compactMap { $0 }.joined(separator: "\n")
        return .card(title: about.name, detail: detail.isEmpty ? nil : detail, icon: Marketplace.icon(m.contributes.contextActions?.first?.icon ?? m.contributes.toolbarFilters?.first?.icon ?? m.contributes.detailSections?.first?.icon ?? m.contributes.panels?.first?.icon ?? "package"), control: link.map { .buttonsWithLink(buttons, link: $0) } ?? .buttons(buttons))
    }
}
