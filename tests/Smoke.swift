import AppKit
import WebKit

private func fail(_ message: String) -> Never {
    print("FAIL: \(message)")
    exit(1)
}

func observeErrors(_ config: WKWebViewConfiguration) {
    let code = """
    window.failures = [];
    for (const key of ['warn', 'error']) {
      const saved = console[key];
      console[key] = (...args) => { failures.push(args.map(String).join(' ')); saved(...args); };
    }
    addEventListener('error', e => failures.push(e.message || e.target.src || e.target.href || e.target.tagName || 'resource error'), true);
    addEventListener('unhandledrejection', e => failures.push(String(e.reason)));
    addEventListener('securitypolicyviolation', e => failures.push('CSP '+e.blockedURI+' '+e.violatedDirective));
    """
    config.userContentController.addUserScript(WKUserScript(source: code, injectionTime: .atDocumentStart, forMainFrameOnly: true))
}

@MainActor
func runSmokeTest(_ view: WKWebView) {
    DispatchQueue.main.asyncAfter(deadline: .now()+55) { fail("timeout") }
    Task { @MainActor in
        do {
            let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build")
            let web = Bundle.main.resourceURL!.appendingPathComponent("Web")
            let portrait = FileManager.default.fileExists(atPath: web.appendingPathComponent("portrait.jpg").path)
            let model = web.appendingPathComponent("sample.vrm")
            let hasModel = FileManager.default.fileExists(atPath: model.path)
            for _ in 0..<30 {
                try await Task.sleep(nanoseconds: 250_000_000)
                if try await view.evaluateJavaScript("!!window.__spatial?.renderFps") as? Bool == true { break }
            }
            try await Task.sleep(nanoseconds: 500_000_000)
            let config = WKSnapshotConfiguration()
            config.snapshotWidth = NSNumber(value: Double(view.bounds.width))
            let image = try await view.takeSnapshot(configuration: config)
            let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
            try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent("Spatial-preview.png"))
            let script = try String(contentsOf: Bundle.main.resourceURL!.appendingPathComponent("smoke.js"), encoding: .utf8)
            let startup = try await view.evaluateJavaScript("JSON.stringify([document.visibilityState, window.failures, !!window.__spatial, !!navigator.mediaDevices?.getUserMedia, document.getElementById('displayInfo').textContent])")
            print("Startup: \(startup ?? "none")")
            if hasModel { NSApp.delegate?.application?(NSApp, open: [model]) }
            let result: Any? = try await withCheckedThrowingContinuation { continuation in
                view.callAsyncJavaScript(script, arguments: ["portrait": portrait, "hasModel": hasModel], in: nil, in: .page) {
                    continuation.resume(with: $0)
                }
            }
            print("Tests: \(result ?? "no result")")
            exit(0)
        } catch {
            print("JavaScript: \((error as NSError).userInfo)")
            let message = try? await view.evaluateJavaScript("JSON.stringify([window.failures, document.getElementById('msg').textContent, window.__spatial?.input, window.__spatial?.tracking, window.__spatial?.eye])")
            fail(String(describing: message))
        }
    }
}
