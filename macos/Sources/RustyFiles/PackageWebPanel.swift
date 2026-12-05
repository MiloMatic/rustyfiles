import AppKit
import WebKit

/// A web panel (contributes.webPanels): a package's own HTML page in a card. Only a package
/// installed from Local packages can have one (Marketplace.install refuses it from any other
/// source), since a web page costs far more than the native panels, for the person who wants
/// one for themselves. The page can read nothing outside its package, cannot navigate away
/// from it, and is only made while the card is shown: hidden a while
/// (PackagePanelLimits.idleStop), it is released.
///
/// The page gets `window.rustyfiles`:
///   onContext(fn)          fn({folder, selection, count, appearance}) now and on every change
///   run(program, args)     runs a program of the package on the selection, with a Status
///                          Center card ("{paths}" and "{folder}" in args as for actions)
///   setHeight(points)      the card's height for the page (40 to 800)
@MainActor
final class WebPanelContent: NSObject, PackagePanelContent, WKNavigationDelegate, WKScriptMessageHandler {
    let package: InstalledPackage
    let panel: PackageManifest.WebPanel
    private let holder = FlippedView()
    private var web: WKWebView?
    private var height: CGFloat
    private var context: [String: Any]?
    private var lastContext = PackageContext.Value(folder: nil, selection: [])
    private var idleTimer: Timer?
    var view: NSView { holder }
    var onChange: (() -> Void)?
    var onCreated: (([String]) -> Void)?
    private(set) var problem: String?

    init(package: InstalledPackage, panel: PackageManifest.WebPanel) {
        self.package = package
        self.panel = panel
        height = CGFloat(panel.height ?? 200)
        super.init()
    }

    func layout(width: CGFloat) -> CGFloat {
        web?.frame = NSRect(x: 0, y: 0, width: width, height: height)
        return height
    }

    func shown() {
        idleTimer?.invalidate()
        idleTimer = nil
        if web == nil { make() }
    }

    func hidden() {
        guard web != nil, idleTimer == nil else { return }
        idleTimer = Timer.scheduledTimer(withTimeInterval: PackagePanelLimits.idleStop, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.release() }
        }
    }

    func stop() {
        idleTimer?.invalidate()
        idleTimer = nil
        release()
    }

    func restart() {
        problem = nil
        release()
        make()
        onChange?()
    }

    func context(_ v: PackageContext.Value, dark: Bool) {
        lastContext = v
        var m: [String: Any] = ["selection": v.selection.prefix(PackagePanelLimits.selection).map(\.path),
                                "count": v.selection.count, "appearance": dark ? "dark" : "light"]
        if let f = v.folder { m["folder"] = f.path }
        context = m
        sendContext()
    }

    private func make() {
        let config = WKWebViewConfiguration()
        let controller = WKUserContentController()
        // the bridge is added before the page's own scripts run
        controller.addUserScript(WKUserScript(source: Self.bridge, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        // a weak box, or the controller would keep this panel alive
        controller.add(WeakMessageHandler(self), name: "rustyfiles")
        config.userContentController = controller
        config.websiteDataStore = .nonPersistent()
        let w = WKWebView(frame: .zero, configuration: config)
        w.navigationDelegate = self
        w.setValue(false, forKey: "drawsBackground")
        holder.addSubview(w)
        web = w
        let page = package.dir.appendingPathComponent(panel.html)
        w.loadFileURL(page, allowingReadAccessTo: package.dir)
        onChange?()
    }

    private func release() {
        guard let w = web else { return }
        w.configuration.userContentController.removeScriptMessageHandler(forName: "rustyfiles")
        w.stopLoading()
        w.removeFromSuperview()
        web = nil
    }

    private func sendContext() {
        guard let web, let context, let data = try? JSONSerialization.data(withJSONObject: context),
              let json = String(data: data, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.rustyfiles && window.rustyfiles._context(\(json))")
    }

    // MARK: the page's messages

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        switch body["type"] as? String {
        case "ready":
            sendContext()
        case "height":
            if let h = (body["value"] as? NSNumber)?.doubleValue {
                height = CGFloat(min(max(h, 40), 800)).rounded()
                onChange?()
            }
        case "run":
            run(body["program"] as? String ?? "", args: body["args"] as? [String])
        default:
            break
        }
    }

    /// Runs a program inside the package (never a path outside it) on the selection.
    private func run(_ program: String, args: [String]?) {
        let dir = package.dir.standardizedFileURL.path + "/"
        let url = package.program(program).standardizedFileURL
        guard url.path.hasPrefix(dir), FileManager.default.isExecutableFile(atPath: url.path) else { return }
        let urls = lastContext.selection.isEmpty ? lastContext.folder.map { [$0] } ?? [] : lastContext.selection
        guard !urls.isEmpty else { return }
        PackageActions.run(package, program: program, args: args, name: panel.title, urls: urls, folder: lastContext.folder) { [weak self] names in
            self?.onCreated?(names)
        }
    }

    // MARK: navigation stays inside the package

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let dir = package.dir.standardizedFileURL.path + "/"
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        if url.isFileURL, url.standardizedFileURL.path.hasPrefix(dir) { return decisionHandler(.allow) }
        if url.scheme == "about" { return decisionHandler(.allow) }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // the page's process crashed: only this card says so
        release()
        problem = String(localized: "The panel's page stopped.")
        onChange?()
    }

    private func failed(_ error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        release()
        problem = error.localizedDescription
        onChange?()
    }

    private static let bridge = """
    (function () {
      var post = function (m) { window.webkit.messageHandlers.rustyfiles.postMessage(m); };
      var listeners = [], last = null;
      window.rustyfiles = {
        onContext: function (fn) { listeners.push(fn); if (last) fn(last); },
        run: function (program, args) { post({ type: "run", program: String(program), args: (args || []).map(String) }); },
        setHeight: function (h) { post({ type: "height", value: Number(h) }); },
        _context: function (c) { last = c; listeners.forEach(function (fn) { try { fn(c); } catch (e) { console.error(e); } }); }
      };
      document.addEventListener("DOMContentLoaded", function () { post({ type: "ready" }); });
    })();
    """
}

/// Passes the page's messages on without keeping the panel alive.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?
    init(_ target: any WKScriptMessageHandler) { self.target = target }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated { target?.userContentController(c, didReceive: message) }
    }
}
