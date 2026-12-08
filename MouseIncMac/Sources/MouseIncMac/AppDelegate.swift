import Cocoa
import ApplicationServices
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, AppControlling {
    let store = ConfigStore()
    private var server: LocalServer!
    private var runner: ActionRunner!
    private var engine: GestureEngine!
    private var settingsWindow: SettingsWindowController?

    private var statusItem: NSStatusItem?
    private var pauseItem: NSMenuItem?
    private var loginItem: NSMenuItem?

    private(set) var isPaused = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.write("=== MouseInc for macOS 启动 ===")
        store.load()

        runner = ActionRunner(store: store, controller: self)
        server = LocalServer(webRoot: WebRoot.resolve(), store: store)

        server.onReady = { [weak self] port in
            guard let self else { return }
            self.setupStatusItem()
            self.engine = GestureEngine(store: self.store, runner: self.runner, controller: self)
            self.engine.start()

            self.store.onChange = { [weak self] in
                self?.engine?.reloadConfig()
            }

            if !AXIsProcessTrusted() { self.promptAccessibility() }
            let showOnLaunch = CommandLine.arguments.contains("--show") || self.firstLaunch()
            if showOnLaunch {
                self.showSettings()
            } else {
                HUD.show("MouseInc 已在菜单栏运行，点图标打开设置", seconds: 3)
            }
            // 调试：--simgesture [秒] 合成右键手势并按住若干秒后松手
            if let i = CommandLine.arguments.firstIndex(of: "--simgesture") {
                var hold: TimeInterval = 3
                var sign = "L"
                if CommandLine.arguments.count > i + 1, let v = TimeInterval(CommandLine.arguments[i + 1]) {
                    hold = v
                }
                if CommandLine.arguments.count > i + 2 { sign = CommandLine.arguments[i + 2] }
                let jitter = !CommandLine.arguments.contains("--simnojitter")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    GestureEngine.simulateRightGesture(hold: hold, sign: sign, jitter: jitter)
                }
            }

            // 调试：--voltest 真实调低音量 5% 并显示 HUD
            if CommandLine.arguments.contains("--voltest") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    self.runner.run([["Volume", "-5"]] as [[String]], label: "音量测试")
                }
            }

            // 调试：--voldemo 演示音量 HUD
            if CommandLine.arguments.contains("--voldemo") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    VolumeHUD.show(level: 0.6, muted: false, seconds: 8)
                }
            }

            // 调试：--wintest 在鼠标所在窗口上依次测试最大化 / 最小化 / 还原
            if CommandLine.arguments.contains("--wintest") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    Log.write("--- wintest 开始 ---")
                    self.runner.run([["Window", "Maximize"]] as [[String]])
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        self.runner.run([["Window", "Minimize"]] as [[String]])
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            self.runner.run([["Activate", "Finder"]] as [[String]])
                            Log.write("--- wintest 结束 ---")
                        }
                    }
                }
            }

            // 调试/预览：--tipdemo 直接在 Dock 上方显示两条示例提示
            if CommandLine.arguments.contains("--tipdemo") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    GestureTip.show("刷新", success: true, seconds: 2)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
                        GestureTip.show("UD", success: false, seconds: 2)
                    }
                }
            }

            if let i = CommandLine.arguments.firstIndex(of: "--snapshot"),
               CommandLine.arguments.count > i + 1 {
                let path = CommandLine.arguments[i + 1]
                var route: String?
                if let r = CommandLine.arguments.firstIndex(of: "--route"), CommandLine.arguments.count > r + 1 {
                    route = CommandLine.arguments[r + 1]
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                    self.showSettings()
                    if let route { self.settingsWindow?.open(route: route) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                        self.settingsWindow?.snapshot(to: path)
                    }
                }
            }
            Log.write("ready: http://127.0.0.1:\(port)/mouseinc/index.html?port=\(port)")
        }

        server.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine?.stop()
        server?.stop()
        runner?.restoreDisplayIfNeeded()
        Log.write("=== 退出 ===")
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: - 首次启动

    private func firstLaunch() -> Bool {
        let key = "MouseIncMac.didLaunch"
        if UserDefaults.standard.bool(forKey: key) { return false }
        UserDefaults.standard.set(true, forKey: key)
        return true
    }

    private func promptAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        Log.write("辅助功能授权状态: \(trusted)")
        if !trusted {
            HUD.show("请在「系统设置 → 隐私与安全性 → 辅助功能」中勾选 MouseInc", seconds: 6)
        }
    }

    // MARK: - 菜单栏

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            if let img = NSImage(systemSymbolName: "computermouse.fill", accessibilityDescription: "MouseInc") {
                button.image = img
            } else {
                button.title = "MI"
            }
        }

        let menu = NSMenu()

        let open = NSMenuItem(title: "打开设置…", action: #selector(menuShowSettings), keyEquivalent: "")
        open.target = self
        menu.addItem(open)

        let reload = NSMenuItem(title: "重新加载配置", action: #selector(menuReload), keyEquivalent: "")
        reload.target = self
        menu.addItem(reload)

        menu.addItem(.separator())

        let pause = NSMenuItem(title: "暂停手势", action: #selector(menuTogglePause), keyEquivalent: "")
        pause.target = self
        menu.addItem(pause)
        pauseItem = pause

        let axItem = NSMenuItem(title: "辅助功能权限设置…", action: #selector(menuOpenAccessibility), keyEquivalent: "")
        axItem.target = self
        menu.addItem(axItem)

        let openCfg = NSMenuItem(title: "查看配置文件", action: #selector(menuOpenConfig), keyEquivalent: "")
        openCfg.target = self
        menu.addItem(openCfg)

        let login = NSMenuItem(title: "开机启动", action: #selector(menuToggleLogin), keyEquivalent: "")
        login.target = self
        menu.addItem(login)
        loginItem = login
        refreshLoginState()

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "退出 MouseInc", action: #selector(menuQuit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        item.menu = menu
        statusItem = item
    }

    @objc private func menuShowSettings() { showSettings() }

    @objc private func menuReload() {
        store.load()
        engine?.reloadConfig()
        settingsWindow?.reload()
        HUD.show("配置已重新加载")
    }

    @objc private func menuTogglePause() { togglePause() }

    @objc private func menuOpenConfig() { openConfigFile() }

    @objc private func menuOpenAccessibility() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func menuToggleLogin() {
        guard #available(macOS 13.0, *) else {
            HUD.show("需要 macOS 13 及以上")
            return
        }
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            Log.write("login item toggle failed: \(error)")
            HUD.show("设置开机启动失败：\(error.localizedDescription)")
        }
        refreshLoginState()
    }

    private func refreshLoginState() {
        guard #available(macOS 13.0, *) else { return }
        loginItem?.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func menuQuit() { NSApp.terminate(nil) }

    // MARK: - AppControlling

    func showSettings() {
        if settingsWindow == nil {
            settingsWindow = SettingsWindowController(port: server.port)
        }
        settingsWindow?.present()
    }

    func togglePause() {
        isPaused.toggle()
        engine?.isPaused = isPaused
        pauseItem?.state = isPaused ? .on : .off
        pauseItem?.title = isPaused ? "恢复手势" : "暂停手势"
        // 菜单栏图标变灰，一眼能看出当前是暂停状态
        statusItem?.button?.appearsDisabled = isPaused
        HUD.show(isPaused ? "手势已暂停" : "手势已恢复")
        Log.write("paused = \(isPaused)")
    }

    func reloadConfig() {
        store.load()
        engine?.reloadConfig()
        settingsWindow?.reload()
    }

    func openConfigFile() {
        NSWorkspace.shared.activateFileViewerSelecting([store.fileURL])
    }

    func showTip(_ text: String) {
        HUD.show(text)
    }

    func showVolume(level: Float, muted: Bool) {
        VolumeHUD.show(level: level, muted: muted)
    }
}
