import Cocoa
import WebKit

/// 用 WKWebView 装载原版 Vue 设置界面（通过本地 HTTP + WebSocket 与引擎通信）
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let webView: WKWebView
    private let url: URL

    init(port: UInt16) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1120, height: 760), configuration: config)
        self.webView = web
        self.url = URL(string: "http://127.0.0.1:\(port)/mouseinc/index.html?port=\(port)")!

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "MouseInc 设置"
        window.minSize = NSSize(width: 880, height: 600)
        window.center()
        window.contentView = web
        window.isReleasedWhenClosed = false

        super.init(window: window)
        window.delegate = self
        web.load(URLRequest(url: url))
        Log.write("settings window loading \(url.absoluteString)")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func present() {
        guard let window else { return }
        NSApp.setActivationPolicy(.accessory)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    func reload() {
        webView.load(URLRequest(url: url))
    }

    /// 切换到指定页面（hash 路由）
    func open(route: String) {
        var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        comps?.fragment = route
        if let u = comps?.url { webView.load(URLRequest(url: u)) }
    }

    /// 调试用：把 WebView 渲染结果导出为 PNG（用于验证界面是否正确加载）
    func snapshot(to path: String) {
        let cfg = WKSnapshotConfiguration()
        webView.takeSnapshot(with: cfg) { image, error in
            guard let image, let tiff = image.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else {
                Log.write("snapshot failed: \(String(describing: error))")
                return
            }
            try? png.write(to: URL(fileURLWithPath: path))
            Log.write("snapshot saved: \(path) size=\(image.size)")
        }
    }

    func windowWillClose(_ notification: Notification) {
        // 保持窗口实例，便于再次打开
    }
}
