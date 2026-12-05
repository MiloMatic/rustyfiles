import AppKit

/// What a panel card shows under its title: a native panel (PackageView fed by its program) or,
/// for a package from Local packages, a web page (PackageWebPanel.swift).
@MainActor
protocol PackagePanelContent: AnyObject {
    var view: NSView { get }
    /// The height its contents take at `width`, after placing them.
    func layout(width: CGFloat) -> CGFloat
    /// The card came on screen, or went off it.
    func shown()
    func hidden()
    /// Where the panel is (the window's folder and selection).
    func context(_ v: PackageContext.Value, dark: Bool)
    /// The package was turned off or removed.
    func stop()
    /// The height changed, or the card's line under the title did (loading, an error).
    var onChange: (() -> Void)? { get set }
    /// A line for under the title ("Loading…", why it stopped); nil when all is well.
    var problem: String? { get }
    /// Starts it again after it stopped with a problem.
    func restart()
}

/// A native panel: its program (PackagePanelSession) and the controls it lays out (PackageView).
@MainActor
final class NativePanelContent: PackagePanelContent {
    let session: PackagePanelSession
    private let packageView = PackageView()
    var view: NSView { packageView }
    var onChange: (() -> Void)?
    /// Files a run made, to select once the folder is listed again.
    var onCreated: (([String]) -> Void)?
    private(set) var problem: String?
    private var gotView = false
    private var pendingBody: [[String: Any]]?

    init(package: InstalledPackage, panel: PackageManifest.Panel) {
        session = PackagePanelSession(package: package, panel: panel)
        session.onView = { [weak self] body in self?.receive(body) }
        session.onUpdate = { [weak self] id, props in self?.packageView.update(id: id, props: props) }
        session.onEnded = { [weak self] why in
            guard let self, let why else { return }
            self.problem = why
            self.onChange?()
        }
        session.onCreated = { [weak self] names in self?.onCreated?(names) }
        packageView.onEvent = { [weak self] id, kind, value in self?.session.event(id: id, kind: kind, value: value) }
        packageView.onResize = { [weak self] in self?.onChange?() }
    }

    /// Trees that come quickly one after another are drawn once, on the next turn of the run
    /// loop: never more than one layout per frame, however fast the program sends.
    private func receive(_ body: [[String: Any]]) {
        let first = pendingBody == nil
        pendingBody = body
        guard first else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let b = self.pendingBody else { return }
                self.pendingBody = nil
                self.gotView = true
                if self.problem == String(localized: "Loading…") { self.problem = nil }
                self.packageView.set(b)
            }
        }
    }

    func layout(width: CGFloat) -> CGFloat { packageView.layout(width: width) }

    func shown() {
        let was = session.isRunning
        session.shown()
        guard !was, session.isRunning else { return }
        // a program that has not drawn anything after a moment says so, rather than an empty card
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.gotView, self.problem == nil, self.session.isRunning else { return }
                self.problem = String(localized: "Loading…")
                self.onChange?()
            }
        }
    }

    func hidden() { session.hidden() }
    func context(_ v: PackageContext.Value, dark: Bool) { session.context(v, dark: dark) }
    func stop() { session.stop() }

    func restart() {
        problem = nil
        gotView = false
        session.stop()
        shown()
        onChange?()
    }
}

/// A panel in the sidebar or the details pane: the package's icon and the panel's title, a line
/// when it is loading or stopped (with Start again), then its contents. In the sidebar the
/// title folds it away; folded, its program is not running.
@MainActor
final class PackagePanelCard: FlippedView {
    let key: String
    let content: PackagePanelContent
    let foldable: Bool
    var onChange: (() -> Void)?
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let chevron = NSImageView()
    private let problem = NSTextField(wrappingLabelWithString: "")
    private let again = NSButton(title: String(localized: "Start again"), target: nil, action: nil)
    private var visible = false
    var folded: Bool {
        get { UserDefaults.standard.bool(forKey: "packagePanelFolded." + key) }
        set { UserDefaults.standard.set(newValue, forKey: "packagePanelFolded." + key) }
    }

    init(key: String, icon name: String?, title text: String, content: PackagePanelContent, foldable: Bool) {
        self.key = key
        self.content = content
        self.foldable = foldable
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Metrics.radius
        icon.image = Icons.named(Marketplace.icon(name))
        title.stringValue = text
        title.font = Metrics.textXsSemibold
        title.lineBreakMode = .byTruncatingTail
        chevron.isHidden = !foldable
        problem.font = Metrics.textXs
        again.bezelStyle = .push
        again.controlSize = .small
        again.font = Metrics.textXs
        again.target = self
        again.action = #selector(startAgain)
        [icon, title, chevron, problem, again, content.view].forEach(addSubview)
        content.onChange = { [weak self] in self?.onChange?() }
        restyle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// On screen or not: the program runs only while it is (and not folded).
    func setVisible(_ on: Bool) {
        let run = on && !(foldable && folded)
        guard run != visible else { return }
        visible = run
        if run { content.shown() } else { content.hidden() }
    }

    @objc private func startAgain() { content.restart() }

    override func mouseDown(with event: NSEvent) {
        // the title line folds a sidebar panel; only a press that is really on it (an event
        // passed up from a control can carry a point outside the card)
        let pt = convert(event.locationInWindow, from: nil)
        guard foldable, bounds.contains(pt), pt.y < 32 else { return super.mouseDown(with: event) }
        folded.toggle()
        if folded {
            if visible { content.hidden(); visible = false }
        } else {
            // clicked, so it is on screen
            setVisible(true)
        }
        onChange?()
    }

    /// Places everything `width` wide; returns the card's height.
    func layoutCard(width: CGFloat) -> CGFloat {
        let inner = width - 24
        icon.frame = NSRect(x: 12, y: 10, width: 16, height: 16)
        chevron.image = Icons.named(folded ? "chevron-right" : "chevron-down")
        chevron.frame = NSRect(x: width - 12 - 14, y: 11, width: 14, height: 14)
        title.frame = NSRect(x: 34, y: 10, width: inner - 22 - (foldable ? 18 : 0), height: 16)
        var y: CGFloat = 34
        let showBody = !(foldable && folded)
        let text = content.problem
        problem.isHidden = !showBody || text == nil
        let stopped = text != nil && text != String(localized: "Loading…")
        again.isHidden = !showBody || !stopped
        content.view.isHidden = !showBody || stopped
        if showBody {
            if let text {
                problem.stringValue = text
                problem.textColor = stopped ? .systemRed : Palette.of(self).textSecondary
                problem.preferredMaxLayoutWidth = inner
                let h = problem.sizeThatFits(NSSize(width: inner, height: 400)).height
                problem.frame = NSRect(x: 12, y: y, width: inner, height: h)
                y += h + 6
                if stopped {
                    let s = again.fittingSize
                    again.frame = NSRect(x: 12 + inner - s.width, y: y, width: s.width, height: s.height)
                    y += s.height + 6
                }
            }
            if !stopped {
                let h = content.layout(width: inner)
                content.view.frame = NSRect(x: 12, y: y, width: inner, height: h)
                y += h + (h > 0 ? 12 : 0)
            }
        } else {
            y = 36
        }
        return max(y, 36)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    private func restyle() {
        let p = Palette.of(self)
        layer?.backgroundColor = p.hover.cgColor
        title.textColor = p.text
        icon.contentTintColor = p.textSecondary
        chevron.contentTintColor = p.textTertiary
    }
}

/// The panels of one place (a window's sidebar, or a details pane): which packages' panels are
/// shown there, kept across selections so a program is not started again for every click.
@MainActor
final class PackagePanelHost {
    let place: String
    private(set) var cards: [PackagePanelCard] = []
    private var made: [String: PackagePanelCard] = [:]
    private var version: [String: String] = [:]
    var onChange: (() -> Void)?
    var onCreated: (([String]) -> Void)?
    init(place: String) {
        self.place = place
        // a program must end when rustyfiles does, even one that would not on its own
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopAll() }
        }
    }

    /// The cards for the enabled packages, for files `urls` (the details pane passes the
    /// selection; the sidebar shows its panels whatever is selected).
    @discardableResult
    func update(for urls: [URL]?) -> Bool {
        let packages = EnabledPackages.all
        let types = urls.map(PackageActions.contentTypes)
        var want: [String] = []
        var next: [PackagePanelCard] = []
        func takes(_ fileTypes: [String]?, _ multiple: Bool?) -> Bool {
            guard let types else { return true }
            return !types.isEmpty && PackageActions.takes(types, fileTypes: fileTypes, multiple: multiple)
        }
        for p in packages {
            let v = "\(p.manifest.version)|\(p.dir.path)"
            for panel in p.manifest.contributes.panels ?? [] where panel.place == place && takes(panel.fileTypes, panel.multiple) {
                let key = "\(p.manifest.id)/\(panel.id)"
                want.append(key)
                if let c = made[key], version[key] == v { next.append(c); continue }
                made[key]?.content.stop()
                let content = NativePanelContent(package: p, panel: panel)
                content.onCreated = { [weak self] names in self?.onCreated?(names) }
                let c = PackagePanelCard(key: key, icon: panel.icon, title: panel.title, content: content, foldable: place == "sidebar")
                c.onChange = { [weak self] in self?.onChange?() }
                made[key] = c
                version[key] = v
                next.append(c)
            }
            for panel in p.manifest.contributes.webPanels ?? [] where panel.place == place && takes(panel.fileTypes, panel.multiple) {
                let key = "\(p.manifest.id)/web/\(panel.id)"
                want.append(key)
                if let c = made[key], version[key] == v { next.append(c); continue }
                made[key]?.content.stop()
                // only a package from Local packages has one (Marketplace.install)
                let content = WebPanelContent(package: p, panel: panel)
                content.onCreated = { [weak self] names in self?.onCreated?(names) }
                let c = PackagePanelCard(key: key, icon: panel.icon, title: panel.title, content: content, foldable: place == "sidebar")
                c.onChange = { [weak self] in self?.onChange?() }
                made[key] = c
                version[key] = v
                next.append(c)
            }
        }
        // panels of packages turned off or removed end at once; those only not wanted for this
        // selection are hidden, and end after PackagePanelLimits.idleStop if they stay so
        let enabled = Set(packages.map(\.manifest.id))
        for (k, c) in made where !want.contains(k) {
            if !enabled.contains(String(k.split(separator: "/")[0])) {
                c.content.stop()
                c.removeFromSuperview()
                made[k] = nil
            } else {
                c.setVisible(false)
                c.removeFromSuperview()
            }
        }
        let changed = next.map(\.key) != cards.map(\.key)
        cards = next
        return changed
    }

    func context(_ v: PackageContext.Value, dark: Bool) {
        cards.forEach { $0.content.context(v, dark: dark) }
    }

    func setVisible(_ on: Bool) { cards.forEach { $0.setVisible(on) } }

    func stopAll() {
        made.values.forEach { $0.content.stop() }
    }
}
