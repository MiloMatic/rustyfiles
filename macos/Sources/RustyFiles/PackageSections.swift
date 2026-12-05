import AppKit

/// Marketplace packages' sections in the details pane (contributes.detailSections): for the
/// selected files, each section a package offers for them, as a card with the section's
/// title, a dropdown of the package's choices (in groups under a heading, as it lists them),
/// a line about the chosen one, and a button that runs the package's program on the files.
/// rustyfiles draws it all; the package only names the choices and runs (PackageActions.run).
///
/// The choice made in a section is kept (UserDefaults, per package and section), so the next
/// files get the same one.
@MainActor
final class PackageSectionsView: FlippedView {
    /// The selected files' names a run made, to select them once the folder is listed again.
    var onDone: (([String]) -> Void)?

    private struct Shown {
        let package: InstalledPackage
        let section: PackageManifest.DetailSection
        let card: FlippedView
        let title: NSTextField
        let icon: NSImageView
        let subtitle: NSTextField?
        let popup: NSPopUpButton?
        let detail: NSTextField
        let button: NSButton
    }

    private var shown: [Shown] = []
    private var urls: [URL] = []
    private var folder: URL?
    /// What the cards were made for, to make them again only when that changes.
    private var madeFor: [String] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        NotificationCenter.default.addObserver(forName: .rfMarketplaceChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.madeFor = []
                self.show(self.urls, folder: self.folder)
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Whether any section is shown.
    var isEmpty: Bool { shown.isEmpty }

    /// The sections for `urls` (the selection; none hides them all).
    func show(_ urls: [URL], folder: URL?) {
        self.folder = folder
        let packages = EnabledPackages.all
        let key = urls.map(\.path) + packages.map { "\($0.manifest.id)@\($0.manifest.version)" }
        guard key != madeFor else { return }
        madeFor = key
        self.urls = urls
        shown.forEach { $0.card.removeFromSuperview() }
        shown = []
        let types = PackageActions.contentTypes(urls)
        for p in packages {
            for s in p.manifest.contributes.detailSections ?? [] where PackageActions.takes(types, fileTypes: s.fileTypes, multiple: s.multiple) {
                shown.append(make(p, s, count: urls.count))
            }
        }
        isHidden = shown.isEmpty
        restyle()
        superview?.needsLayout = true
    }

    private func make(_ p: InstalledPackage, _ s: PackageManifest.DetailSection, count: Int) -> Shown {
        let card = FlippedView()
        card.wantsLayer = true
        card.layer?.cornerRadius = Metrics.radius
        let icon = NSImageView()
        icon.image = Icons.named(Marketplace.icon(s.icon))
        let title = NSTextField(labelWithString: s.title)
        title.font = Metrics.textXsSemibold
        title.lineBreakMode = .byTruncatingTail
        var subtitle: NSTextField?
        if count > 1 {
            let l = NSTextField(labelWithString: String(localized: "For the \(count) selected items"))
            l.font = Metrics.textXs
            subtitle = l
        }
        var popup: NSPopUpButton?
        let groups = s.choices ?? []
        if !groups.isEmpty {
            let pop = NSPopUpButton(frame: .zero, pullsDown: false)
            pop.controlSize = .regular
            pop.autoenablesItems = false
            let menu = NSMenu()
            for (i, g) in groups.enumerated() {
                if i > 0 { menu.addItem(.separator()) }
                if let heading = g.title { menu.addItem(.sectionHeader(title: heading)) }
                for o in g.options {
                    let item = NSMenuItem(title: o.title, action: nil, keyEquivalent: "")
                    item.representedObject = o.id
                    item.toolTip = o.detail
                    menu.addItem(item)
                }
            }
            pop.menu = menu
            let saved = UserDefaults.standard.string(forKey: Self.choiceKey(p, s))
            let items = menu.items.filter { $0.representedObject is String }
            pop.select(items.first { $0.representedObject as? String == saved } ?? items.first)
            pop.target = self
            pop.action = #selector(choiceChanged(_:))
            popup = pop
        }
        let detail = NSTextField(wrappingLabelWithString: "")
        detail.font = Metrics.textXs
        let button = NSButton(title: s.button ?? String(localized: "Run"), target: self, action: #selector(run(_:)))
        button.bezelStyle = .push
        button.controlSize = .regular
        [icon, title, detail, button].forEach(card.addSubview)
        subtitle.map(card.addSubview)
        popup.map(card.addSubview)
        addSubview(card)
        let shown = Shown(package: p, section: s, card: card, title: title, icon: icon, subtitle: subtitle, popup: popup, detail: detail, button: button)
        showDetail(shown)
        return shown
    }

    private static func choiceKey(_ p: InstalledPackage, _ s: PackageManifest.DetailSection) -> String {
        "packageChoice.\(p.manifest.id).\(s.id)"
    }

    private func choice(_ s: Shown) -> PackageManifest.Choice? {
        guard let id = s.popup?.selectedItem?.representedObject as? String else { return nil }
        return (s.section.choices ?? []).flatMap(\.options).first { $0.id == id }
    }

    private func showDetail(_ s: Shown) {
        let text = choice(s)?.detail ?? ""
        s.detail.stringValue = text
        s.detail.isHidden = text.isEmpty
    }

    @objc private func choiceChanged(_ sender: NSPopUpButton) {
        guard let s = shown.first(where: { $0.popup === sender }) else { return }
        if let id = sender.selectedItem?.representedObject as? String {
            UserDefaults.standard.set(id, forKey: Self.choiceKey(s.package, s.section))
        }
        showDetail(s)
        superview?.needsLayout = true
    }

    @objc private func run(_ sender: NSButton) {
        guard let s = shown.first(where: { $0.button === sender }), !urls.isEmpty else { return }
        let c = choice(s)
        let name = c.map { "\(s.section.title) · \($0.title)" } ?? s.section.title
        PackageActions.run(s.package, program: s.section.program, args: s.section.args, name: name, choice: c?.id ?? "",
                           urls: urls, folder: folder) { [weak self] made in self?.onDone?(made) }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    private func restyle() {
        let p = Palette.of(self)
        for s in shown {
            s.card.layer?.backgroundColor = p.hover.cgColor
            s.title.textColor = p.text
            s.icon.contentTintColor = p.textSecondary
            s.subtitle?.textColor = p.textSecondary
            s.detail.textColor = p.textSecondary
        }
    }

    /// Lays the cards out one under another, `width` wide; returns the height they take.
    func layoutCards(width: CGFloat) -> CGFloat {
        var y: CGFloat = 0
        for s in shown {
            let inner = width - 24
            var cy: CGFloat = 12
            s.icon.frame = NSRect(x: 12, y: cy, width: 16, height: 16)
            s.title.frame = NSRect(x: 34, y: cy, width: inner - 22, height: 16)
            cy += 22
            if let sub = s.subtitle {
                sub.frame = NSRect(x: 12, y: cy, width: inner, height: 16)
                cy += 22
            }
            if let pop = s.popup {
                let h = pop.intrinsicContentSize.height
                pop.frame = NSRect(x: 9, y: cy, width: inner + 6, height: h)
                cy += h + 6
            }
            if !s.detail.isHidden {
                s.detail.preferredMaxLayoutWidth = inner
                let h = s.detail.sizeThatFits(NSSize(width: inner, height: 200)).height
                s.detail.frame = NSRect(x: 12, y: cy, width: inner, height: h)
                cy += h + 8
            }
            let bh = s.button.intrinsicContentSize.height
            let bw = max(s.button.intrinsicContentSize.width, 96)
            s.button.frame = NSRect(x: 12 + inner - bw + 6, y: cy, width: bw, height: bh)
            cy += bh + 12
            s.card.frame = NSRect(x: 0, y: y, width: width, height: cy)
            y += cy + 12
        }
        return max(y - 12, 0)
    }
}
