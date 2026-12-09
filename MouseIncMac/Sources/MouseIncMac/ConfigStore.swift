import Foundation

/// 配置仓库：以「原始 JSON 字典」为中心，保证未知字段在保存时不会丢失，
/// 与 Windows 版 MouseInc.json 的结构保持一致。
final class ConfigStore {
    private(set) var root: [String: Any] = [:]
    private(set) var rawText: String = ""
    let fileURL: URL
    var onChange: (() -> Void)?
    /// 配置会被两条线程同时访问：网络线程保存设置、事件 Tap 线程读取手势。
    /// Swift 字典并发读写会崩溃，所以全部读写都过这把递归锁（读方法内部可能互相调用）。
    private let lock = NSRecursiveLock()

    init() {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MouseIncMac", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("MouseInc.json")
    }

    // MARK: - 载入 / 保存

    func load() {
        let fm = FileManager.default
        var loaded = false
        if fm.fileExists(atPath: fileURL.path),
           let text = try? String(contentsOf: fileURL, encoding: .utf8),
           let data = text.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            lock.lock()
            root = obj
            rawText = text
            migrateLegacyNamesLocked()
            migrateAddDefaultGesturesLocked()
            migrateCloseGestureLocked()
            migrateBrowserCmdWLocked()
            lock.unlock()
            loaded = true
            Log.write("config loaded: \(fileURL.path) (\(text.count) bytes)")
        }
        if !loaded {
            Log.write("config missing, writing defaults")
            resetToDefaults(writeToDisk: true)
        }
    }

    func resetToDefaults(writeToDisk: Bool) {
        lock.lock()
        rawText = DefaultConfig.json
        root = (try? JSONSerialization.jsonObject(with: DefaultConfig.json.data(using: .utf8)!) as? [String: Any]) ?? [:]
        if writeToDisk { writeRaw() }
        lock.unlock()
        onChange?()
    }

    /// 设置界面通过 WebSocket 提交的 beautified JSON 字符串
    @discardableResult
    func apply(text: String) -> Bool {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            Log.write("apply config failed: invalid json")
            return false
        }
        lock.lock()
        root = obj
        rawText = text
        writeRaw()
        lock.unlock()
        onChange?()
        Log.write("config saved by settings UI")
        return true
    }

    /// 调用方需已持有 lock
    private func writeRaw() {
        guard let data = rawText.data(using: .utf8) else { return }
        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            Log.write("write config failed: \(error)")
        }
    }

    /// 早期 Mac 版把 Maximize 当切换动作，名称写成「最大化/恢复」；
    /// 现在 Maximize 固定幂等最大化，恢复由独立的 Restore 动作负责，
    /// 避免界面提示和实际行为不一致。
    private func migrateLegacyNamesLocked() {
        guard var list = root["MatchGlobal"] as? [[String: Any]] else { return }
        var changed = false
        for i in list.indices {
            guard let sign = list[i]["Sign"] as? String, sign == "/ UP",
                  let name = list[i]["Name"] as? String,
                  name.contains("恢复") else { continue }
            list[i]["Name"] = "窗口最大化"
            changed = true
        }
        guard changed else { return }
        root["MatchGlobal"] = list
        // 同步写回磁盘，避免下次又提示旧名称
        if let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            rawText = text
            writeRaw()
        }
        Log.write("配置迁移：斜上窗口动作名称改为「窗口最大化」")
    }

    /// 默认配置的解析结果，迁移时用来取默认行
    private static let parsedDefault: [String: Any] = {
        guard let data = DefaultConfig.json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }()

    /// 补齐新版内置手势（U 型刷新）。
    /// 用 `MacGestureRev` 标记，只补一次：用户之后在界面里删掉，也不会每次启动又冒出来。
    private func migrateAddDefaultGesturesLocked() {
        let rev = (root["MacGestureRev"] as? Int) ?? 0
        guard rev < 2 else { return }

        let target = "DOWN-RIGHT-UP"
        var list = root["MatchGlobal"] as? [[String: Any]] ?? []
        if !list.contains(where: { ($0["Sign"] as? String)?.uppercased() == target }),
           let defRow = (Self.parsedDefault["MatchGlobal"] as? [[String: Any]])?
            .first(where: { ($0["Sign"] as? String)?.uppercased() == target }) {
            // 插在「刷新」（UP-DOWN）后面，设置界面里两项挨着
            let anchor = list.firstIndex { ($0["Sign"] as? String)?.uppercased() == "UP-DOWN" }
            list.insert(defRow, at: anchor.map { $0 + 1 } ?? list.count)
            root["MatchGlobal"] = list
        }

        var gestures = root["Gestures"] as? [[String: Any]] ?? []
        if !gestures.contains(where: { ($0["Sign"] as? String)?.uppercased() == target }),
           let defShape = (Self.parsedDefault["Gestures"] as? [[String: Any]])?
            .first(where: { ($0["Sign"] as? String)?.uppercased() == target }) {
            gestures.append(defShape)
            root["Gestures"] = gestures
        }

        root["MacGestureRev"] = 2
        if let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            rawText = text
            writeRaw()
        }
        Log.write("配置迁移：新增 U 型手势（下→右→上）→ 刷新页面")
    }

    /// 老配置里「关闭窗口」是 `SendKeys Cmd+W`，但 Cmd+W 发给前台应用，
    /// 有些应用压根不绑这个快捷键（Qt/Java/自绘窗口），于是「没反应」。
    /// 改成 `Window Close`：走 AX 关闭按钮，失败再退回 Cmd+W。只做一次（MacCloseRev）。
    private func migrateCloseGestureLocked() {
        let rev = (root["MacCloseRev"] as? Int) ?? 0
        guard rev < 1 else { return }
        var rows = (root["MatchGlobal"] as? [[String: Any]]) ?? []
        var changed = false
        for i in rows.indices {
            guard let sign = rows[i]["Sign"] as? String,
                  sign.uppercased().replacingOccurrences(of: " ", with: "") == "DOWN-RIGHT",
                  let name = rows[i]["Name"] as? String, name.contains("关闭窗口"),
                  Self.isPlainCmdW(rows[i]["Actions"]) else { continue }
            rows[i]["Actions"] = [["Window", "Close"]]
            changed = true
        }
        root["MacCloseRev"] = 1
        if changed {
            root["MatchGlobal"] = rows
            Log.write("配置迁移：「关闭窗口」由 Cmd+W 改为 Window Close（更可靠）")
        }
        if let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            rawText = text
            writeRaw()
        }
    }

    /// 浏览器里 `Cmd+W` 关的是标签页，而 `Window Close` 按的是窗口关闭按钮（会关掉整个窗口）。
    /// 所以把「关标签页 → Cmd+W」补进「自定义匹配 / 浏览器」这组特殊动作里，
    /// 只有这组应用用 Cmd+W，其它应用仍然走默认的 Window Close。用 `MacCmdWRev` 只补一次。
    private func migrateBrowserCmdWLocked() {
        let rev = (root["MacCmdWRev"] as? Int) ?? 0
        guard rev < 1 else { return }

        guard let defaultGroup = (Self.parsedDefault["MatchCustom"] as? [[String: Any]])?
            .first(where: { ($0["Name"] as? String)?.contains("浏览器") == true }),
              let defaultList = defaultGroup["List"] as? [[String: Any]],
              let defaultMatch = defaultGroup["Match"] as? [String],
              let closeRow = defaultList.first(where: { ($0["Sign"] as? String) == "DOWN-RIGHT" })
        else { return }

        var groups = (root["MatchCustom"] as? [[String: Any]]) ?? []
        var changed = false

        // 找「浏览器」组；老配置里没有这组时直接整组补上
        var index = groups.firstIndex { g in
            (g["Name"] as? String)?.contains("浏览器") == true
                || ((g["Match"] as? [String])?.contains("Safari") ?? false)
        }
        if index == nil {
            groups.append(defaultGroup)
            index = groups.count - 1
            changed = true
        }
        guard let i = index else { return }

        var group = groups[i]

        // 1. 补「关闭标签页 → Cmd+W」；已存在同名符号就尊重用户的设置
        var list = (group["List"] as? [[String: Any]]) ?? []
        if !list.contains(where: { ($0["Sign"] as? String)?.uppercased() == "DOWN-RIGHT" }) {
            list.insert(closeRow, at: 0)
            group["List"] = list
            changed = true
        }

        // 2. 补新版内置的浏览器名与 bundle id，只加缺的
        var match = (group["Match"] as? [String]) ?? []
        let existing = Set(match.map { $0.lowercased() })
        let missing = defaultMatch.filter { !existing.contains($0.lowercased()) }
        if !missing.isEmpty {
            match.append(contentsOf: missing)
            group["Match"] = match
            changed = true
        }

        groups[i] = group
        root["MatchCustom"] = groups
        root["MacCmdWRev"] = 1

        if changed {
            Log.write("配置迁移：「自定义匹配 / 浏览器」新增「关闭标签页 → Cmd+W」")
        }
        if let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            rawText = text
            writeRaw()
        }
    }

    /// 判断动作是否只有一条 `SendKeys Cmd+W`
    static func isPlainCmdW(_ actions: Any?) -> Bool {
        guard let list = actions as? [Any], list.count == 1,
              let first = list.first as? [Any], first.count == 2,
              let cmd = first[0] as? String, cmd.lowercased() == "sendkeys",
              let key = first[1] as? String else { return false }
        var s = key.uppercased()
            .replacingOccurrences(of: "COMMAND", with: "CMD")
            .replacingOccurrences(of: "⌘", with: "CMD+")   // ⌘W → CMD+W
            .replacingOccurrences(of: " ", with: "")
        s = s.replacingOccurrences(of: "CMD++", with: "CMD+")
        return s == "CMD+W"
    }

    // MARK: - 给设置界面的负载

    /// 与原版 WebSocket 协议一致：{ cfg, gestures, version, admin }
    func payload() -> [String: Any] {
        lock.lock()
        var cfg = root
        lock.unlock()
        // 版本兼容：老配置缺少的段落补齐
        if cfg["OcrService"] == nil { cfg["OcrService"] = 0 }
        if cfg["HotCorner"] == nil, let hc = DefaultConfig.hotCorner {
            cfg["HotCorner"] = hc
        }
        return [
            "cfg": cfg,
            "gestures": GesturePreview.map(for: cfg),
            "version": Version.string,
            "admin": 0
        ]
    }

    // MARK: - 读取工具

    func dict(_ key: String) -> [String: Any]? {
        lock.lock(); defer { lock.unlock() }
        return root[key] as? [String: Any]
    }

    func bool(_ key: String, _ fallback: Bool = false) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return root[key] as? Bool ?? fallback
    }

    func int(_ key: String, _ fallback: Int = 0) -> Int {
        lock.lock(); defer { lock.unlock() }
        if let n = root[key] as? Int { return n }
        if let n = root[key] as? Double { return Int(n) }
        if let s = root[key] as? String, let n = Int(s) { return n }
        return fallback
    }

    func string(_ key: String, _ fallback: String = "") -> String {
        lock.lock(); defer { lock.unlock() }
        return root[key] as? String ?? fallback
    }

    /// 支持 "MouseGesture.Open" 这种点号路径
    func value(_ path: String) -> Any? {
        lock.lock(); defer { lock.unlock() }
        var cur: Any? = root
        for part in path.split(separator: ".") {
            guard let d = cur as? [String: Any] else { return nil }
            cur = d[String(part)]
        }
        return cur
    }

    func boolValue(_ path: String, _ fallback: Bool = false) -> Bool {
        if let b = value(path) as? Bool { return b }
        if let n = value(path) as? NSNumber { return n.boolValue }
        return fallback
    }

    func intValue(_ path: String, _ fallback: Int = 0) -> Int {
        if let n = value(path) as? NSNumber { return n.intValue }
        if let s = value(path) as? String, let n = Int(s) { return n }
        return fallback
    }

    func array(_ key: String) -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        return root[key] as? [[String: Any]] ?? []
    }

    /// 字符串数组（如 ExcludeList），避免外部直接摸 root
    func stringArray(_ key: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        return root[key] as? [String] ?? []
    }
}

enum Version {
    static let string = "3.0.3-mac"
}

// MARK: - 默认配置

enum DefaultConfig {
    static let json = """
{
    "MouseGesture": {
        "Open": true,
        "StartDistance": 10,
        "Timeout": 1000,
        "RestoreEvent": false,
        "AddMode": false,
        "RandColor": false,
        "FailColor": "#CAD0D3",
        "DrawColor": "#E47542",
        "DrawResult": true,
        "DrawTrace": true,
        "TraceWidth": 3,
        "FontSize": 22,
        "Offset": 48,
        "TraceArrow": true,
        "Sensitive": 50,
        "WheelSwitch": false
    },
    "WheelEdge": {
        "Open": true,
        "EdgeWidth": 6,
        "Throttle": 60,
        "Left": {
            "Valid": true,
            "Name": "调节音量",
            "UpActions": [["Volume", "+5"]],
            "DownActions": [["Volume", "-5"]],
            "PressActions": [["Volume", "Mute"]]
        },
        "Top": {
            "Valid": true,
            "Name": "切换标签页",
            "UpActions": [["SendKeys", "Ctrl+Shift+Tab"]],
            "DownActions": [["SendKeys", "Ctrl+Tab"]],
            "PressActions": []
        },
        "Right": {
            "Valid": true,
            "Name": "调节亮度",
            "UpActions": [["Brightness", "+5"]],
            "DownActions": [["Brightness", "-5"]],
            "PressActions": []
        },
        "Bottom": {
            "Valid": true,
            "Name": "调度中心",
            "UpActions": [["MissionControl", ""]],
            "DownActions": [["MissionControl", ""]],
            "PressActions": []
        }
    },
    "HotCorner": {
        "Open": false,
        "TopLeft": {
            "Valid": true,
            "Name": "调度中心",
            "Actions": [["MissionControl", ""]]
        },
        "TopRight": {
            "Valid": false,
            "Name": "通知中心",
            "Actions": []
        },
        "BottomLeft": {
            "Valid": false,
            "Name": "",
            "Actions": []
        },
        "BottomRight": {
            "Valid": true,
            "Name": "显示桌面",
            "Actions": [["SendKeys", "Fn+F11"]]
        }
    },
    "ClipboardManager": {
        "Open": false,
        "Menu": []
    },
    "Keycast": {
        "Open": false,
        "IgnoreSingle": false,
        "X": 40,
        "Y": 84,
        "Space": 50,
        "FontSize": 32,
        "Fade": 5,
        "TextColor": "#FFFFFF",
        "TextShadowColor": "#141414",
        "BackgroundColor": "#353535"
    },
    "AltDrag": true,
    "WheelAltControl": true,
    "VolumeControlSound": true,
    "KeySound": false,
    "ShowIme": false,
    "QuickJump": false,
    "IgnoreFullScreen": false,
    "ShowTrayIcon": true,
    "CapsLockLed": false,
    "CapsUnlock": false,
    "WheelThrough": false,
    "WheelNatural": false,
    "AutoClip": false,
    "FastPaste": false,
    "Administrator": false,
    "VolumeSoundIndex": 0,
    "KeySoundIndex": 0,
    "OcrService": 0,
    "Language": "auto",
    "Gestures": [
        { "Sign": "UP", "Data": [
            0, 259, 0, 227, 0, 194, 0, 162, 0, 130, 0, 97,
            0, 65, 0, 32, 0, 0
        ] },
        { "Sign": "DOWN", "Data": [
            0, 0, 0, 12, 0, 25, 0, 37, 0, 50, 0, 62,
            0, 74, 0, 87, 0, 99
        ] },
        { "Sign": "LEFT", "Data": [
            259, 0, 227, 0, 194, 0, 162, 0, 130, 0, 97, 0,
            65, 0, 32, 0, 0, 0
        ] },
        { "Sign": "RIGHT", "Data": [
            0, 0, 32, 0, 65, 0, 97, 0, 130, 0, 162, 0,
            194, 0, 227, 0, 259, 0
        ] },
        { "Sign": "\\\\ UP", "Data": [
            900, 900, 811, 811, 722, 722, 633, 633, 544, 544, 456, 456,
            367, 367, 278, 278, 189, 189, 100, 100
        ] },
        { "Sign": "\\\\ DOWN", "Data": [
            100, 100, 189, 189, 278, 278, 367, 367, 456, 456, 544, 544,
            633, 633, 722, 722, 811, 811, 900, 900
        ] },
        { "Sign": "/ UP", "Data": [
            100, 900, 189, 811, 278, 722, 367, 633, 456, 544, 544, 456,
            633, 367, 722, 278, 811, 189, 900, 100
        ] },
        { "Sign": "/ DOWN", "Data": [
            900, 100, 811, 189, 722, 278, 633, 367, 544, 456, 456, 544,
            367, 633, 278, 722, 189, 811, 100, 900
        ] },
        { "Sign": "UP-DOWN", "Data": [
            0, 259, 0, 216, 0, 173, 0, 130, 0, 86, 0, 43,
            0, 0, 0, 43, 0, 86, 0, 130, 0, 173, 0, 216,
            0, 259
        ] },
        { "Sign": "DOWN-UP", "Data": [
            0, 0, 0, 43, 0, 86, 0, 130, 0, 173, 0, 216,
            0, 259, 0, 216, 0, 173, 0, 130, 0, 86, 0, 43,
            0, 0
        ] },
        { "Sign": "LEFT-RIGHT", "Data": [
            0, 0, 43, 0, 86, 0, 130, 0, 173, 0, 216, 0,
            259, 0, 216, 0, 173, 0, 130, 0, 86, 0, 43, 0,
            0, 0
        ] },
        { "Sign": "RIGHT-LEFT", "Data": [
            259, 0, 216, 0, 173, 0, 130, 0, 86, 0, 43, 0,
            0, 0, 43, 0, 86, 0, 130, 0, 173, 0, 216, 0,
            259, 0
        ] },
        { "Sign": "UP-LEFT", "Data": [
            500, 900, 500, 786, 500, 671, 500, 557, 500, 443, 500, 329,
            500, 214, 500, 100, 443, 100, 386, 100, 329, 100, 271, 100,
            214, 100, 157, 100, 100, 100
        ] },
        { "Sign": "UP-RIGHT", "Data": [
            500, 900, 500, 786, 500, 671, 500, 557, 500, 443, 500, 329,
            500, 214, 500, 100, 557, 100, 614, 100, 671, 100, 729, 100,
            786, 100, 843, 100, 900, 100
        ] },
        { "Sign": "DOWN-LEFT", "Data": [
            500, 100, 500, 214, 500, 329, 500, 443, 500, 557, 500, 671,
            500, 786, 500, 900, 443, 900, 386, 900, 329, 900, 271, 900,
            214, 900, 157, 900, 100, 900
        ] },
        { "Sign": "DOWN-RIGHT", "Data": [
            500, 100, 500, 214, 500, 329, 500, 443, 500, 557, 500, 671,
            500, 786, 500, 900, 557, 900, 614, 900, 671, 900, 729, 900,
            786, 900, 843, 900, 900, 900
        ] },
        { "Sign": "LEFT-UP", "Data": [
            900, 500, 786, 500, 671, 500, 557, 500, 443, 500, 329, 500,
            214, 500, 100, 500, 100, 443, 100, 386, 100, 329, 100, 271,
            100, 214, 100, 157, 100, 100
        ] },
        { "Sign": "LEFT-DOWN", "Data": [
            900, 500, 786, 500, 671, 500, 557, 500, 443, 500, 329, 500,
            214, 500, 100, 500, 100, 557, 100, 614, 100, 671, 100, 729,
            100, 786, 100, 843, 100, 900
        ] },
        { "Sign": "RIGHT-UP", "Data": [
            100, 500, 214, 500, 329, 500, 443, 500, 557, 500, 671, 500,
            786, 500, 900, 500, 900, 443, 900, 386, 900, 329, 900, 271,
            900, 214, 900, 157, 900, 100
        ] },
        { "Sign": "RIGHT-DOWN", "Data": [
            100, 500, 214, 500, 329, 500, 443, 500, 557, 500, 671, 500,
            786, 500, 900, 500, 900, 557, 900, 614, 900, 671, 900, 729,
            900, 786, 900, 843, 900, 900
        ] },
        { "Sign": "UP-RIGHT-UP", "Data": [
            100, 900, 100, 833, 100, 767, 100, 700, 100, 633, 100, 567,
            100, 500, 167, 500, 233, 500, 300, 500, 367, 500, 433, 500,
            500, 500, 500, 433, 500, 367, 500, 300, 500, 233, 500, 167,
            500, 100
        ] },
        { "Sign": "DOWN-RIGHT-DOWN", "Data": [
            100, 100, 100, 167, 100, 233, 100, 300, 100, 367, 100, 433,
            100, 500, 167, 500, 233, 500, 300, 500, 367, 500, 433, 500,
            500, 500, 500, 567, 500, 633, 500, 700, 500, 767, 500, 833,
            500, 900
        ] },
        { "Sign": "DOWN-RIGHT-UP", "Data": [
            100, 100, 100, 233, 100, 367, 100, 500, 100, 633, 100, 767,
            100, 900, 233, 900, 367, 900, 500, 900, 633, 900, 767, 900,
            900, 900, 900, 767, 900, 633, 900, 500, 900, 367, 900, 233,
            900, 100
        ] },
        { "Sign": "SQUARE", "Data": [
            100, 900, 100, 767, 100, 633, 100, 500, 100, 367, 100, 233,
            100, 100, 233, 100, 367, 100, 500, 100, 633, 100, 767, 100,
            900, 100, 900, 233, 900, 367, 900, 500, 900, 633, 900, 767,
            900, 900, 767, 900, 633, 900, 500, 900, 367, 900, 233, 900,
            100, 900
        ] },
        { "Sign": "SQUARE 2", "Data": [
            100, 100, 233, 100, 367, 100, 500, 100, 633, 100, 767, 100,
            900, 100, 900, 233, 900, 367, 900, 500, 900, 633, 900, 767,
            900, 900, 767, 900, 633, 900, 500, 900, 367, 900, 233, 900,
            100, 900, 100, 767, 100, 633, 100, 500, 100, 367, 100, 233,
            100, 100
        ] },
        { "Sign": "M", "Data": [
            100, 900, 100, 786, 100, 671, 100, 557, 100, 443, 100, 329,
            100, 214, 100, 100, 157, 171, 214, 243, 271, 314, 329, 386,
            386, 457, 443, 529, 500, 600, 557, 529, 614, 457, 671, 386,
            729, 314, 786, 243, 843, 171, 900, 100, 900, 214, 900, 329,
            900, 443, 900, 557, 900, 671, 900, 786, 900, 900
        ] },
        { "Sign": "W", "Data": [
            100, 100, 100, 214, 100, 329, 100, 443, 100, 557, 100, 671,
            100, 786, 100, 900, 157, 829, 214, 757, 271, 686, 329, 614,
            386, 543, 443, 471, 500, 400, 557, 471, 614, 543, 671, 614,
            729, 686, 786, 757, 843, 829, 900, 900, 900, 786, 900, 671,
            900, 557, 900, 443, 900, 329, 900, 214, 900, 100
        ] },
        { "Sign": "C", "Data": [
            800, 150, 729, 150, 657, 150, 586, 150, 514, 150, 443, 150,
            371, 150, 300, 150, 274, 171, 249, 193, 223, 214, 197, 236,
            171, 257, 146, 279, 120, 300, 120, 357, 120, 414, 120, 471,
            120, 529, 120, 586, 120, 643, 120, 700, 146, 721, 171, 743,
            197, 764, 223, 786, 249, 807, 274, 829, 300, 850, 371, 850,
            443, 850, 514, 850, 586, 850, 657, 850, 729, 850, 800, 850
        ] },
        { "Sign": "O", "Data": [
            500, 120, 645, 149, 769, 231, 851, 355, 880, 500, 851, 645,
            769, 769, 645, 851, 500, 880, 355, 851, 231, 769, 149, 645,
            120, 500, 149, 355, 231, 231, 355, 149, 500, 120
        ] },
        { "Sign": "P", "Data": [
            200, 900, 200, 786, 200, 671, 200, 557, 200, 443, 200, 329,
            200, 214, 200, 100, 271, 100, 343, 100, 414, 100, 486, 100,
            557, 100, 629, 100, 700, 100, 717, 117, 734, 134, 751, 151,
            769, 169, 786, 186, 803, 203, 820, 220, 820, 243, 820, 266,
            820, 289, 820, 311, 820, 334, 820, 357, 820, 380, 803, 397,
            786, 414, 769, 431, 751, 449, 734, 466, 717, 483, 700, 500,
            629, 500, 557, 500, 486, 500, 414, 500, 343, 500, 271, 500,
            200, 500
        ] },
        { "Sign": "R", "Data": [
            200, 900, 200, 786, 200, 671, 200, 557, 200, 443, 200, 329,
            200, 214, 200, 100, 271, 100, 343, 100, 414, 100, 486, 100,
            557, 100, 629, 100, 700, 100, 717, 117, 734, 134, 751, 151,
            769, 169, 786, 186, 803, 203, 820, 220, 820, 243, 820, 266,
            820, 289, 820, 311, 820, 334, 820, 357, 820, 380, 803, 397,
            786, 414, 769, 431, 751, 449, 734, 466, 717, 483, 700, 500,
            629, 500, 557, 500, 486, 500, 414, 500, 343, 500, 271, 500,
            200, 500, 289, 557, 377, 614, 466, 671, 554, 729, 643, 786,
            731, 843, 820, 900
        ] },
        { "Sign": "B", "Data": [
            200, 900, 200, 767, 200, 633, 200, 500, 200, 367, 200, 233,
            200, 100, 283, 100, 367, 100, 450, 100, 533, 100, 617, 100,
            700, 100, 720, 117, 740, 133, 760, 150, 780, 167, 800, 183,
            820, 200, 820, 222, 820, 243, 820, 265, 820, 287, 820, 308,
            820, 330, 800, 347, 780, 363, 760, 380, 740, 397, 720, 413,
            700, 430, 617, 430, 533, 430, 450, 430, 367, 430, 283, 430,
            200, 430, 283, 430, 367, 430, 450, 430, 533, 430, 617, 430,
            700, 430, 725, 445, 750, 460, 775, 475, 800, 490, 825, 505,
            850, 520, 850, 543, 850, 567, 850, 590, 850, 613, 850, 637,
            850, 660, 825, 680, 800, 700, 775, 720, 750, 740, 725, 760,
            700, 780, 617, 780, 533, 780, 450, 780, 367, 780, 283, 780,
            200, 780
        ] },
        { "Sign": "h", "Data": [
            200, 900, 200, 786, 200, 671, 200, 557, 200, 443, 200, 329,
            200, 214, 200, 100, 200, 157, 200, 214, 200, 271, 200, 329,
            200, 386, 200, 443, 200, 500, 229, 471, 257, 443, 286, 414,
            314, 386, 343, 357, 371, 329, 400, 300, 443, 300, 486, 300,
            529, 300, 571, 300, 614, 300, 657, 300, 700, 300, 717, 317,
            734, 334, 751, 351, 769, 369, 786, 386, 803, 403, 820, 420,
            820, 489, 820, 557, 820, 626, 820, 694, 820, 763, 820, 831,
            820, 900
        ] },
        { "Sign": "N", "Data": [
            100, 900, 100, 786, 100, 671, 100, 557, 100, 443, 100, 329,
            100, 214, 100, 100, 214, 214, 329, 329, 443, 443, 557, 557,
            671, 671, 786, 786, 900, 900, 900, 786, 900, 671, 900, 557,
            900, 443, 900, 329, 900, 214, 900, 100
        ] },
        { "Sign": "S", "Data": [
            860, 100, 660, 80, 450, 90, 280, 140, 180, 240, 200, 360,
            320, 460, 500, 520, 680, 600, 800, 700, 820, 820, 720, 910,
            520, 950, 300, 940, 150, 900
        ] },
        { "Sign": "Z", "Data": [
            100, 100, 214, 100, 329, 100, 443, 100, 557, 100, 671, 100,
            786, 100, 900, 100, 786, 214, 671, 329, 557, 443, 443, 557,
            329, 671, 214, 786, 100, 900, 214, 900, 329, 900, 443, 900,
            557, 900, 671, 900, 786, 900, 900, 900
        ] }
    ],
    "MatchGlobal": [
        { "Valid": true, "Sign": "UP", "Name": "复制", "Actions": [["SendKeys", "Cmd+C"]] },
        { "Valid": true, "Sign": "DOWN", "Name": "粘贴", "Actions": [["SendKeys", "Cmd+V"]] },
        { "Valid": true, "Sign": "LEFT", "Name": "后退", "Actions": [["SendKeys", "Cmd+["]] },
        { "Valid": true, "Sign": "RIGHT", "Name": "前进", "Actions": [["SendKeys", "Cmd+]"]] },
        { "Valid": true, "Sign": "UP-DOWN", "Name": "刷新", "Actions": [["SendKeys", "Cmd+R"]] },
        { "Valid": true, "Sign": "DOWN-RIGHT-UP", "Name": "刷新页面", "Actions": [["SendKeys", "Cmd+R"]] },
        { "Valid": true, "Sign": "DOWN-UP", "Name": "关闭标签", "Actions": [["SendKeys", "Cmd+W"]] },
        { "Valid": true, "Sign": "LEFT-RIGHT", "Name": "新建标签", "Actions": [["SendKeys", "Cmd+T"]] },
        { "Valid": true, "Sign": "UP-RIGHT", "Name": "最大化窗口", "Actions": [["Window", "Maximize"]] },
        { "Valid": true, "Sign": "DOWN-LEFT", "Name": "最小化窗口", "Actions": [["Window", "Minimize"]] },
        { "Valid": true, "Sign": "DOWN-RIGHT", "Name": "关闭窗口", "Actions": [["Window", "Close"]] },
        { "Valid": true, "Sign": "S", "Name": "搜索", "Actions": [["SendKeys", "Cmd+C"], ["Execute", "https://www.baidu.com/s?wd=%clipboard%"]] },
        { "Valid": false, "Sign": "RIGHT-LEFT", "Name": "打开设置", "Actions": [["Settings", ""]] },
        { "Valid": false, "Sign": "\\\\ UP", "Name": "左上斜", "Actions": [] },
        { "Valid": false, "Sign": "\\\\ DOWN", "Name": "右下斜", "Actions": [] },
        { "Valid": false, "Sign": "/ UP", "Name": "右上斜", "Actions": [] },
        { "Valid": false, "Sign": "/ DOWN", "Name": "左下斜", "Actions": [] },
        { "Valid": false, "Sign": "LEFT-UP", "Name": "左上", "Actions": [] },
        { "Valid": false, "Sign": "LEFT-DOWN", "Name": "左下", "Actions": [] },
        { "Valid": false, "Sign": "RIGHT-UP", "Name": "右上", "Actions": [] },
        { "Valid": false, "Sign": "RIGHT-DOWN", "Name": "右下", "Actions": [] },
        { "Valid": false, "Sign": "UP-RIGHT-UP", "Name": "上右上", "Actions": [] },
        { "Valid": false, "Sign": "DOWN-RIGHT-DOWN", "Name": "下右下", "Actions": [] },
        { "Valid": false, "Sign": "SQUARE", "Name": "方框", "Actions": [] },
        { "Valid": false, "Sign": "SQUARE 2", "Name": "方框2", "Actions": [] },
        { "Valid": false, "Sign": "M", "Name": "M", "Actions": [] },
        { "Valid": false, "Sign": "W", "Name": "W", "Actions": [] },
        { "Valid": false, "Sign": "C", "Name": "C", "Actions": [] },
        { "Valid": false, "Sign": "O", "Name": "O", "Actions": [] },
        { "Valid": false, "Sign": "P", "Name": "P", "Actions": [] },
        { "Valid": false, "Sign": "R", "Name": "R", "Actions": [] },
        { "Valid": false, "Sign": "B", "Name": "B", "Actions": [] },
        { "Valid": false, "Sign": "h", "Name": "h", "Actions": [] },
        { "Valid": false, "Sign": "N", "Name": "N", "Actions": [] },
        { "Valid": false, "Sign": "Z", "Name": "Z", "Actions": [] }
    ],
    "MatchCustom": [
        {
            "Name": "浏览器",
            "Match": ["Safari", "Google Chrome", "Firefox", "Microsoft Edge", "Arc", "Chromium", "Brave Browser",
                      "Vivaldi", "Opera", "com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox",
                      "com.microsoft.edgemac", "company.thebrowser.Browser", "com.brave.Browser",
                      "com.vivaldi.Vivaldi", "com.operasoftware.Opera"],
            "List": [
                { "Valid": true, "Sign": "DOWN-RIGHT", "Name": "关闭标签页",
                  "Actions": [["SendKeys", "Cmd+W"]] },
                { "Valid": true, "Sign": "UP", "Name": "页面顶部", "Actions": [["SendKeys", "Cmd+Up"]] },
                { "Valid": true, "Sign": "DOWN", "Name": "页面底部", "Actions": [["SendKeys", "Cmd+Down"]] }
            ]
        }
    ],
    "Hotkeys": [
        {
            "Keys": "Ctrl+Option+D",
            "Valid": true,
            "Name": "打开设置",
            "Actions": [["Settings", ""]]
        },
        {
            "Keys": "Ctrl+Option+P",
            "Valid": true,
            "Name": "暂停/恢复手势",
            "Actions": [["Pause", ""]]
        }
    ],
    "ExcludeList": [],
    "Copy": []
}
"""

    static var hotCorner: [String: Any]? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["HotCorner"] as? [String: Any]
    }
}
