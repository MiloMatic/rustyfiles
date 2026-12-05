import AppKit

/// Marketplace packages' sections in the details pane (contributes.detailSections): for the
/// selected files, each section a package offers for them, as a card with the section's
/// title, a dropdown of the package's choices (in groups under a heading, as it lists them),
/// a line about the chosen one, and a button that runs the package's program on the files.
/// rustyfiles draws it all; the package only names the choices and runs (PackageActions.run).
///
/// The choice made in a section is kept (UserDefaults, per package and section), so the next
/// files get the same one.
///
/// A section with a `report` program also says what the package finds in the files: the program
/// runs when the card is shown and its JSON lines (marketplace/README.md) become a status line,
/// headings and rows in the card, and may turn the button off when there is nothing to do.
@MainActor
final class PackageSectionsView: FlippedView {
    /// The selected files' names a run made, to select them once the folder is listed again.
    var onDone: (([String]) -> Void)?

    @MainActor private final class Shown {
        let package: InstalledPackage
        let section: PackageManifest.DetailSection
        let card: FlippedView
        let title: NSTextField
        let icon: NSImageView
        let subtitle: NSTextField?
        let popup: NSPopUpButton?
        let detail: NSTextField
        let button: NSButton
        /// the section's `toggle`, beside the button
        var checkbox: NSButton?
        /// The report's status line and the views of its headings, rows and texts.
        let status = NSTextField(wrappingLabelWithString: "")
        var reportViews: [ReportView] = []
        var reportProcess: Process?

        init(package: InstalledPackage, section: PackageManifest.DetailSection, card: FlippedView, title: NSTextField, icon: NSImageView,
             subtitle: NSTextField?, popup: NSPopUpButton?, detail: NSTextField, button: NSButton) {
            self.package = package; self.section = section; self.card = card; self.title = title; self.icon = icon
            self.subtitle = subtitle; self.popup = popup; self.detail = detail; self.button = button
        }
    }

    private enum ReportView {
        case heading(NSTextField)
        case row(NSTextField, NSTextField, HelpIcon?)
        case text(NSTextField)
        /// a thin line between the table and the text under it
        case divider(NSView)
    }

    private var shown: [Shown] = []
    /// The packages' own panels for these files (contributes.panels with place "details"),
    /// under the sections.
    private let panels = PackagePanelHost(place: "details")
    private var urls: [URL] = []
    private var folder: URL?
    /// What the cards were made for, to make them again only when that changes.
    private var madeFor: [String] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        panels.onChange = { [weak self] in self?.relayout() }
        panels.onCreated = { [weak self] made in self?.onDone?(made) }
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
    var isEmpty: Bool { shown.isEmpty && panels.cards.isEmpty }

    /// The sections for `urls` (the selection; none hides them all).
    func show(_ urls: [URL], folder: URL?) {
        self.folder = folder
        let packages = EnabledPackages.all
        let key = urls.map(\.path) + packages.map { "\($0.manifest.id)@\($0.manifest.version)" }
        guard key != madeFor else { return }
        madeFor = key
        self.urls = urls
        shown.forEach { $0.card.removeFromSuperview(); $0.reportProcess?.terminate() }
        shown = []
        let types = PackageActions.contentTypes(urls)
        for p in packages {
            for s in p.manifest.contributes.detailSections ?? [] where PackageActions.takes(types, fileTypes: s.fileTypes, multiple: s.multiple) {
                shown.append(make(p, s, count: urls.count))
            }
        }
        panels.update(for: urls)
        panels.cards.forEach { if $0.superview !== self { addSubview($0) } }
        panels.context(PackageContext.Value(folder: folder, selection: urls), dark: Palette.of(self).dark)
        panels.setVisible(!urls.isEmpty)
        isHidden = isEmpty
        restyle()
        relayout()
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
        if let t = s.toggle {
            let box = NSButton(checkboxWithTitle: t.title, target: self, action: #selector(toggleChanged(_:)))
            box.font = Metrics.textXs
            box.controlSize = .small
            // off until it is ticked once; then as it was last left, for every file
            box.state = UserDefaults.standard.bool(forKey: Self.toggleKey(p, s)) ? .on : .off
            card.addSubview(box)
            shown.checkbox = box
        }
        showDetail(shown)
        if s.report != nil {
            shown.status.font = Metrics.textXsSemibold
            card.addSubview(shown.status)
            startReport(shown)
        } else {
            shown.status.isHidden = true
        }
        return shown
    }

    private static func choiceKey(_ p: InstalledPackage, _ s: PackageManifest.DetailSection) -> String {
        "packageChoice.\(p.manifest.id).\(s.id)"
    }

    private static func toggleKey(_ p: InstalledPackage, _ s: PackageManifest.DetailSection) -> String {
        "packageToggle.\(p.manifest.id).\(s.id)"
    }

    @objc private func toggleChanged(_ sender: NSButton) {
        guard let s = shown.first(where: { $0.checkbox === sender }) else { return }
        UserDefaults.standard.set(sender.state == .on, forKey: Self.toggleKey(s.package, s.section))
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
        relayout()
    }

    // MARK: report

    /// What a report said, kept per file (path, size, date) and package version, so selecting
    /// the file again shows it at once instead of checking it again.
    private static var reports: [String: [[String: Any]]] = [:]

    private func reportKey(_ s: Shown) -> String {
        let files = urls.map { u -> String in
            let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return "\(u.path)|\(v?.fileSize ?? 0)|\(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        }
        return ([s.package.manifest.id, s.package.manifest.version, s.section.id] + files).joined(separator: "\n")
    }

    /// Runs the section's report program on the files (off the main thread; a large mesh takes a
    /// while) and fills the card with its lines. Ended when the card goes away.
    private func startReport(_ s: Shown) {
        guard let report = s.section.report, !urls.isEmpty else { return }
        let key = reportKey(s)
        if let lines = Self.reports[key] { showReport(s, lines); return }
        s.status.stringValue = String(localized: "Checking…")
        s.button.isEnabled = false
        let process = Process()
        process.executableURL = s.package.program(report.program)
        process.arguments = PackageActions.arguments(report.args, urls: urls, folder: folder)
        process.currentDirectoryURL = folder ?? urls[0].deletingLastPathComponent()
        var env = ProcessInfo.processInfo.environment
        env["RF_PACKAGE_DIR"] = s.package.dir.path
        process.environment = env
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        let collected = ReportOutput()
        out.fileHandleForReading.readabilityHandler = { collected.add($0.availableData, error: false) }
        err.fileHandleForReading.readabilityHandler = { collected.add($0.availableData, error: true) }
        process.terminationHandler = { [weak self, weak s] p in
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            collected.add(out.fileHandleForReading.readDataToEndOfFile(), error: false)
            collected.add(err.fileHandleForReading.readDataToEndOfFile(), error: true)
            let ok = p.terminationStatus == 0, stopped = p.terminationReason == .uncaughtSignal
            let lines = collected.lines, error = collected.errorText
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let s, s.reportProcess === p, !stopped else { return }
                    s.reportProcess = nil
                    if ok {
                        Self.reports[key] = lines
                        self.showReport(s, lines)
                    } else {
                        // the button stays on: the run may still work, and says why if not
                        self.showReport(s, [["type": "status", "tone": "error",
                                             "text": error.isEmpty ? String(localized: "Could not be checked.") : error]])
                    }
                }
            }
        }
        s.reportProcess = process
        do {
            try process.run()
        } catch {
            s.reportProcess = nil
            showReport(s, [["type": "status", "tone": "error", "text": error.localizedDescription]])
        }
        relayout()
    }

    private func showReport(_ s: Shown, _ lines: [[String: Any]]) {
        let p = Palette.of(self)
        s.reportViews.forEach { v in
            switch v {
            case .heading(let l), .text(let l): l.removeFromSuperview()
            case .row(let a, let b, let h): a.removeFromSuperview(); b.removeFromSuperview(); h?.removeFromSuperview()
            case .divider(let d): d.removeFromSuperview()
            }
        }
        s.reportViews = []
        s.status.stringValue = ""
        s.button.isEnabled = true
        func tone(_ m: [String: Any]) -> NSColor? {
            switch m["tone"] as? String {
            case "ok": return .systemGreen
            case "warning": return .systemOrange
            case "error": return .systemRed
            default: return nil
            }
        }
        for m in lines {
            let text = m["text"] as? String ?? ""
            switch m["type"] as? String {
            case "status":
                s.status.stringValue = text
                s.status.textColor = tone(m) ?? p.text
            case "heading":
                // the headings stand out from the rows under them: bolder and in the text colour
                let l = NSTextField(labelWithString: text.uppercased())
                l.font = NSFontManager.shared.convert(Metrics.textXsSemibold, toHaveTrait: .boldFontMask)
                l.textColor = p.text
                s.card.addSubview(l)
                s.reportViews.append(.heading(l))
            case "row":
                let a = NSTextField(labelWithString: m["label"] as? String ?? "")
                a.font = Metrics.textXs
                a.textColor = p.textSecondary
                a.lineBreakMode = .byTruncatingTail
                let b = NSTextField(labelWithString: m["value"] as? String ?? "")
                b.font = Metrics.textXs
                b.textColor = tone(m) ?? p.textSecondary
                b.alignment = .right
                if let d = m["detail"] as? String { a.toolTip = d; b.toolTip = d }
                let help = (m["help"] as? String).map(HelpIcon.init(text:))
                help?.contentTintColor = p.textTertiary
                s.card.addSubview(a)
                s.card.addSubview(b)
                help.map(s.card.addSubview)
                s.reportViews.append(.row(a, b, help))
            case "text":
                if let last = s.reportViews.last {
                    switch last {
                    case .heading, .row:
                        let d = NSView()
                        d.wantsLayer = true
                        d.layer?.backgroundColor = p.divider.cgColor
                        s.card.addSubview(d)
                        s.reportViews.append(.divider(d))
                    case .text, .divider: break
                    }
                }
                let l = NSTextField(wrappingLabelWithString: text)
                l.font = Metrics.textXs
                l.textColor = p.textSecondary
                s.card.addSubview(l)
                s.reportViews.append(.text(l))
            case "button":
                if let on = m["enabled"] as? Bool { s.button.isEnabled = on }
            default: break
            }
        }
        s.status.isHidden = s.status.stringValue.isEmpty
        relayout()
    }

    @objc private func run(_ sender: NSButton) {
        guard let s = shown.first(where: { $0.button === sender }), !urls.isEmpty else { return }
        let c = choice(s)
        let name = c.map { "\(s.section.title) · \($0.title)" } ?? s.section.title
        let toggle = s.checkbox?.state == .on ? s.section.toggle?.value : nil
        PackageActions.run(s.package, program: s.section.program, args: s.section.args, name: name, choice: c?.id ?? "", toggle: toggle,
                           urls: urls, folder: folder) { [weak self] made in
            guard let self else { return }
            // a program that changed the selected file itself (Replace file) leaves the same
            // selection, so show() would keep the report of the file as it was: make it again
            // (`made` holds file names; the selection is in one folder)
            let selected = Set(self.urls.map(\.lastPathComponent))
            if made.contains(where: selected.contains) {
                self.madeFor = []
                self.show(self.urls, folder: self.folder)
            }
            self.onDone?(made)
        }
    }

    /// The preview pane lays the cards out (layoutCards) in its own layout, above the scroll
    /// view this sits in, so the change of size has to reach it: every view up to the window.
    private func relayout() {
        var v = superview
        while let s = v { s.needsLayout = true; v = s.superview }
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
            // the status ("23 issues found", "Checking…") on the right of the title when both fit
            var statusBeside = false
            if !s.status.isHidden {
                let font = s.status.font ?? Metrics.textXsSemibold
                let sw = ceil((s.status.stringValue as NSString).size(withAttributes: [.font: font]).width) + 6
                let tw = ceil((s.title.stringValue as NSString).size(withAttributes: [.font: s.title.font ?? font]).width) + 6
                if sw + tw + 12 <= inner - 22 {
                    statusBeside = true
                    s.status.frame = NSRect(x: 12 + inner - sw + 2, y: cy, width: sw, height: 16)
                    s.status.alignment = .right
                    s.title.frame.size.width = inner - 22 - sw - 8
                }
            }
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
            if !s.status.isHidden && !statusBeside {
                s.status.alignment = .left
                s.status.preferredMaxLayoutWidth = inner
                let h = s.status.sizeThatFits(NSSize(width: inner, height: 400)).height
                s.status.frame = NSRect(x: 12, y: cy, width: inner, height: h)
                cy += h + 6
            }
            for v in s.reportViews {
                switch v {
                case .heading(let l):
                    cy += 6
                    l.frame = NSRect(x: 12, y: cy, width: inner, height: 16)
                    cy += 18
                case .row(let a, let b, let help):
                    // measured from the text itself, with room for the field's own margins: the
                    // field's intrinsic width left the last glyph of the values cut off
                    func textWidth(_ f: NSTextField) -> CGFloat {
                        ceil((f.stringValue as NSString).size(withAttributes: [.font: f.font ?? Metrics.textXs]).width) + 6
                    }
                    let vw = min(textWidth(b), inner / 2)
                    var aw = inner - vw - 8
                    if let help {
                        aw = min(textWidth(a), aw - 18)
                        help.frame = NSRect(x: 12 + aw + 3, y: cy + 2, width: 12, height: 12)
                    }
                    a.frame = NSRect(x: 12, y: cy, width: aw, height: 16)
                    b.frame = NSRect(x: 12 + inner - vw, y: cy, width: vw, height: 16)
                    cy += 18
                case .divider(let d):
                    cy += 6
                    d.frame = NSRect(x: 12, y: cy, width: inner, height: 1)
                    cy += 1 + 8
                case .text(let l):
                    l.preferredMaxLayoutWidth = inner
                    let h = l.sizeThatFits(NSSize(width: inner, height: 400)).height
                    l.frame = NSRect(x: 12, y: cy, width: inner, height: h)
                    cy += h + 4
                }
            }
            if !s.reportViews.isEmpty { cy += 6 }
            let bh = s.button.intrinsicContentSize.height
            let bw = max(s.button.intrinsicContentSize.width, 96)
            s.button.frame = NSRect(x: 12 + inner - bw + 6, y: cy, width: bw, height: bh)
            if let box = s.checkbox {
                // in the left column, on the button's line
                let size = box.intrinsicContentSize
                box.frame = NSRect(x: 12, y: cy + (bh - size.height) / 2, width: min(size.width, inner - bw - 8), height: size.height)
            }
            cy += bh + 12
            s.card.frame = NSRect(x: 0, y: y, width: width, height: cy)
            y += cy + 12
        }
        for c in panels.cards {
            let h = c.layoutCard(width: width)
            c.frame = NSRect(x: 0, y: y, width: width, height: h)
            y += h + 12
        }
        return max(y - 12, 0)
    }
}

/// A report program's output, gathered from its pipes' threads.
private final class ReportOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var out = Data()
    private var err = Data()

    func add(_ data: Data, error: Bool) {
        lock.lock(); if error { err.append(data) } else { out.append(data) }; lock.unlock()
    }

    /// Its JSON lines; anything else it printed is left out.
    var lines: [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        return out.split(separator: 0x0A).compactMap { try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] }
    }

    var errorText: String {
        lock.lock(); defer { lock.unlock() }
        let text = String(decoding: err, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.split(separator: "\n").suffix(3).joined(separator: "\n")
    }
}

/// The ? beside a report row (`help`): its text shows as soon as the pointer is on it, as a
/// tooltip would after about a second, which is long for a hint someone is looking for.
@MainActor final class HelpIcon: NSImageView {
    let text: String
    private var tip: NSPanel?

    init(text: String) {
        self.text = text
        super.init(frame: .zero)
        image = Icons.named("circle-question-mark")
        imageScaling = .scaleProportionallyUpOrDown
        setAccessibilityHelp(text)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // only our own: AppKit keeps tooltips as tracking areas too (see BookmarksBar)
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { show() }
    override func mouseExited(with event: NSEvent) { hide() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { hide() }
        super.viewWillMove(toWindow: newWindow)
    }

    private func hide() {
        guard let tip else { return }
        tip.parent?.removeChildWindow(tip)
        tip.orderOut(nil)
        self.tip = nil
    }

    private func show() {
        guard tip == nil, let window else { return }
        let p = Palette.of(self)
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = Metrics.textXs
        label.textColor = p.text
        label.preferredMaxLayoutWidth = 240
        let size = label.sizeThatFits(NSSize(width: 240, height: 1000))
        let pad: CGFloat = 8
        let w = ceil(size.width) + pad * 2, h = ceil(size.height) + pad * 2
        let content = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        content.wantsLayer = true
        content.layer?.backgroundColor = p.cardBg.cgColor
        content.layer?.borderColor = p.border.cgColor
        content.layer?.borderWidth = 1
        content.layer?.cornerRadius = 6
        label.frame = NSRect(x: pad, y: pad, width: ceil(size.width), height: ceil(size.height))
        content.addSubview(label)
        let panel = NSPanel(contentRect: content.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.appearance = window.effectiveAppearance
        panel.contentView = content
        // under the ?, kept on the screen (above it when there is no room below)
        let r = window.convertToScreen(convert(bounds, to: nil))
        var origin = NSPoint(x: r.midX - w / 2, y: r.minY - 6 - h)
        if let vis = window.screen?.visibleFrame {
            origin.x = min(max(origin.x, vis.minX + 4), vis.maxX - w - 4)
            if origin.y < vis.minY + 4 { origin.y = r.maxY + 6 }
        }
        panel.setFrameOrigin(origin)
        window.addChildWindow(panel, ordered: .above)
        tip = panel
    }
}
