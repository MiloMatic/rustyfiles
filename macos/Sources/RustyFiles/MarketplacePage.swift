import AppKit

/// Settings › Marketplace: the packages the sources offer and the ones installed, each with
/// Install, Update, Turn on/off and Uninstall (as other apps' extension managers).
@MainActor
enum MarketplacePage {
    /// The listings as last read (read when the page is first shown, and by "Look again").
    private static var listed: [PackageListing]?
    private static var reading = false
    private static var busy: String?
    private static var problem: String?

    private static func changed() {
        EnabledPackages.reload()
        if let listed { PackageUpdates.set(PackageUpdates.updates(offered: listed, installed: Marketplace.installed())) }
        NotificationCenter.default.post(name: .rfSettingsChanged, object: nil, userInfo: ["key": "marketplace"])
    }

    private static func read() {
        guard !reading else { return }
        reading = true
        Task.detached(priority: .utility) {
            let result = Result { try Marketplace.list() }
            await MainActor.run {
                reading = false
                switch result {
                case .success(let l): listed = l; problem = nil
                case .failure(let e): problem = e.localizedDescription
                }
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
            // from the local folder that offered it; a remote source would come with its listing
            let result = Result { try Marketplace.install(listing, source: LocalPackageSource(root: listing.location.deletingLastPathComponent())) }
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
        if listed == nil && problem == nil { read() }
        // what the Marketplace is, in general (not about the packages one has), with the buttons
        // for the whole page beside it; the packages follow under a heading of their own, so this
        // is not taken for one of them (no heading of its own: the page's title is Marketplace)
        var rows: [SettingsRow] = [.intro(
            title: "",
            detail: String(localized: "The Marketplace adds packages made by the community and other developers to rustyfiles: right-click actions, cards in the details pane and filters. A package runs programs of its own, never code inside rustyfiles, and can do what you can, so install only packages you trust. Get packages, and learn how to make your own, on GitHub. Put a package's folder or .zip in \((Marketplace.sourceDir.path as NSString).abbreviatingWithTildeInPath), then click Look again."),
            buttons: [
                (String(localized: "GitHub"), { NSWorkspace.shared.open(Marketplace.packagesURL) }),
                (String(localized: "Look again"), { listed = nil; problem = nil; read() }),
                (String(localized: "Open folder"), {
                    try? FileManager.default.createDirectory(at: Marketplace.sourceDir, withIntermediateDirectories: true)
                    // in rustyfiles itself, as a tab beside Settings (Finder only if no window is found)
                    if let front = AppDelegate.shared.frontController {
                        front.openTab(Marketplace.sourceDir, activate: true)
                    } else {
                        NSWorkspace.shared.open(Marketplace.sourceDir)
                    }
                }),
            ])]
        if let problem { rows.append(.card(title: problem, detail: nil, icon: "triangle-alert", control: .none)) }
        if let busy { rows.append(.card(title: busy, detail: nil, icon: "download", control: .none)) }

        rows.append(.section(String(localized: "Packages")))
        let installed = Marketplace.installed()
        let offered = listed ?? []
        if offered.isEmpty && installed.isEmpty && listed != nil {
            rows.append(.card(title: String(localized: "No packages yet"), detail: String(localized: "Put a package folder or .zip in the folder above, then click Look again."), icon: "package", control: .none))
        }
        // the installed ones first, then the ones only offered
        var ids = installed.map(\.manifest.id)
        ids += offered.map(\.manifest.id).filter { !ids.contains($0) }
        for id in ids {
            let have = installed.first { $0.manifest.id == id }
            let offer = offered.first { $0.manifest.id == id }
            guard let m = have?.manifest ?? offer?.manifest else { continue }
            var buttons: [(String, () -> Void)] = []
            if let have {
                if let offer, Addons.newer(offer.manifest.version, than: have.manifest.version) {
                    let changes = offer.manifest.changes(since: have.manifest.version)
                    if !changes.isEmpty {
                        buttons.append((String(localized: "What's new"), { showChanges(offer, changes) }))
                    }
                    buttons.append((String(localized: "Update to \(offer.manifest.version)"), { install(offer) }))
                }
                buttons.append(have.enabled
                    ? (String(localized: "Turn off"), { attempt { try Marketplace.setEnabled(id, false) } })
                    : (String(localized: "Turn on"), { attempt { try Marketplace.setEnabled(id, true) } }))
                buttons.append((String(localized: "Uninstall"), { attempt { try Marketplace.uninstall(id) } }))
            } else if let offer {
                buttons.append((String(localized: "Install"), { install(offer) }))
            }
            let state: String
            if let have {
                state = have.enabled ? String(localized: "Version \(have.manifest.version), on") : String(localized: "Version \(have.manifest.version), off")
            } else {
                state = String(localized: "Version \(m.version), not installed")
            }
            let adds = [
                (m.contributes.contextActions ?? []).isEmpty ? nil : String(localized: "right-click actions"),
                (m.contributes.toolbarFilters ?? []).isEmpty ? nil : String(localized: "a filter in the command bar"),
                (m.contributes.detailSections ?? []).isEmpty ? nil : String(localized: "a section in the details pane"),
            ].compactMap { $0 }
            var detail = state
            if let a = m.author { detail += " · " + a }
            if !adds.isEmpty { detail += " · " + String(localized: "Adds \(adds.joined(separator: ", "))") }
            if let d = m.description { detail += "\n" + d }
            rows.append(.card(title: m.name, detail: detail, icon: Marketplace.icon(m.contributes.contextActions?.first?.icon ?? m.contributes.toolbarFilters?.first?.icon ?? m.contributes.detailSections?.first?.icon ?? "package"), control: .buttons(buttons)))
        }
        return rows
    }
}
