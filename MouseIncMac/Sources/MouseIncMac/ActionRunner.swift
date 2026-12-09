import Cocoa
import ApplicationServices
import CryptoKit
import AudioToolbox

protocol AppControlling: AnyObject {
    func showSettings()
    func togglePause()
    func reloadConfig()
    func openConfigFile()
    func showTip(_ text: String)
    func showVolume(level: Float, muted: Bool)
}

/// 动作执行器：实现 MouseInc 的动作字典（SendKeys / Execute / Window / Internal ...）
final class ActionRunner {
    private weak var controller: AppControlling?
    private let store: ConfigStore
    private let queue = DispatchQueue(label: "com.mouseincmac.actions", qos: .userInteractive)
    private var temp: [String: String] = [:]
    private var usedSoftwareBrightness = false
    /// 窗口最大化前的原始 frame，用于再次触发时还原（key = AX 元素 CFHash）
    private var savedWindowFrames: [Int: (CGPoint, CGSize)] = [:]
    /// 由本程序最大化过的窗口；只有这些窗口再次触发 Maximize 才还原，
    /// 避免系统本来就已经最大化的窗口被误判成“放大变缩小”
    private var maximizedByUs: Set<Int> = []

    /// 退出时恢复软件调光，避免屏幕一直暗着
    func restoreDisplayIfNeeded() {
        queue.sync {
            guard usedSoftwareBrightness else { return }
            CGDisplayRestoreColorSyncSettings()
            usedSoftwareBrightness = false
            Log.write("已恢复软件调光前的显示设置")
        }
    }

    init(store: ConfigStore, controller: AppControlling) {
        self.store = store
        self.controller = controller
    }

    // MARK: - 入口

    func run(_ actions: Any?, label: String? = nil) {
        guard let list = actions as? [Any], !list.isEmpty else { return }
        if let label { Log.write("run actions of 「\(label)」: \(list.count) 个") }

        queue.async {
            for item in list {
                guard let action = item as? [Any], let cmd = action.first as? String else { continue }
                let args: [String] = action.dropFirst().map { Self.stringify($0) }
                self.perform(cmd, args)
                usleep(100_000) // 与原版一致：动作之间间隔 100ms
            }
        }
    }

    private static func stringify(_ v: Any) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return "\(v)"
    }

    private func perform(_ rawCmd: String, _ args: [String]) {
        let cmd = rawCmd.lowercased()
        switch cmd {
        case "sendkeys":
            sendKeys(args.first ?? "", keyDown: true, keyUp: true)
        case "sendkeydown":
            sendKeys(args.first ?? "", keyDown: true, keyUp: false)
        case "sendkeyup":
            sendKeys(args.first ?? "", keyDown: false, keyUp: true)

        case "execute", "execute2":
            execute(args.first ?? "")
        case "activate":
            activate(args.first ?? "")
        case "setclipboard":
            setClipboard(args.joined(separator: " "))
        case "getclipboard":
            temp["clipboard"] = NSPasteboard.general.string(forType: .string) ?? ""

        case "mousemove":
            moveMouse(args)
        case "sendclick":
            click(args)

        case "window", "maximize", "restore":
            let name = args.first ?? (cmd == "maximize" ? "Maximize" : (cmd == "restore" ? "Restore" : ""))
            windowAction(name, extra: Array(args.dropFirst()))
        case "close", "minimize", "center", "top":
            windowAction(rawCmd, extra: args)

        case "internal":
            runInternal(args.first ?? "", Array(args.dropFirst()))
        case "exit": NSApp.terminate(nil)
        case "pause": controller?.togglePause()
        case "reload": controller?.reloadConfig()
        case "settings": controller?.showSettings()
        case "config": controller?.openConfigFile()
        case "delay": usleep(UInt32(max(0, Int(args.first ?? "100") ?? 100)) * 1000)
        case "print":
            Log.write("[action] \(args.joined(separator: " "))")
        case "showtips":
            let text = args.joined(separator: " ")
            DispatchQueue.main.async { self.controller?.showTip(text) }
        case "tempstr":
            if args.count >= 1 { temp["value"] = args[0] }

        case "screenshot", "screenshothq", "snapshot":
            screenshot(mode: args.first ?? "ToClipboard", extra: Array(args.dropFirst()))
        case "volume":
            volume(args.first ?? "+5")
        case "brightness":
            brightness(args.first ?? "+5")
        case "missioncontrol":
            missionControl()

        case "algorithm":
            algorithm(args)
        case "icon", "clipboardmenu", "exclude", "hidetray", "showtray", "toggletray", "closesimilar":
            Log.write("action \(rawCmd) 在 macOS 版暂不支持，已跳过")
        default:
            Log.write("unknown action: \(rawCmd)")
        }
    }

    // MARK: - 键盘

    private static let keyCodes: [String: CGKeyCode] = [
        "A": 0x00, "S": 0x01, "D": 0x02, "F": 0x03, "H": 0x04, "G": 0x05, "Z": 0x06, "X": 0x07,
        "C": 0x08, "V": 0x09, "B": 0x0B, "Q": 0x0C, "W": 0x0D, "E": 0x0E, "R": 0x0F, "Y": 0x10,
        "T": 0x11, "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16, "5": 0x17, "9": 0x19,
        "7": 0x1A, "8": 0x1C, "0": 0x1D, "O": 0x1F, "U": 0x20, "I": 0x22, "P": 0x23, "L": 0x25,
        "J": 0x26, "K": 0x28, "N": 0x2D, "M": 0x2E,
        "RETURN": 0x24, "ENTER": 0x24, "TAB": 0x30, "SPACE": 0x31,
        "BACKSPACE": 0x33, "BS": 0x33, "DELETE": 0x33, "DEL": 0x33, "FORWARDDELETE": 0x75,
        "ESCAPE": 0x35, "ESC": 0x35,
        "LEFT": 0x7B, "RIGHT": 0x7C, "DOWN": 0x7D, "UP": 0x7E,
        "HOME": 0x73, "END": 0x77, "PAGEUP": 0x74, "PAGEDOWN": 0x79, "PRIOR": 0x74, "NEXT": 0x79,
        "F1": 0x7A, "F2": 0x78, "F3": 0x63, "F4": 0x76, "F5": 0x60, "F6": 0x61, "F7": 0x62,
        "F8": 0x64, "F9": 0x65, "F10": 0x6D, "F11": 0x67, "F12": 0x6F,
        "MINUS": 0x1B, "EQUAL": 0x18, "LEFTBRACKET": 0x21, "RIGHTBRACKET": 0x1E,
        "BACKSLASH": 0x2A, "SEMICOLON": 0x29, "QUOTE": 0x27, "COMMA": 0x2B,
        "PERIOD": 0x2F, "SLASH": 0x2C, "GRAVE": 0x32,
        // 直接写符号也认，方便输入 "Cmd+[" 这类 macOS 常用组合
        "-": 0x1B, "=": 0x18, "[": 0x21, "]": 0x1E, "\\": 0x2A,
        ";": 0x29, "'": 0x27, ",": 0x2B, ".": 0x2F, "/": 0x2C, "`": 0x32
    ]

    static func keyCode(for key: String) -> CGKeyCode? {
        keyCodes[key.uppercased()]
    }

    private static let displayNames: [CGKeyCode: String] = [
        0x24: "Return", 0x30: "Tab", 0x31: "Space", 0x33: "Delete", 0x35: "Esc",
        0x75: "Del", 0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑",
        0x73: "Home", 0x77: "End", 0x74: "PgUp", 0x79: "PgDn",
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6",
        0x62: "F7", 0x64: "F8", 0x65: "F9", 0x6D: "F10", 0x67: "F11", 0x6F: "F12",
        0x37: "Cmd", 0x3A: "Opt", 0x3B: "Ctrl", 0x38: "Shift", 0x3C: "Shift",
        0x39: "CapsLock", 0x1B: "-", 0x18: "=", 0x21: "[", 0x1E: "]", 0x2A: "\\",
        0x29: ";", 0x27: "'", 0x2B: ",", 0x2F: ".", 0x2C: "/", 0x32: "`"
    ]

    static func name(for code: CGKeyCode) -> String? {
        if let n = displayNames[code] { return n }
        for (name, c) in keyCodes where c == code && name.count == 1 {
            return name
        }
        return nil
    }

    /// Windows 上常见组合键在 macOS 上的合理对应
    private static let comboAliases: [String: String] = [
        "ALT+F4": "CMD+W",
        "ALT+LEFT": "CMD+[",
        "ALT+RIGHT": "CMD+]",
        "ALT+TAB": "CMD+TAB",
        "WIN+D": "FN+F11",
        "WIN+E": "CMD+N",
        "WIN+TAB": "CTRL+UP",
        "WIN": "CMD+SPACE",
        "F5": "CMD+R",
        "CTRL+F5": "CMD+SHIFT+R",
        "SHIFT+F5": "CMD+SHIFT+R",
        "CTRL+SHIFT+T": "CMD+SHIFT+T",
        "CTRL+SHIFT+N": "CMD+SHIFT+N",
        "CTRL+SHIFT+ESC": "ALT+CMD+ESC",
        "PRINTSCREEN": "CMD+SHIFT+3",
        "ALT+PRINTSCREEN": "CMD+SHIFT+4",
        "CTRL+C": "CMD+C",
        "CTRL+V": "CMD+V",
        "CTRL+X": "CMD+X",
        "CTRL+Z": "CMD+Z",
        "CTRL+A": "CMD+A",
        "CTRL+S": "CMD+S",
        "CTRL+F": "CMD+F",
        "CTRL+P": "CMD+P",
        "CTRL+W": "CMD+W",
        "CTRL+T": "CMD+T",
        "CTRL+N": "CMD+N",
        "CTRL+Q": "CMD+Q",
        "CTRL+R": "CMD+R"
    ]

    /// 把 macOS 的符号写法展开成 "CMD+/ALT+/..." 形式：
    /// "⌘R" / "⌥⌘P" / "⌃⇧Tab" 都能用，不必强制加号。
    static func normalizeMacSymbols(_ spec: String) -> String {
        var s = spec
        s = s.replacingOccurrences(of: "⌘", with: "CMD+")
        s = s.replacingOccurrences(of: "⌥", with: "ALT+")
        s = s.replacingOccurrences(of: "⌃", with: "CTRL+")
        s = s.replacingOccurrences(of: "⇧", with: "SHIFT+")
        while s.contains("++") { s = s.replacingOccurrences(of: "++", with: "+") }
        if s.hasPrefix("+") { s.removeFirst() }
        return s
    }

    func sendKeys(_ raw: String, keyDown: Bool, keyUp: Bool) {
        var spec = raw.trimmingCharacters(in: .whitespaces)
        guard !spec.isEmpty else { return }
        spec = spec.replacingOccurrences(of: " ", with: "")
        spec = Self.normalizeMacSymbols(spec)
        if let alias = Self.comboAliases[spec.uppercased()] {
            spec = Self.normalizeMacSymbols(alias)
        }

        let tokens = spec.split(separator: "+").map { String($0).uppercased() }
        guard !tokens.isEmpty else { return }

        var flags: CGEventFlags = []
        var keyToken: String?

        for token in tokens {
            switch token {
            case "CTRL", "CONTROL", "⌃": flags.insert(.maskControl)
            case "ALT", "OPTION", "⌥": flags.insert(.maskAlternate)
            case "SHIFT", "⇧": flags.insert(.maskShift)
            case "CMD", "COMMAND", "WIN", "META", "⌘", "SUPER": flags.insert(.maskCommand)
            case "FN", "FUNCTION": flags.insert(.maskSecondaryFn)
            default: keyToken = token
            }
        }

        guard let key = keyToken, !key.isEmpty else {
            // 仅修饰键
            if let f = flagsToKeyCode(flags) {
                post(keyCode: f, flags: flags, down: keyDown, up: keyUp)
            }
            return
        }

        if let code = Self.keyCodes[key] {
            post(keyCode: code, flags: flags, down: keyDown, up: keyUp)
            return
        }

        // 单字符（支持中文等多字节字符）
        if key.count == 1 {
            postUnicode(String(key), flags: flags, down: keyDown, up: keyUp)
            return
        }

        Log.write("SendKeys 不支持按键: \(key)")
    }

    private func flagsToKeyCode(_ flags: CGEventFlags) -> CGKeyCode? {
        if flags.contains(.maskCommand) { return 0x37 }
        if flags.contains(.maskAlternate) { return 0x3A }
        if flags.contains(.maskControl) { return 0x3B }
        if flags.contains(.maskShift) { return 0x38 }
        return nil
    }

    private func post(keyCode: CGKeyCode, flags: CGEventFlags, down: Bool, up: Bool) {
        let src = CGEventSource(stateID: .hidSystemState)
        if down, let e = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true) {
            e.flags = flags
            e.setIntegerValueField(.eventSourceUserData, value: GestureEngine.magic)
            e.post(tap: .cghidEventTap)
        }
        if up, let e = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false) {
            e.flags = flags
            e.setIntegerValueField(.eventSourceUserData, value: GestureEngine.magic)
            e.post(tap: .cghidEventTap)
        }
    }

    private func postUnicode(_ text: String, flags: CGEventFlags, down: Bool, up: Bool) {
        let utf16 = Array(text.utf16)
        guard !utf16.isEmpty else { return }
        let src = CGEventSource(stateID: .hidSystemState)
        for isDown in (down ? [true] : []) + (up ? [false] : []) {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: isDown) else { continue }
            e.flags = flags
            e.setIntegerValueField(.eventSourceUserData, value: GestureEngine.magic)
            utf16.withUnsafeBufferPointer { buf in
                e.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: buf.baseAddress)
            }
            e.post(tap: .cghidEventTap)
        }
    }

    // MARK: - 进程 / 应用

    private func execute(_ command: String) {
        var cmd = command.replacingOccurrences(of: "%clipboard%", with: NSPasteboard.general.string(forType: .string) ?? "")
        cmd = cmd.replacingOccurrences(of: "%value%", with: temp["value"] ?? "")
        guard !cmd.isEmpty else { return }

        if cmd.hasPrefix("http://") || cmd.hasPrefix("https://") {
            if let url = URL(string: cmd) { NSWorkspace.shared.open(url) }
            return
        }
        let expanded = (cmd as NSString).expandingTildeInPath
        if FileManager.default.fileExists(atPath: expanded) {
            NSWorkspace.shared.open(URL(fileURLWithPath: expanded))
            return
        }
        runShell(cmd)
    }

    private func runShell(_ command: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", command]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { Log.write("执行命令失败: \(command) -> \(error)") }
    }

    private func activate(_ name: String) {
        guard !name.isEmpty else { return }
        let target = name.lowercased()
        let apps = NSWorkspace.shared.runningApplications
        if let app = apps.first(where: { ($0.localizedName ?? "").lowercased() == target })
            ?? apps.first(where: { ($0.localizedName ?? "").lowercased().contains(target) })
            ?? apps.first(where: { ($0.bundleURL?.lastPathComponent.lowercased() ?? "").contains(target) }) {
            app.activate(options: [.activateAllWindows])
            return
        }
        // 尝试按名字启动
        runShell("open -a \"\(name)\"")
    }

    private func setClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    // MARK: - 鼠标

    private func moveMouse(_ args: [String]) {
        guard args.count >= 2, let x = Double(args[0]), let y = Double(args[1]) else { return }
        let src = CGEventSource(stateID: .hidSystemState)
        CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)?
            .post(tap: .cghidEventTap)
    }

    private func click(_ args: [String]) {
        let pos = CGEvent(source: nil)?.location ?? .zero
        let src = CGEventSource(stateID: .hidSystemState)
        let button: CGMouseButton = .left
        CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: pos, mouseButton: button)?
            .post(tap: .cghidEventTap)
        usleep(30_000)
        CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: pos, mouseButton: button)?
            .post(tap: .cghidEventTap)
    }

    // MARK: - 窗口（辅助功能 API）

    private func focusedWindow() -> AXUIElement? {
        guard let app = NSWorkspace.shared.frontmostApplication else {
            Log.write("focusedWindow: 没有前台应用")
            return nil
        }
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        var winRef: CFTypeRef?
        let st = AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &winRef)
        guard st == .success, let winRef else {
            Log.write("focusedWindow: \(app.localizedName ?? "?") 取窗口失败 status=\(st.rawValue)")
            return nil
        }
        return unsafeBitCast(winRef, to: AXUIElement.self)
    }

    /// 原版行为：窗口动作作用于鼠标指针所在的窗口，而不是当前前台窗口
    private static let windowRoles: Set<String> = [kAXWindowRole, kAXSheetRole, "AXDialog"]

    private func windowUnderCursor() -> AXUIElement? {
        let pt = CGEvent(source: nil)?.location ?? .zero
        let system = AXUIElementCreateSystemWide()
        var ref: AXUIElement?
        let st = AXUIElementCopyElementAtPosition(system, Float(pt.x), Float(pt.y), &ref)
        guard st == .success, let ref else {
            Log.write("windowUnderCursor: 取 \(pt) 失败 status=\(st.rawValue)")
            return nil
        }
        var el = ref
        // 逐级向上找窗口角色。层级上限给到 32：WebView / Electron 的元素树很深，
        // 原来的 16 层在部分应用里还没爬到窗口就放弃了。
        for _ in 0..<32 {
            var roleRef: CFTypeRef?
            let role = (AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &roleRef) == .success)
                ? (roleRef as? String) : nil

            if let role, Self.windowRoles.contains(role) { return el }
            if role == kAXApplicationRole { break } // 到应用节点，说明光标在桌面或菜单栏

            // 元素自己能报出所属窗口比逐级上溯更稳，先试这条路
            var winRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXWindowAttribute as CFString, &winRef) == .success,
               let winRef {
                let w = unsafeBitCast(winRef, to: AXUIElement.self)
                var wr: CFTypeRef?
                if AXUIElementCopyAttributeValue(w, kAXRoleAttribute as CFString, &wr) == .success,
                   let wr, Self.windowRoles.contains(wr as? String ?? "") {
                    return w
                }
            }

            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parentRef else { break }
            el = unsafeBitCast(parentRef, to: AXUIElement.self)
        }
        return nil
    }

    private func windowAction(_ name: String, extra: [String]) {
        // AX API 不是线程安全的：动作在后台队列执行，必须切回主线程。
        // 用 async 而不是 sync：退出时 restoreDisplayIfNeeded 会在主线程 queue.sync，
        // 若此处再 main.sync 就会互相等待造成死锁。窗口动作本身是「即发即忘」，
        // 动作之间已有 100ms 间隔，异步执行不影响顺序语义。
        if Thread.isMainThread {
            performWindowAction(name, extra: extra)
        } else {
            DispatchQueue.main.async { self.performWindowAction(name, extra: extra) }
        }
    }

    private func performWindowAction(_ name: String, extra: [String]) {
        guard let win = windowUnderCursor() ?? focusedWindow() else {
            Log.write("窗口动作 \(name) 失败：找不到目标窗口")
            return
        }
        Log.write("窗口动作 \(name) → \(appName(of: win))")
        var pos = CGPoint.zero
        var size = CGSize.zero
        readFrame(win, pos: &pos, size: &size)

        // 用窗口中心判断它所在的屏幕：多显示器时要铺满自己那块屏，而不是主屏
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 900
        let centerCocoa = CGPoint(x: pos.x + size.width / 2, y: primaryHeight - (pos.y + size.height / 2))
        let screen = NSScreen.screens.first { GestureEngine.screenFrameContains(centerCocoa, in: $0.frame) }
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        // Cocoa(左下原点) → AX(左上原点)
        let axVisible = CGRect(x: visible.minX, y: primaryHeight - visible.maxY,
                               width: visible.width, height: visible.height)

        switch name.lowercased() {
        case "maximize":
            // 最大化 / 再次触发还原（用户要的 / UP toggle）：
            // 只有「本程序最大化过」且当前仍精确铺满的窗口才还原，
            // 这样系统本来就最大化的窗口不会被误判成“放大变缩小”。
            let wid = windowID(win)
            // 部分 App 会把自己“贴边”后微调几个点，留 8pt 容差，保证第二次 / UP 能稳定还原
            let alreadyMax = abs(pos.x - axVisible.minX) <= 8 && abs(pos.y - axVisible.minY) <= 8
                && abs(size.width - axVisible.width) <= 8 && abs(size.height - axVisible.height) <= 8

            if Self.shouldRestoreOnMaximize(alreadyMax: alreadyMax,
                                            maximizedByUs: maximizedByUs.contains(wid),
                                            hasSavedFrame: savedWindowFrames[wid] != nil),
               let saved = savedWindowFrames[wid] {
                unminimize(win)
                let ok = setFrame(win, position: saved.0, size: saved.1)
                savedWindowFrames.removeValue(forKey: wid)
                maximizedByUs.remove(wid)
                Log.write("窗口动作 maximize → 再次触发，还原到放大前 \(ok ? "成功" : "失败")")
                return
            }

            unminimize(win) // 最小化的窗口先恢复，否则 setFrame 改了尺寸也还在 Dock 里
            if !alreadyMax {
                // 记录放大前尺寸，供下一次 / UP 还原
                savedWindowFrames[wid] = (pos, size)
                maximizedByUs.insert(wid)
                if savedWindowFrames.count > 64 {
                    savedWindowFrames.removeAll(keepingCapacity: true)
                    maximizedByUs.removeAll(keepingCapacity: true)
                }
            }
            let ok = setFrame(win, position: axVisible.origin, size: axVisible.size)
            Log.write("窗口动作 maximize \(ok ? "成功" : "失败") origin=\(axVisible.origin) size=\(axVisible.size)")
        case "restore":
            let wid = windowID(win)
            if let saved = savedWindowFrames.removeValue(forKey: wid) {
                unminimize(win)
                let ok = setFrame(win, position: saved.0, size: saved.1)
                maximizedByUs.remove(wid)
                Log.write("窗口动作 restore \(ok ? "成功" : "失败")")
            } else {
                zoom(win) // 没记录时回退到系统 zoom（绿钮）切换
                Log.write("窗口动作 restore（zoom 按钮）")
            }
        case "zoom", "toggle":
            zoom(win)
            Log.write("窗口动作 zoom（系统绿钮切换）")
        case "minimize":
            // 最小化后清掉切换状态：下次画放大应最大化，而不是还原到旧尺寸
            let wid = windowID(win)
            savedWindowFrames[wid] = nil
            maximizedByUs.remove(wid)
            let st = AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
            Log.write("窗口动作 minimize status=\(st.rawValue)")
        case "close":
            closeWindow(win)
        case "closeall":
            closeAllWindows(win)
        case "top":
            setFrame(win, position: CGPoint(x: pos.x, y: axVisible.minY), size: size)
        case "center":
            let p = CGPoint(x: axVisible.midX - size.width / 2, y: axVisible.midY - size.height / 2)
            setFrame(win, position: p, size: size)
        default:
            Log.write("未实现的窗口动作: \(name)")
        }
    }

    private func appName(of win: AXUIElement) -> String {
        var pid = pid_t(0)
        guard AXUIElementGetPid(win, &pid) == .success else { return "未知应用" }
        return NSWorkspace.shared.runningApplications
            .first(where: { $0.processIdentifier == pid })?.localizedName ?? "PID \(pid)"
    }

    private func readFrame(_ win: AXUIElement, pos: inout CGPoint, size: inout CGSize) {
        var p: CFTypeRef?, s: CFTypeRef?
        if AXUIElementCopyAttributeValue(win, kAXPositionAttribute as CFString, &p) == .success, let p {
            AXValueGetValue(unsafeBitCast(p, to: AXValue.self), .cgPoint, &pos)
        }
        if AXUIElementCopyAttributeValue(win, kAXSizeAttribute as CFString, &s) == .success, let s {
            AXValueGetValue(unsafeBitCast(s, to: AXValue.self), .cgSize, &size)
        }
    }

    @discardableResult
    private func setFrame(_ win: AXUIElement, position: CGPoint, size: CGSize) -> Bool {
        var p = position
        var s = size
        var ok = false
        if let pv = AXValueCreate(.cgPoint, &p) {
            let st = AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, pv)
            ok = st == .success
        }
        if let sv = AXValueCreate(.cgSize, &s) {
            let st = AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, sv)
            ok = ok && st == .success
        }
        return ok
    }

    /// 稳定的窗口标识，用作还原尺寸的 key（同一窗口的 AX 元素 CFHash 稳定）
    private func windowID(_ win: AXUIElement) -> Int {
        Int(bitPattern: CFHash(win))
    }

    /// 如果窗口处于最小化状态，先恢复显示
    private func unminimize(_ win: AXUIElement) {
        var v: CFTypeRef?
        if AXUIElementCopyAttributeValue(win, kAXMinimizedAttribute as CFString, &v) == .success,
           let n = v as? NSNumber, n.boolValue {
            AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
    }

    /// 触发系统绿钮（zoom）：macOS 原生的最大化/还原切换
    private func zoom(_ win: AXUIElement) {
        var btn: CFTypeRef?
        if AXUIElementCopyAttributeValue(win, kAXZoomButtonAttribute as CFString, &btn) == .success,
           let btn {
            let st = AXUIElementPerformAction(unsafeBitCast(btn, to: AXUIElement.self), kAXPressAction as CFString)
            Log.write("窗口动作 zoom status=\(st.rawValue)")
        } else {
            Log.write("窗口动作 zoom 失败：取不到 zoom 按钮")
        }
    }

    // MARK: - 关闭窗口

    /// 关闭窗口：优先按下 AX 关闭按钮（语义正确，关的是鼠标下那个窗口），
    /// 取不到/按不动时退回「激活该 App → 发 Cmd+W」。
    /// Qt / Java / 自绘标题栏 / 部分全屏窗口不暴露 AXCloseButton，只能走退路。
    /// 关闭窗口：**优先 Cmd+W**（原版语义，浏览器里关的是标签页），
    /// 只有应用对 Cmd+W 毫无反应时，才退到 AX 关闭按钮。
    ///
    /// 判定「有没有反应」用两件事：
    /// 1. 窗口是否已从应用的 AXWindows 里消失；
    /// 2. 窗口指纹（标题 + 尺寸 + 两层子元素数量）是否变化——
    ///    浏览器关标签页时窗口还在，只有界面变了，这种情况也算 Cmd+W 生效，
    ///    否则会接着按关闭按钮，把整个窗口一起关掉。
    private func closeWindow(_ win: AXUIElement) {
        // Cmd+W 只发给前台应用，先把窗口所属 App 切到前面，否则会关错 App 的窗口
        var pid = pid_t(0)
        let appWasActive = AXUIElementGetPid(win, &pid) == .success
            ? (NSRunningApplication(processIdentifier: pid)?.isActive ?? false) : false
        let app = activateApp(of: win) ?? "未知应用"
        if !appWasActive { usleep(120_000) }

        let before = windowFingerprint(win)
        sendKeys("Cmd+W", keyDown: true, keyUp: true)

        // 给应用最多 400ms 处理，关掉窗口或界面发生变化都算成功
        for _ in 0..<8 {
            usleep(50_000)
            if windowGone(win) {
                Log.write("窗口动作 close 成功（Cmd+W，窗口已关闭 · \(app)）")
                return
            }
            if windowFingerprint(win) != before {
                Log.write("窗口动作 close 成功（Cmd+W，界面已变化 · \(app)）")
                return
            }
        }

        // Cmd+W 被应用忽略：改用窗口关闭按钮
        if pressCloseButton(win) {
            Log.write("窗口动作 close 成功（Cmd+W 无效 → AX 关闭按钮 · \(app)）")
        } else {
            Log.write("窗口动作 close 失败：Cmd+W 与 AX 关闭按钮都无效 · \(app)")
        }
    }

    /// 窗口是否已经从应用的窗口列表里消失
    private func windowGone(_ win: AXUIElement) -> Bool {
        var pid = pid_t(0)
        guard AXUIElementGetPid(win, &pid) == .success else { return true }
        var ref: CFTypeRef?
        let st = AXUIElementCopyAttributeValue(win, kAXRoleAttribute as CFString, &ref)
        if st == .invalidUIElement || st == .cannotComplete { return true }
        let appEl = AXUIElementCreateApplication(pid)
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &ref) == .success,
              let list = ref as? [AXUIElement] else { return false }
        return !list.contains(where: { CFEqual($0, win) })
    }

    /// 窗口指纹：标题 + 尺寸 + 两层子元素数量，用来判断 Cmd+W 是否让界面发生了变化
    private func windowFingerprint(_ win: AXUIElement) -> String {
        var title = ""
        var ref: CFTypeRef?
        if AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &ref) == .success,
           let s = ref as? String { title = s }
        var pos = CGPoint.zero, size = CGSize.zero
        readFrame(win, pos: &pos, size: &size)
        var counts: [Int] = []
        if let kids = axChildren(win) {
            counts.append(kids.count)
            for k in kids.prefix(16) {
                counts.append(axChildren(k)?.count ?? -1)
            }
        }
        return "\(title)|\(Int(size.width))x\(Int(size.height))|\(counts)"
    }

    private func axChildren(_ el: AXUIElement) -> [AXUIElement]? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &ref) == .success else { return nil }
        return ref as? [AXUIElement]
    }

    /// 关闭该 App 的所有普通窗口（原版 Closesimilar 的替代做法）
    private func closeAllWindows(_ win: AXUIElement) {
        var pid = pid_t(0)
        guard AXUIElementGetPid(win, &pid) == .success else { return }
        let appEl = AXUIElementCreateApplication(pid)
        var listRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &listRef) == .success,
              let list = listRef as? [AXUIElement] else {
            Log.write("窗口动作 closeall 失败：取不到窗口列表")
            return
        }
        var closed = 0
        for w in list where pressCloseButton(w) { closed += 1 }
        Log.write("窗口动作 closeall 关闭 \(closed)/\(list.count) 个窗口")
    }

    /// 按下窗口左上角关闭按钮；取不到、被禁用、或按下返回失败都算没成功
    @discardableResult
    private func pressCloseButton(_ win: AXUIElement) -> Bool {
        var btnRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(win, kAXCloseButtonAttribute as CFString, &btnRef) == .success,
              let btnRef else { return false }
        let btn = unsafeBitCast(btnRef, to: AXUIElement.self)

        var enabledRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(btn, kAXEnabledAttribute as CFString, &enabledRef) == .success,
           let n = enabledRef as? NSNumber, !n.boolValue {
            return false
        }
        return AXUIElementPerformAction(btn, kAXPressAction as CFString) == .success
    }

    /// 把窗口所属应用切到前台，返回应用名
    @discardableResult
    private func activateApp(of win: AXUIElement) -> String? {
        var pid = pid_t(0)
        guard AXUIElementGetPid(win, &pid) == .success,
              let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        if !app.isActive {
            if #available(macOS 14.0, *) {
                app.activate(from: .current, options: [])
            } else {
                app.activate(options: [.activateIgnoringOtherApps])
            }
        }
        return app.localizedName
    }

    // MARK: - 内部

    private func runInternal(_ name: String, _ extra: [String]) {
        switch name.lowercased() {
        case "exit": NSApp.terminate(nil)
        case "pause": controller?.togglePause()
        case "reload": controller?.reloadConfig()
        case "config": controller?.openConfigFile()
        case "settings": controller?.showSettings()
        case "delay": usleep(UInt32(max(0, Int(extra.first ?? "100") ?? 100)) * 1000)
        case "print": Log.write("[internal] \(extra.joined(separator: " "))")
        case "showtips":
            let text = extra.joined(separator: " ")
            DispatchQueue.main.async { self.controller?.showTip(text) }
        case "tempstr":
            temp["value"] = extra.first ?? ""
        default:
            Log.write("internal \(name) 暂不支持")
        }
    }

    // MARK: - 截图

    private func screenshot(mode: String, extra: [String]) {
        let m = mode.lowercased()
        let args: [String]
        switch m {
        case "tofile":
            let df = DateFormatter(); df.dateFormat = "yyyyMMdd-HHmmss"
            let path = "\(NSHomeDirectory())/Desktop/MouseInc-\(df.string(from: Date())).png"
            args = ["-x", path]
        case "stick", "pip", "ocr":
            Log.write("Screenshot \(mode) 在 macOS 版暂不支持")
            return
        default:
            args = ["-x", "-c"]
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = args
        try? p.run()
    }

    /// 任务控制：合成 Ctrl+Up / F3 在现代 macOS 上不会唤起 Mission Control，
    /// 直接启动系统自带的 Mission Control.app（与 `open -a "Mission Control"` 等价）。
    private func missionControl() {
        let url = URL(fileURLWithPath: "/System/Applications/Mission Control.app")
        guard FileManager.default.fileExists(atPath: url.path) else {
            Log.write("Mission Control.app 不存在")
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error { Log.write("Mission Control 启动失败: \(error.localizedDescription)") }
            else { Log.write("Mission Control 已启动") }
        }
    }

    /// 音量：直接发系统媒体键，让 macOS 自己调音量并显示原生 HUD。
    /// 系统音量键一步为 1/16（6.25%），与原版 ±5 的粒度接近。
    private func volume(_ op: String) {
        let upper = op.uppercased()

        if upper == "MUTE" {
            postSystemMediaKey(7) // NX_KEYTYPE_MUTE
            if store.bool("VolumeControlSound", true) {
                SoundFeedback.shared.playVolume(index: store.int("VolumeSoundIndex"))
            }
            Log.write("volume MUTE → 系统媒体键")
            return
        }

        var steps = 0
        var up = true
        if op.hasPrefix("+") || op.hasPrefix("-") {
            up = op.hasPrefix("+")
            let magnitude = abs(Int(String(op.dropFirst())) ?? 5)
            steps = max(1, Int((Float(magnitude) / 6.25).rounded()))
        } else if let absolute = Int(op) {
            let (cur, _) = systemVolume()
            let targetSteps = Int((Float(absolute) / 100 * 16).rounded())
            let curSteps = Int((cur * 16).rounded())
            steps = abs(targetSteps - curSteps)
            up = targetSteps > curSteps
        } else {
            return
        }
        guard steps > 0 else { return }

        if store.bool("VolumeControlSound", true) {
            SoundFeedback.shared.playVolume(index: store.int("VolumeSoundIndex"))
        }

        let key = up ? 0 : 1 // NX_KEYTYPE_SOUND_UP / NX_KEYTYPE_SOUND_DOWN
        for _ in 0..<steps {
            postSystemMediaKey(key)
            Thread.sleep(forTimeInterval: 0.015)
        }
        let (after, _) = systemVolume()
        Log.write("volume \(op) → \(Int(after * 100))% via 系统媒体键")
    }

    /// 编译后的二进制首次合成媒体键偶尔不被处理，先发一个哑事件初始化 HID 事件队列。
    private static let primeEventQueue: Void = {
        CGEvent(keyboardEventSource: nil, virtualKey: 55, keyDown: false)?.post(tap: .cghidEventTap)
    }()

    /// 合成 macOS 系统媒体键（NX_SYSDEFINED / subtype 8）。
    /// 这样音量、静音、亮度都由系统自己处理，并弹出系统原生 HUD。
    private func postSystemMediaKey(_ key: Int) {
        _ = Self.primeEventQueue
        func post(_ pressed: Bool) {
            let flags: NSEvent.ModifierFlags = pressed
                ? NSEvent.ModifierFlags(rawValue: 0xa00)
                : NSEvent.ModifierFlags(rawValue: 0xb00)
            let data1 = (key << 16) | (pressed ? 0xa00 : 0xb00)
            let event = NSEvent.otherEvent(with: .systemDefined,
                                           location: .zero,
                                           modifierFlags: flags,
                                           timestamp: 0,
                                           windowNumber: 0,
                                           context: nil,
                                           subtype: 8,
                                           data1: data1,
                                           data2: -1)
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
        post(true)
        post(false)
    }

    /// CoreAudio：读取默认输出设备的音量与静音状态
    private func systemVolume() -> (Float, Bool) {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                              mScope: kAudioDevicePropertyScopeOutput,
                                              mElement: kAudioObjectPropertyElementMain)
        var device: AudioDeviceID = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var defaultAddr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &defaultAddr, 0, nil,
                                         &size, &device) == noErr else { return (0.5, false) }
        var vol: Float32 = 0.5
        size = UInt32(MemoryLayout<Float32>.size)
        if AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &vol) != noErr {
            addr.mSelector = kAudioDevicePropertyVolumeScalar
            addr.mElement = 1
            guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &vol) == noErr else { return (0.5, false) }
        }
        var muted: UInt32 = 0
        var muteAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                                  mScope: kAudioDevicePropertyScopeOutput,
                                                  mElement: 1)
        var msize = UInt32(MemoryLayout<UInt32>.size)
        let hasMute = AudioObjectGetPropertyData(device, &muteAddr, 0, nil, &msize, &muted) == noErr
        return (vol, hasMute && muted != 0)
    }

    private func setSystemVolume(_ value: Float, muted: Bool) {
        var device: AudioDeviceID = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var defaultAddr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &defaultAddr, 0, nil,
                                         &size, &device) == noErr else { return }
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                              mScope: kAudioDevicePropertyScopeOutput,
                                              mElement: kAudioObjectPropertyElementMain)
        var vol = value
        let vsize = UInt32(MemoryLayout<Float32>.size)
        if AudioObjectSetPropertyData(device, &addr, 0, nil, vsize, &vol) != noErr {
            addr.mSelector = kAudioDevicePropertyVolumeScalar
            addr.mElement = 1
            AudioObjectSetPropertyData(device, &addr, 0, nil, vsize, &vol)
        }
        var m = muted ? UInt32(1) : UInt32(0)
        var muteAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                                  mScope: kAudioDevicePropertyScopeOutput,
                                                  mElement: 1)
        AudioObjectSetPropertyData(device, &muteAddr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &m)
    }

    // MARK: - 窗口最大化 toggle

    /// 只有「当前已精确铺满 + 本程序最大化过 + 有放大前尺寸」三者同时成立才还原。
    /// 少任何一个条件都继续最大化，避免系统本来就最大化时被误判成“放大变缩小”。
    static func shouldRestoreOnMaximize(alreadyMax: Bool,
                                        maximizedByUs: Bool,
                                        hasSavedFrame: Bool) -> Bool {
        alreadyMax && maximizedByUs && hasSavedFrame
    }

    // MARK: - 亮度

    /// 增量亮度的带符号步长（+5 → +0.05，-5 → -0.05）。
    /// 之前直接用 Int(op) 取值，负号被算成负步长，再被 `value - step` 反号，导致「调暗」反而变亮。
    static func brightnessDelta(_ op: String) -> CGFloat? {
        if op.hasPrefix("+") || op.hasPrefix("-") {
            let magnitude = abs(Int(op.replacingOccurrences(of: "+", with: "")) ?? 5)
            return CGFloat(op.hasPrefix("-") ? -magnitude : magnitude) / 100
        }
        return nil
    }

    /// 亮度控制：内置屏用 DisplayServices 硬件调光；外接屏用 gamma 软件调光。
    /// 参数与音量一致：+5 / -5 / 0~100（绝对值）。
    private func brightness(_ op: String) {
        typealias SetB = @convention(c) (CGDirectDisplayID, Float) -> Int32
        typealias GetB = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32

        let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
        let setPtr = handle.flatMap { dlsym($0, "DisplayServicesSetBrightness") }
        let getPtr = handle.flatMap { dlsym($0, "DisplayServicesGetBrightness") }
        let setHw = setPtr.map { unsafeBitCast($0, to: SetB.self) }
        let getHw = getPtr.map { unsafeBitCast($0, to: GetB.self) }

        var displays: [CGDirectDisplayID] = []
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetOnlineDisplayList(count, &displays, &count)

        func normalized(_ value: Float) -> Float {
            if let delta = Self.brightnessDelta(op) {
                return min(1, max(0.05, value + Float(delta)))
            }
            if let absolute = Int(op) { return min(1, max(0.05, Float(absolute) / 100)) }
            return value
        }

        var anyHardware = false
        for d in displays {
            if let getHw, let setHw {
                var cur: Float = -1
                let st = getHw(d, &cur)
                if st == 0 && cur >= 0 {
                    let target = normalized(cur)
                    let rst = setHw(d, target)
                    if rst == 0 { anyHardware = true; continue }
                }
            }
            // 软件 gamma：缩小 max 相当于降低亮度，保持 gamma 与 min 不变
            var rMin: Float = 0, rMax: Float = 1, rGam: Float = 1
            var gMin: Float = 0, gMax: Float = 1, gGam: Float = 1
            var bMin: Float = 0, bMax: Float = 1, bGam: Float = 1
            CGGetDisplayTransferByFormula(d, &rMin, &rMax, &rGam, &gMin, &gMax, &gGam, &bMin, &bMax, &bGam)
            let cur = Double((rMax + gMax + bMax) / 3)
            var target: Double
            if let delta = Self.brightnessDelta(op) {
                target = cur + Double(delta)
            } else if let absolute = Int(op) {
                target = Double(absolute) / 100
            } else {
                continue
            }
            target = min(1, max(0.1, target))
            let v = Float(target)
            let st = CGSetDisplayTransferByFormula(d, rMin, v, rGam, gMin, v, gGam, bMin, v, bGam)
            if st == .success {
                usedSoftwareBrightness = true
            } else {
                Log.write("亮度 gamma 调节失败 display=\(d) status=\(st.rawValue)")
            }
        }
        Log.write("亮度调节 \(op) 应用显示器 \(displays.count) 个\(anyHardware ? "（硬件+软件）" : "（软件 gamma）")")
    }

    // MARK: - 算法

    private func algorithm(_ args: [String]) {
        guard args.count >= 2 else { return }
        let op = args[0].lowercased()
        let input = args[1]
        let result: String?
        switch op {
        case "b64encode": result = Data(input.utf8).base64EncodedString()
        case "b64decode":
            if let d = Data(base64Encoded: input) { result = String(data: d, encoding: .utf8) } else { result = nil }
        case "urlencode":
            result = input.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
        case "urldecode":
            result = input.removingPercentEncoding
        case "md5":
            result = md5(input)
        case "sha1":
            result = Insecure.SHA1.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
        case "sha256":
            result = SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
        default:
            result = nil
        }
        if let result {
            temp["value"] = result
            setClipboard(result)
        }
    }

    private func md5(_ s: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(s.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
