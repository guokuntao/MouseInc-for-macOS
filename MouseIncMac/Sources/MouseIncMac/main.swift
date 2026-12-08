import Cocoa

// MouseInc for macOS
// 原版 MouseInc.Settings（Vue 3）作为设置界面原样复用，
// 本进程扮演 Windows 版 MouseInc.exe 的角色：本地 HTTP + WebSocket 宿主 + 手势引擎。

if CommandLine.arguments.contains("--selftest") {
    exit(SelfTest.run() ? 0 : 1)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
