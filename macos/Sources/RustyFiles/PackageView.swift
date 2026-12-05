import AppKit
import ImageIO

/// A package panel's contents (marketplace/README.md, "panels"): the tree of controls the
/// package's program sends, drawn with AppKit so it looks and behaves as the rest of rustyfiles.
/// A control keeps its view while the tree changes (matched by `id`, else by its place in the
/// tree), so a slider being dragged or a field being typed in is never interrupted, and its
/// value is kept here: it moves at once, without waiting for the program.
///
/// Layout is done in frames, top to bottom: `layout(width:)` places everything and returns the
/// height. Nothing here reads files or waits on the program; pictures are made off the main thread.
@MainActor
final class PackageView: FlippedView {
    /// A control was used: its id, what happened ("click", "change", "input", "submit") and the value.
    var onEvent: ((String, String, Any?) -> Void)?
    /// The height changed (a picture arrived, the program sent a new tree).
    var onResize: (() -> Void)?

    private var body: [[String: Any]] = []
    private var entries: [String: Entry] = [:]
    /// The tree as laid out: keys of entries, and containers.
    private var tree: [Laid] = []

    private final class Entry {
        let type: String
        let view: NSView
        var node: [String: Any]
        /// While the user drags a slider or types in a field, the program's value waits.
        var editing = false
        var lastLive: Date = .distantPast
        var liveTimer: Timer?
        init(type: String, view: NSView, node: [String: Any]) { self.type = type; self.view = view; self.node = node }
    }

    private indirect enum Laid {
        case leaf(String)
        case column([Laid], spacing: CGFloat)
        case row([Laid], spacing: CGFloat)
        case spacer(CGFloat, flex: Bool)
    }

    // MARK: the tree

    func set(_ body: [[String: Any]]) {
        self.body = body
        var used: Set<String> = []
        tree = body.enumerated().map { build($1, path: "\($0)", used: &used) }
        for (k, e) in entries where !used.contains(k) {
            e.liveTimer?.invalidate()
            e.view.removeFromSuperview()
            entries[k] = nil
        }
        onResize?()
    }

    /// One control's properties changed (`update` from the program).
    func update(id: String, props: [String: Any]) {
        // entries are kept by "id:" + the program's id (see build)
        guard let e = entries["id:" + id] else { return }
        for (k, v) in props { e.node[k] = v }
        apply(e)
        onResize?()
    }

    private func build(_ n: [String: Any], path: String, used: inout Set<String>) -> Laid {
        let type = n["type"] as? String ?? "text"
        let kids = n["children"] as? [[String: Any]] ?? []
        let spacing = CGFloat((n["spacing"] as? NSNumber)?.doubleValue ?? 8)
        switch type {
        case "column":
            return .column(kids.enumerated().map { build($1, path: "\(path).\($0)", used: &used) }, spacing: spacing)
        case "row":
            return .row(kids.enumerated().map { build($1, path: "\(path).\($0)", used: &used) }, spacing: spacing)
        case "spacer":
            let size = (n["size"] as? NSNumber).map { CGFloat($0.doubleValue) }
            return .spacer(size ?? 8, flex: size == nil)
        default:
            let key = (n["id"] as? String).map { "id:" + $0 } ?? "path:" + path
            used.insert(key)
            let e: Entry
            if let old = entries[key], old.type == type {
                e = old
                // the user's value wins while they are at the control
                var node = n
                if e.editing { node["value"] = old.node["value"] }
                e.node = node
            } else {
                entries[key]?.view.removeFromSuperview()
                e = Entry(type: type, view: make(type), node: n)
                entries[key] = e
                addSubview(e.view)
            }
            apply(e)
            return .leaf(key)
        }
    }

    private func make(_ type: String) -> NSView {
        switch type {
        case "button":
            let b = NSButton(title: "", target: self, action: #selector(clicked(_:)))
            b.bezelStyle = .push
            b.controlSize = .regular
            return b
        case "slider": return PanelSlider(target: self)
        case "stepper": return PanelStepper(target: self)
        case "textField":
            let f = NSTextField()
            f.font = Metrics.textXs
            f.target = self
            f.action = #selector(submitted(_:))
            f.delegate = self
            return f
        case "checkbox":
            let b = NSButton(checkboxWithTitle: "", target: self, action: #selector(checked(_:)))
            b.font = Metrics.textXs
            return b
        case "dropdown":
            let p = NSPopUpButton(frame: .zero, pullsDown: false)
            p.autoenablesItems = false
            p.target = self
            p.action = #selector(picked(_:))
            return p
        case "segmented":
            let s = NSSegmentedControl()
            s.segmentStyle = .rounded
            s.trackingMode = .selectOne
            s.target = self
            s.action = #selector(segmented(_:))
            return s
        case "progress":
            let p = NSProgressIndicator()
            p.style = .bar
            p.controlSize = .small
            return p
        case "image":
            let i = NSImageView()
            i.imageScaling = .scaleProportionallyUpOrDown
            i.imageAlignment = .alignLeft
            return i
        case "keyValue": return PanelKeyValue()
        case "list": return PanelList(owner: self)
        case "divider":
            let d = NSView()
            d.wantsLayer = true
            return d
        default:
            let l = NSTextField(wrappingLabelWithString: "")
            l.isSelectable = true
            return l
        }
    }

    private func string(_ e: Entry, _ k: String) -> String? { e.node[k] as? String }
    private func number(_ e: Entry, _ k: String) -> Double? { (e.node[k] as? NSNumber)?.doubleValue }
    private func enabled(_ e: Entry) -> Bool { e.node["enabled"] as? Bool ?? true }

    private func tone(_ s: String?, _ p: Palette) -> NSColor? {
        switch s {
        case "ok": return .systemGreen
        case "warning": return .systemOrange
        case "error": return .systemRed
        case "accent": return p.accent
        default: return nil
        }
    }

    /// Puts the node's properties on its view.
    private func apply(_ e: Entry) {
        let p = Palette.of(self)
        e.view.toolTip = string(e, "tooltip")
        switch (e.type, e.view) {
        case ("button", let b as NSButton):
            b.title = string(e, "title") ?? ""
            b.isEnabled = enabled(e)
            b.bezelColor = string(e, "style") == "primary" ? p.accent : nil
        case ("slider", let s as PanelSlider):
            s.set(label: string(e, "label"), min: number(e, "min") ?? 0, max: number(e, "max") ?? 1, step: number(e, "step"),
                  value: number(e, "value") ?? 0, format: string(e, "format"), enabled: enabled(e), palette: p)
        case ("stepper", let s as PanelStepper):
            s.set(label: string(e, "label"), min: number(e, "min") ?? 0, max: number(e, "max") ?? 100, step: number(e, "step") ?? 1,
                  value: number(e, "value") ?? 0, format: string(e, "format"), enabled: enabled(e), palette: p)
        case ("textField", let f as NSTextField):
            if !e.editing { f.stringValue = string(e, "value") ?? "" }
            f.placeholderString = string(e, "placeholder")
            f.isEnabled = enabled(e)
        case ("checkbox", let b as NSButton):
            b.title = string(e, "title") ?? ""
            b.state = e.node["value"] as? Bool == true ? .on : .off
            b.isEnabled = enabled(e)
        case ("dropdown", let pop as NSPopUpButton):
            let menu = NSMenu()
            let groups = e.node["groups"] as? [[String: Any]] ?? [["options": e.node["options"] as? [[String: Any]] ?? []]]
            for (i, g) in groups.enumerated() {
                if i > 0 { menu.addItem(.separator()) }
                if let h = g["title"] as? String { menu.addItem(.sectionHeader(title: h)) }
                for o in g["options"] as? [[String: Any]] ?? [] {
                    let item = NSMenuItem(title: o["title"] as? String ?? "", action: nil, keyEquivalent: "")
                    item.representedObject = o["id"] as? String
                    menu.addItem(item)
                }
            }
            pop.menu = menu
            let v = string(e, "value")
            pop.select(menu.items.first { $0.representedObject as? String == v } ?? menu.items.first { $0.representedObject != nil })
            pop.isEnabled = enabled(e)
        case ("segmented", let s as NSSegmentedControl):
            let opts = e.node["options"] as? [[String: Any]] ?? []
            s.segmentCount = opts.count
            for (i, o) in opts.enumerated() {
                s.setLabel(o["title"] as? String ?? "", forSegment: i)
                s.setWidth(0, forSegment: i)
            }
            let v = string(e, "value")
            s.selectedSegment = opts.firstIndex { $0["id"] as? String == v } ?? -1
            s.isEnabled = enabled(e)
        case ("progress", let pr as NSProgressIndicator):
            if let v = number(e, "value") {
                pr.isIndeterminate = false
                pr.minValue = 0; pr.maxValue = 1
                pr.doubleValue = min(max(v, 0), 1)
                pr.stopAnimation(nil)
            } else {
                pr.isIndeterminate = true
                pr.startAnimation(nil)
            }
        case ("image", let i as NSImageView):
            if let icon = string(e, "icon") {
                i.image = Icons.named(Marketplace.icon(icon))
                i.contentTintColor = tone(string(e, "tone"), p) ?? p.textSecondary
            } else if let path = string(e, "path") {
                picture(i, path: path)
            }
        case ("keyValue", let kv as PanelKeyValue):
            kv.set(label: string(e, "label") ?? "", value: string(e, "value") ?? "", tone: tone(string(e, "tone"), p),
                   help: string(e, "help"), palette: p)
        case ("list", let l as PanelList):
            l.set(items: e.node["items"] as? [[String: Any]] ?? [], selected: string(e, "value"), palette: p)
        case ("divider", let d):
            d.layer?.backgroundColor = p.divider.cgColor
        case (_, let l as NSTextField):
            l.stringValue = string(e, "text") ?? ""
            switch string(e, "style") {
            case "heading":
                l.font = NSFontManager.shared.convert(Metrics.textXsSemibold, toHaveTrait: .boldFontMask)
                l.textColor = tone(string(e, "tone"), p) ?? p.text
            case "title":
                l.font = Metrics.textSmMedium
                l.textColor = tone(string(e, "tone"), p) ?? p.text
            case "secondary", "caption":
                l.font = Metrics.textXs
                l.textColor = tone(string(e, "tone"), p) ?? (string(e, "style") == "caption" ? p.textTertiary : p.textSecondary)
            default:
                l.font = Metrics.textXs
                l.textColor = tone(string(e, "tone"), p) ?? p.text
            }
            l.alignment = string(e, "align") == "right" ? .right : string(e, "align") == "center" ? .center : .left
        default:
            break
        }
    }

    /// A file's picture, made small off the main thread (never the whole file in memory).
    private static var pictures: [String: NSImage] = [:]
    private func picture(_ i: NSImageView, path: String) {
        if let img = Self.pictures[path] { i.image = img; return }
        i.image = nil
        Task.detached(priority: .userInitiated) {
            let url = URL(fileURLWithPath: path) as CFURL
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 512,
                                         kCGImageSourceCreateThumbnailWithTransform: true]
            guard let src = CGImageSourceCreateWithURL(url, nil), let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return }
            let size = NSSize(width: cg.width / 2, height: cg.height / 2)
            await MainActor.run { [weak i, weak self] in
                let img = NSImage(cgImage: cg, size: size)
                if Self.pictures.count > 64 { Self.pictures.removeAll() }
                Self.pictures[path] = img
                i?.image = img
                self?.onResize?()
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        entries.values.forEach(apply)
    }

    // MARK: layout

    /// Places the controls `width` wide; returns their height.
    @discardableResult
    func layout(width: CGFloat) -> CGFloat {
        rowChildren = []
        var y: CGFloat = 0
        for (i, l) in tree.enumerated() {
            if i > 0 { y += 8 }
            y += place(l, x: 0, y: y, width: width)
        }
        return y
    }

    private func height(_ l: Laid, width: CGFloat) -> CGFloat {
        switch l {
        case .leaf(let k): return entries[k].map { leafHeight($0, width: width) } ?? 0
        case .spacer(let s, _): return s
        case .column(let kids, let sp):
            return kids.enumerated().reduce(0) { $0 + ($1.offset > 0 ? sp : 0) + height($1.element, width: width) }
        case .row(let kids, let sp):
            let widths = rowWidths(kids, width: width, spacing: sp)
            return zip(kids, widths).map { height($0, width: $1) }.max() ?? 0
        }
    }

    @discardableResult
    private func place(_ l: Laid, x: CGFloat, y: CGFloat, width: CGFloat) -> CGFloat {
        switch l {
        case .leaf(let k):
            guard let e = entries[k] else { return 0 }
            let h = leafHeight(e, width: width)
            var w = width
            if e.type == "button" || e.type == "checkbox" { w = min(width, fixedWidth(e) ?? width) }
            if e.type == "button" && string(e, "align") != "left" && !inRow(k) { e.view.frame = NSRect(x: x + width - w, y: y, width: w, height: h); return h }
            e.view.frame = NSRect(x: x, y: y, width: w, height: h)
            if let s = e.view as? LaysOut { s.layoutInside() }
            return h
        case .spacer(let s, _): return s
        case .column(let kids, let sp):
            var cy = y
            for (i, k) in kids.enumerated() {
                if i > 0 { cy += sp }
                cy += place(k, x: x, y: cy, width: width)
            }
            return cy - y
        case .row(let kids, let sp):
            let widths = rowWidths(kids, width: width, spacing: sp)
            let h = zip(kids, widths).map { height($0, width: $1) }.max() ?? 0
            var cx = x
            for (k, w) in zip(kids, widths) {
                let kh = height(k, width: w)
                rowChildren.insert(keyOf(k) ?? "")
                place(k, x: cx, y: y + (h - kh) / 2, width: w)
                cx += w + sp
            }
            return h
        }
    }

    /// Buttons in a row keep their place in it; a lone button sits on the right, as in the cards.
    private var rowChildren: Set<String> = []
    private func inRow(_ k: String) -> Bool { rowChildren.contains(k) }
    private func keyOf(_ l: Laid) -> String? { if case .leaf(let k) = l { return k }; return nil }

    /// A row's children's widths: controls that have a natural width get it, the rest share
    /// what is left (by `flex`, 1 when not given).
    private func rowWidths(_ kids: [Laid], width: CGFloat, spacing: CGFloat) -> [CGFloat] {
        let avail = width - spacing * CGFloat(max(kids.count - 1, 0))
        var fixed: [CGFloat?] = kids.map { k in
            switch k {
            case .leaf(let key): return entries[key].flatMap { e in number(e, "width").map { CGFloat($0) } ?? fixedWidth(e) }
            case .spacer(let s, let flex): return flex ? nil : s
            default: return nil
            }
        }
        let used = fixed.compactMap { $0 }.reduce(0, +)
        let flexes: [CGFloat] = kids.map { k in
            if case .leaf(let key) = k, let e = entries[key], let f = number(e, "flex") { return CGFloat(f) }
            return 1
        }
        let total = zip(fixed, flexes).filter { $0.0 == nil }.map(\.1).reduce(0, +)
        let rest = max(avail - used, 0)
        for i in fixed.indices where fixed[i] == nil { fixed[i] = total > 0 ? rest * flexes[i] / total : 0 }
        return fixed.map { $0 ?? 0 }
    }

    /// The natural width of a control that has one; nil for those that take what there is.
    private func fixedWidth(_ e: Entry) -> CGFloat? {
        switch e.type {
        case "button": return max(e.view.fittingSize.width, 80)
        case "checkbox", "segmented", "stepper": return e.view.fittingSize.width
        case "dropdown": return e.view.fittingSize.width + 8
        case "image": return string(e, "icon") != nil ? CGFloat(number(e, "size") ?? 16) : nil
        default: return nil
        }
    }

    private func leafHeight(_ e: Entry, width: CGFloat) -> CGFloat {
        switch e.type {
        case "divider": return 1
        case "progress": return 8
        case "image":
            if string(e, "icon") != nil { return CGFloat(number(e, "size") ?? 16) }
            let maxH = CGFloat(number(e, "height") ?? 140)
            guard let img = (e.view as? NSImageView)?.image, img.size.width > 0 else { return maxH }
            return min(maxH, width * img.size.height / img.size.width)
        case "text":
            let l = e.view as! NSTextField
            l.preferredMaxLayoutWidth = width
            return ceil(l.sizeThatFits(NSSize(width: width, height: 10_000)).height)
        case "textField": return 22
        case "slider": return (e.view as! PanelSlider).height
        case "stepper": return 22
        case "keyValue": return 18
        case "list": return (e.view as! PanelList).height
        default: return e.view.fittingSize.height
        }
    }

    // MARK: events

    private func key(of v: NSView) -> String? {
        entries.first { $0.value.view === v || v.isDescendant(of: $0.value.view) }?.key
    }

    private func control(of v: NSView) -> (String, Entry)? {
        guard let k = key(of: v), let e = entries[k], let id = e.node["id"] as? String else { return nil }
        return (id, e)
    }

    @objc private func clicked(_ b: NSButton) {
        guard let (id, _) = control(of: b) else { return }
        onEvent?(id, "click", nil)
    }

    @objc private func checked(_ b: NSButton) {
        guard let (id, e) = control(of: b) else { return }
        e.node["value"] = b.state == .on
        onEvent?(id, "change", b.state == .on)
    }

    @objc private func picked(_ p: NSPopUpButton) {
        guard let (id, e) = control(of: p), let v = p.selectedItem?.representedObject as? String else { return }
        e.node["value"] = v
        onEvent?(id, "change", v)
    }

    @objc private func segmented(_ s: NSSegmentedControl) {
        guard let (id, e) = control(of: s) else { return }
        let opts = e.node["options"] as? [[String: Any]] ?? []
        guard opts.indices.contains(s.selectedSegment), let v = opts[s.selectedSegment]["id"] as? String else { return }
        e.node["value"] = v
        onEvent?(id, "change", v)
    }

    @objc private func submitted(_ f: NSTextField) {
        guard let (id, e) = control(of: f) else { return }
        e.node["value"] = f.stringValue
        onEvent?(id, "submit", f.stringValue)
    }

    /// A slider or stepper moved. While the mouse drags it only its own label changes, and a
    /// `live` slider also says `input`, at most PackagePanelLimits.liveRate times a second;
    /// `change` comes when it is let go (or moved with the keyboard).
    fileprivate func moved(_ v: NSView, value: Double, dragging: Bool) {
        guard let (id, e) = control(of: v) else { return }
        e.node["value"] = value
        if dragging {
            e.editing = true
            guard e.node["live"] as? Bool == true else { return }
            let gap = 1 / PackagePanelLimits.liveRate
            if Date().timeIntervalSince(e.lastLive) >= gap {
                e.lastLive = Date()
                onEvent?(id, "input", value)
            } else if e.liveTimer == nil {
                // the last position while dragging is sent too, not lost to the limit
                e.liveTimer = Timer.scheduledTimer(withTimeInterval: gap, repeats: false) { [weak self, weak e] _ in
                    MainActor.assumeIsolated {
                        guard let self, let e else { return }
                        e.liveTimer = nil
                        e.lastLive = Date()
                        if e.editing, let v = e.node["value"] { self.onEvent?(id, "input", v) }
                    }
                }
            }
        } else {
            e.editing = false
            e.liveTimer?.invalidate()
            e.liveTimer = nil
            onEvent?(id, "change", value)
        }
    }

    fileprivate func listPicked(_ l: PanelList, item: String) {
        guard let (id, e) = control(of: l) else { return }
        e.node["value"] = item
        l.set(items: e.node["items"] as? [[String: Any]] ?? [], selected: item, palette: Palette.of(self))
        onEvent?(id, "change", item)
    }
}

extension PackageView: NSTextFieldDelegate {
    func controlTextDidBeginEditing(_ n: Notification) {
        guard let f = n.object as? NSTextField, let k = key(of: f) else { return }
        entries[k]?.editing = true
    }

    func controlTextDidEndEditing(_ n: Notification) {
        guard let f = n.object as? NSTextField, let k = key(of: f), let e = entries[k] else { return }
        e.editing = false
        e.node["value"] = f.stringValue
        if let id = e.node["id"] as? String { onEvent?(id, "change", f.stringValue) }
    }

    /// A `live` field says `input` as it is typed in, a quarter second after the last key.
    func controlTextDidChange(_ n: Notification) {
        guard let f = n.object as? NSTextField, let k = key(of: f), let e = entries[k], e.node["live"] as? Bool == true,
            let id = e.node["id"] as? String else { return }
        e.liveTimer?.invalidate()
        e.liveTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self, weak f] _ in
            MainActor.assumeIsolated {
                guard let f else { return }
                self?.onEvent?(id, "input", f.stringValue)
            }
        }
    }
}

/// A control made of several views, which places them itself once its frame is set.
@MainActor private protocol LaysOut { func layoutInside() }

/// A slider with its label above on the left and its value on the right, shown as it moves.
@MainActor private final class PanelSlider: FlippedView, LaysOut {
    private let label = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "")
    private let slider = NSSlider()
    private weak var owner: PackageView?
    private var step: Double?
    private var format: String?

    init(target: PackageView) {
        owner = target
        super.init(frame: .zero)
        label.font = Metrics.textXs
        valueLabel.font = Metrics.textXs
        valueLabel.alignment = .right
        slider.controlSize = .small
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(moved)
        [label, valueLabel, slider].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    var height: CGFloat { (label.stringValue.isEmpty && format == nil ? 0 : 18) + 20 }

    func set(label text: String?, min: Double, max: Double, step: Double?, value: Double, format: String?, enabled: Bool, palette p: Palette) {
        label.stringValue = text ?? ""
        // a slider that does nothing now (quality for a lossless format) looks it, labels too
        label.textColor = enabled ? p.textSecondary : p.textTertiary
        valueLabel.textColor = enabled ? p.text : p.textTertiary
        self.step = step
        self.format = format
        slider.minValue = min
        slider.maxValue = max
        slider.doubleValue = value
        slider.isEnabled = enabled
        showValue(value)
    }

    private func showValue(_ v: Double) {
        guard let format else { valueLabel.stringValue = ""; return }
        let decimals = (step ?? 1) < 1 ? 2 : 0
        valueLabel.stringValue = format.replacingOccurrences(of: "{value}", with: String(format: "%.\(decimals)f", v))
    }

    func layoutInside() {
        var y: CGFloat = 0
        if !label.stringValue.isEmpty || format != nil {
            label.frame = NSRect(x: 0, y: 0, width: bounds.width * 0.6, height: 16)
            valueLabel.frame = NSRect(x: bounds.width * 0.4, y: 0, width: bounds.width * 0.6, height: 16)
            y = 18
        }
        slider.frame = NSRect(x: 0, y: y, width: bounds.width, height: 20)
    }

    @objc private func moved() {
        var v = slider.doubleValue
        if let step, step > 0 { v = (v / step).rounded() * step; slider.doubleValue = v }
        showValue(v)
        let t = NSApp.currentEvent?.type
        owner?.moved(self, value: v, dragging: t == .leftMouseDragged || t == .leftMouseDown)
    }
}

/// A number with − and + (NSStepper), its label on the left and the value beside the arrows.
@MainActor private final class PanelStepper: FlippedView, LaysOut {
    private let label = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "")
    private let stepper = NSStepper()
    private weak var owner: PackageView?
    private var format: String?

    init(target: PackageView) {
        owner = target
        super.init(frame: .zero)
        label.font = Metrics.textXs
        valueLabel.font = Metrics.textXs
        valueLabel.alignment = .right
        stepper.controlSize = .small
        stepper.target = self
        stepper.action = #selector(moved)
        [label, valueLabel, stepper].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var fittingSize: NSSize {
        let lw = ceil(label.fittingSize.width), vw = max(ceil(valueLabel.fittingSize.width), 28)
        return NSSize(width: lw + (lw > 0 ? 8 : 0) + vw + 4 + 16, height: 22)
    }

    func set(label text: String?, min: Double, max: Double, step: Double, value: Double, format: String?, enabled: Bool, palette p: Palette) {
        label.stringValue = text ?? ""
        label.textColor = p.textSecondary
        valueLabel.textColor = p.text
        self.format = format
        stepper.minValue = min
        stepper.maxValue = max
        stepper.increment = step
        stepper.doubleValue = value
        stepper.isEnabled = enabled
        showValue(value)
    }

    private func showValue(_ v: Double) {
        let n = v.rounded() == v ? String(Int(v)) : String(format: "%.2f", v)
        valueLabel.stringValue = format?.replacingOccurrences(of: "{value}", with: n) ?? n
    }

    func layoutInside() {
        let sw: CGFloat = 16
        stepper.frame = NSRect(x: bounds.width - sw, y: 0, width: sw, height: 22)
        let vw = max(ceil(valueLabel.fittingSize.width), 28)
        valueLabel.frame = NSRect(x: bounds.width - sw - 4 - vw, y: 3, width: vw, height: 16)
        label.frame = NSRect(x: 0, y: 3, width: max(bounds.width - sw - 12 - vw, 0), height: 16)
    }

    @objc private func moved() {
        showValue(stepper.doubleValue)
        owner?.moved(self, value: stepper.doubleValue, dragging: false)
    }
}

/// A label on the left and a value on the right, as the report rows of the cards, with an
/// optional ? whose text shows at once.
@MainActor private final class PanelKeyValue: FlippedView, LaysOut {
    private let label = NSTextField(labelWithString: "")
    private let value = NSTextField(labelWithString: "")
    private var help: HelpIcon?

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = Metrics.textXs
        label.lineBreakMode = .byTruncatingTail
        value.font = Metrics.textXs
        value.alignment = .right
        [label, value].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func set(label l: String, value v: String, tone: NSColor?, help h: String?, palette p: Palette) {
        label.stringValue = l
        label.textColor = p.textSecondary
        value.stringValue = v
        value.textColor = tone ?? p.textSecondary
        if help?.text != h {
            help?.removeFromSuperview()
            help = h.map(HelpIcon.init(text:))
            help.map(addSubview)
        }
        help?.contentTintColor = p.textTertiary
    }

    func layoutInside() {
        func w(_ f: NSTextField) -> CGFloat { ceil((f.stringValue as NSString).size(withAttributes: [.font: f.font ?? Metrics.textXs]).width) + 6 }
        let vw = min(w(value), bounds.width / 2)
        var lw = bounds.width - vw - 8
        if let help {
            lw = min(w(label), lw - 18)
            help.frame = NSRect(x: lw + 3, y: 2, width: 12, height: 12)
        }
        label.frame = NSRect(x: 0, y: 0, width: lw, height: 16)
        value.frame = NSRect(x: bounds.width - vw, y: 0, width: vw, height: 16)
    }
}

/// Rows to pick from: each with an icon, a title and a line under it; the picked one is marked.
@MainActor private final class PanelList: FlippedView, LaysOut {
    private weak var owner: PackageView?
    private var rows: [(id: String, view: FlippedView, title: NSTextField, detail: NSTextField?, icon: NSImageView?)] = []
    private var selected: String?

    init(owner: PackageView) {
        self.owner = owner
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    var height: CGFloat { rows.reduce(0) { $0 + ($1.detail == nil ? 26 : 40) } }

    func set(items: [[String: Any]], selected: String?, palette p: Palette) {
        rows.forEach { $0.view.removeFromSuperview() }
        rows = []
        self.selected = selected
        for it in items {
            let id = it["id"] as? String ?? ""
            let v = FlippedView()
            v.wantsLayer = true
            v.layer?.cornerRadius = Metrics.radiusSmall
            v.layer?.backgroundColor = (id == selected ? p.selection : .clear).cgColor
            let t = NSTextField(labelWithString: it["title"] as? String ?? "")
            t.font = Metrics.textXs
            t.textColor = p.text
            t.lineBreakMode = .byTruncatingTail
            v.addSubview(t)
            var d: NSTextField?
            if let s = it["detail"] as? String {
                let l = NSTextField(labelWithString: s)
                l.font = Metrics.textXs
                l.textColor = p.textSecondary
                l.lineBreakMode = .byTruncatingTail
                v.addSubview(l)
                d = l
            }
            var ic: NSImageView?
            if let name = it["icon"] as? String {
                let i = NSImageView()
                i.image = Icons.named(Marketplace.icon(name))
                i.contentTintColor = p.textSecondary
                v.addSubview(i)
                ic = i
            }
            addSubview(v)
            rows.append((id, v, t, d, ic))
        }
        layoutInside()
    }

    func layoutInside() {
        var y: CGFloat = 0
        for r in rows {
            let h: CGFloat = r.detail == nil ? 26 : 40
            r.view.frame = NSRect(x: 0, y: y, width: bounds.width, height: h)
            let x: CGFloat = r.icon == nil ? 8 : 32
            r.icon?.frame = NSRect(x: 8, y: (h - 16) / 2, width: 16, height: 16)
            r.title.frame = NSRect(x: x, y: r.detail == nil ? 5 : 4, width: bounds.width - x - 8, height: 16)
            r.detail?.frame = NSRect(x: x, y: 20, width: bounds.width - x - 8, height: 16)
            y += h
        }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard let r = rows.first(where: { $0.view.frame.contains(pt) }) else { return }
        owner?.listPicked(self, item: r.id)
    }
}
