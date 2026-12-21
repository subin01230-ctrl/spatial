import AppKit
import WebKit
import UniformTypeIdentifiers

private let page = URL(string: "http://localhost/")!
private let resources = Bundle.main.resourceURL!.appendingPathComponent("Web")

// The page has a stable, secure origin for getUserMedia and settings. Every asset is
// served out of the application bundle, without opening a TCP port.
final class LocalAssets: NSObject, WKURLSchemeHandler {
    var selectedModel: (id: String, file: URL)?
    private let types = ["js": "text/javascript", "mjs": "text/javascript", "css": "text/css",
                         "wasm": "application/wasm", "jpg": "image/jpeg"]
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { task.didFailWithError(URLError(.badURL)); return }
        let file: URL
        if url.host == "bundle" {
            file = resources.appendingPathComponent(url.path).standardizedFileURL
            guard file.path.hasPrefix(resources.path + "/") else {
                task.didFailWithError(URLError(.noPermissionsToReadFile)); return
            }
        } else if url.host == "model", let selection = selectedModel, url.lastPathComponent == selection.id {
            file = selection.file
            selectedModel = nil
        } else { task.didFailWithError(URLError(.fileDoesNotExist)); return }
        do {
            let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
            let headers = ["Content-Type": types[file.pathExtension] ?? "application/octet-stream",
                           "Content-Length": String(bytes.count), "Access-Control-Allow-Origin": "*",
                           "Cache-Control": "no-store"]
            task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!)
            task.didReceive(bytes)
            task.didFinish()
        } catch { task.didFailWithError(error) }
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

final class Application: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply {
    private var window: NSWindow!
    private var view: WKWebView!
    private let assets = LocalAssets()
    private let statistics = Statistics()
    private var ready = false
    private var pendingModel: URL?
    private var initialScreen: NSScreen? { NSScreen.main ?? NSScreen.screens.first }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        makeMenu()
        let available = initialScreen?.visibleFrame.size ?? NSSize(width: 1280, height: 800)
        let size = NSSize(width: min(1380, available.width * 0.92), height: min(900, available.height * 0.93))
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.minSize = NSSize(width: 820, height: 560)
        window.title = "Spatial"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(srgbRed: 0.067, green: 0.078, blue: 0.1, alpha: 1)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        #if !SMOKE_TEST
        window.setFrameAutosaveName("SpatialMain")
        #endif
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(assets, forURLScheme: "spatial")
        configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "spatial")
        configuration.mediaTypesRequiringUserActionForPlayback = []
        #if SMOKE_TEST
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.inactiveSchedulingPolicy = .none
        observeErrors(configuration)
        #endif
        view = WKWebView(frame: window.contentView!.bounds, configuration: configuration)
        view.autoresizingMask = [.width, .height]
        view.underPageBackgroundColor = window.backgroundColor
        view.uiDelegate = self
        view.navigationDelegate = self
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        NSApp.activate(ignoringOtherApps: true)
        loadPage()
    }

    private func loadPage() {
        ready = false
        do {
            let html = try String(contentsOf: resources.appendingPathComponent("index.html"), encoding: .utf8)
            view.loadSimulatedRequest(URLRequest(url: page), responseHTML: html)
        } catch { NSApp.presentError(error) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // Only the initial simulated response can own the native bridge.
        let startup = !ready && action.navigationType == .other && action.request.url == page
        decisionHandler(startup && action.targetFrame?.isMainFrame == true ? .allow : .cancel)
    }
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        let local = frame.isMainFrame && origin.host == page.host && origin.protocol == "http"
        decisionHandler(local && type == .camera ? .grant : .deny)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { loadPage() }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        #if SMOKE_TEST
        runSmokeTest(webView)
        #endif
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func windowDidChangeScreen(_ notification: Notification) { sendScreen() }
    func windowDidMove(_ notification: Notification) { sendScreen() }
    func windowDidResize(_ notification: Notification) { sendScreen() }
    func windowDidEnterFullScreen(_ notification: Notification) { sendScreen() }
    func windowDidExitFullScreen(_ notification: Notification) { sendScreen() }

    private func sendScreen() {
        guard ready, let screen = window.screen,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return }
        let id = number.uint32Value
        let mm = CGDisplayScreenSize(id)
        let frame = window.convertToScreen(view.convert(view.bounds, to: nil))
        let info: [String: Any] = [
            "name": screen.localizedName, "builtIn": CGDisplayIsBuiltin(id) != 0,
            "diagonal": (hypot(mm.width, mm.height) / 25.4 * 10).rounded() / 10,
            "width": screen.frame.width, "height": screen.frame.height,
            "left": frame.minX - screen.frame.minX, "top": screen.frame.maxY - frame.maxY,
            "fullscreen": window.styleMask.contains(.fullScreen)
        ]
        view.callAsyncJavaScript("window.spatialScreen(info)", arguments: ["info": info], in: nil, in: .page, completionHandler: nil)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.host == page.host,
              let request = message.body as? [String: Any] else { replyHandler(nil, "잘못된 요청"); return }
        switch request["action"] as? String {
        case "ready":
            ready = true
            sendScreen()
            if let url = pendingModel { showModel(url) }
        case "stats":
            statistics.sample { replyHandler($0, nil) }
            return
        case "open": openModel()
        case "fullscreen": window.toggleFullScreen(nil)
        case "export":
            guard let json = request["json"] as? String else { replyHandler(nil, "기록 없음"); return }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "Spatial.json"
            panel.allowedContentTypes = [.json]
            panel.beginSheetModal(for: window) { result in
                if result == .OK, let url = panel.url {
                    do { try json.write(to: url, atomically: true, encoding: .utf8) }
                    catch { NSApp.presentError(error) }
                }
            }
        default: replyHandler(nil, "알 수 없는 요청"); return
        }
        replyHandler(nil, nil)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let url = urls.first { showModel(url) }
    }
    @objc private func openModel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["vrm", "glb"].compactMap { UTType(filenameExtension: $0) }
        panel.prompt = "모델 열기"
        panel.beginSheetModal(for: window) { [weak self] result in
            if result == .OK, let url = panel.url { self?.showModel(url) }
        }
    }
    private func showModel(_ url: URL) {
        guard url.isFileURL, ["vrm", "glb"].contains(url.pathExtension.lowercased()) else { return }
        guard ready else { pendingModel = url; return }
        pendingModel = nil
        let id = UUID().uuidString
        assets.selectedModel = (id, url)
        view.callAsyncJavaScript("window.spatialModel(path, name)",
            arguments: ["path": "spatial://model/\(id)", "name": url.lastPathComponent],
            in: nil, in: .page, completionHandler: nil)
    }
    @objc private func panelToggle() { view.evaluateJavaScript("window.spatialTogglePanel()") }
    private func makeMenu() {
        let bar = NSMenu()
        NSApp.mainMenu = bar
        func section(_ title: String) -> NSMenu {
            let menu = NSMenu(title: title)
            bar.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
            return menu
        }
        let app = section("Spatial")
        app.addItem(withTitle: "Spatial에 관하여", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Spatial 가리기", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Spatial 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = section("파일")
        file.addItem(withTitle: "모델 열기…", action: #selector(openModel), keyEquivalent: "o").target = self
        file.addItem(withTitle: "닫기", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = section("편집")
        for (name, command, key) in [("실행 취소", "undo:", "z"), ("오려두기", "cut:", "x"), ("복사", "copy:", "c"),
                                     ("붙여넣기", "paste:", "v"), ("전체 선택", "selectAll:", "a")] {
            edit.addItem(withTitle: name, action: NSSelectorFromString(command), keyEquivalent: key)
        }
        let display = section("보기")
        display.addItem(withTitle: "제어판 표시 전환", action: #selector(panelToggle), keyEquivalent: "\\").target = self
        display.addItem(withTitle: "전체 화면 전환", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
            .keyEquivalentModifierMask = [.command, .control]
    }
}

let app = NSApplication.shared
let delegate = Application()
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
