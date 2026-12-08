import Cocoa
import ApplicationServices

/// 手势引擎：CGEventTap 拦截右键拖拽 → 轨迹识别 → 匹配配置 → 执行动作
/// 同时负责热键、边缘滚动、触发角、按键回显、Alt 拖动窗口
final class GestureEngine {
    private let store: ConfigStore
    private let runner: ActionRunner
    private weak var controller: AppControlling?

    /// `--glog` 时输出手势状态机细节（排查「按住不松」这类时序问题）
    static let verbose = CommandLine.arguments.contains("--glog")

    private func trace(_ s: String) {
        if Self.verbose { Log.write("g| " + s) }
    }

    /// 自己合成的鼠标/键盘事件标记，避免被自己再次拦截（也避免合成按键触发按键音效）
    static let magic: Int64 = 0x4D494E43
    private var tap: CFMachPort?
    private var tapAttempts = 0
    private var source: CFRunLoopSource?
    private var retryTimer: Timer?

    private let overlay = Overlay()
    private let keycast = KeycastOverlay()

    var isPaused = false

    // 手势状态
    private var gestureActive = false
    private var points: [CGPoint] = []
    private var startPoint = CGPoint.zero
    private var moved = false
    private var gestureTimer: DispatchWorkItem?
    private var swallowNextRightUp = false

    /// 手势参数缓存：事件回调是高频路径，避免每帧都做字符串路径解析
    private struct GestureOptions {
        var open = true
        var startDistance: CGFloat = 16
        var timeout: CFTimeInterval = 1.0
        var sensitive = 1
        var drawColor = NSColor.systemBlue
        var traceWidth: CGFloat = 4
        var fontSize: CGFloat = 22
        var restoreEvent = true
        var drawResult = true
        var drawTrace = true
    }
    private var opt = GestureOptions()
    /// 形状手势模板（来自配置的 Gestures[].Data），随配置重载刷新
    private var shapeTemplates: [GestureShape.Template] = []
    /// 轨迹点上限，防止超长拖拽持续膨胀
    private let maxPoints = 4000
    private var warnedMissingPermission = false

    // 触发角
    private var cornerTimer: Timer?
    private var hoverCorner: String?
    private var cornerSince: CFTimeInterval = 0
    private var lastCornerFire: CFTimeInterval = 0

    // 边缘滚动 / Alt 滚轮音量（各自独立节流，避免互相打断）
    private var lastEdgeFire: CFTimeInterval = 0
    private var lastVolumeFire: CFTimeInterval = 0

    // Alt 拖动窗口
    private var altDragWindow: AXUIElement?
    private var altDragLast = CGPoint.zero

    // 热键
    private struct HotKeyBinding {
        let code: CGKeyCode
        let flags: CGEventFlags
        let name: String
        let actions: Any
    }
    private var hotkeys: [HotKeyBinding] = []

    init(store: ConfigStore, runner: ActionRunner, controller: AppControlling) {
        self.store = store
        self.runner = runner
        self.controller = controller
    }

    // MARK: - 生命周期

    func start() {
        reloadConfig()
        installTap()
        startCornerTimer()
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes) }
        retryTimer?.invalidate()
        cornerTimer?.invalidate()
        tap = nil
        source = nil
    }

    func reloadConfig() {
        var list: [HotKeyBinding] = []
        for item in store.array("Hotkeys") {
            guard (item["Valid"] as? Bool ?? true) else { continue }
            guard let keys = item["Keys"] as? String, let actions = item["Actions"] else { continue }
            guard let parsed = Self.parseCombo(keys) else { continue }
            list.append(HotKeyBinding(code: parsed.code, flags: parsed.flags,
                                      name: item["Name"] as? String ?? keys, actions: actions))
        }
        hotkeys = list
        keycast.configure(store.dict("Keycast"))
        reloadGestureOptions()
        Log.write("engine reloaded: \(hotkeys.count) hotkeys, gesture=\(opt.open)")
    }

    /// 判定一段轨迹所需的最短跨度。
    /// 原版 `Sensitive` 是 0–100 的灵敏度（默认 50，越大越灵敏），
    /// 不是倍数；同时用轨迹总长做上限，保证小幅手势也能识别出至少一段。
    static func minimumSegment(startDistance: CGFloat, sensitive: Int, pathLength: CGFloat) -> CGFloat {
        let base = max(24, startDistance * 1.5)
        let s = CGFloat(min(100, max(0, sensitive))) / 100
        let scaled = base * (1.5 - s)          // 0 → 1.5x，50 → 1.0x，100 → 0.5x
        let adaptive = max(10, pathLength * 0.5)
        return max(8, min(scaled, adaptive))
    }
    private func reloadGestureOptions() {
        guard let g = store.dict("MouseGesture") else {
            opt = GestureOptions()
            shapeTemplates = GestureShape.templates(from: store.array("Gestures"))
            return
        }
        var o = GestureOptions()
        o.open = (g["Open"] as? Bool) ?? true
        o.startDistance = CGFloat((g["StartDistance"] as? NSNumber)?.doubleValue ?? 16)
        let t = (g["Timeout"] as? NSNumber)?.doubleValue ?? 1000
        o.timeout = min(3.0, max(0.5, t / 1000))
        var sensitive = (g["Sensitive"] as? NSNumber)?.intValue ?? 50
        if sensitive <= 1 { sensitive = 50 }   // 兼容早期版本把 1 当默认值写进配置
        o.sensitive = min(100, max(0, sensitive))
        o.drawColor = NSColor(hex: g["DrawColor"] as? String ?? "#3B9EFF")
        o.traceWidth = CGFloat((g["TraceWidth"] as? NSNumber)?.doubleValue ?? 4)
        o.fontSize = CGFloat((g["FontSize"] as? NSNumber)?.doubleValue ?? 22)
        o.restoreEvent = (g["RestoreEvent"] as? Bool) ?? true
        o.drawResult = (g["DrawResult"] as? Bool) ?? true
        o.drawTrace = (g["DrawTrace"] as? Bool) ?? true
        opt = o
        shapeTemplates = GestureShape.templates(from: store.array("Gestures"))
    }

    private func installTap() {
        guard tap == nil else { return }
        let mask: [CGEventType] = [.rightMouseDown, .rightMouseDragged, .rightMouseUp,
                                  .leftMouseDown, .leftMouseDragged, .leftMouseUp,
                                  .otherMouseDown, .scrollWheel, .keyDown]
        let maskValue = mask.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }

        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                          place: .headInsertEventTap,
                                          options: .defaultTap,
                                          eventsOfInterest: maskValue,
                                          callback: { proxy, type, event, refcon in
                                              guard let refcon else { return Unmanaged.passUnretained(event) }
                                              let engine = Unmanaged<GestureEngine>.fromOpaque(refcon).takeUnretainedValue()
                                              return engine.handle(type: type, event: event)
                                          },
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            tapAttempts += 1
            if tapAttempts <= 3 || tapAttempts % 20 == 0 {
                Log.write("⚠️ 无法创建事件 Tap（缺少辅助功能权限），稍后重试 #\(tapAttempts)")
            }
            // 第二次失败时给一次明确的界面提示（首次启动的 HUD 可能已被忽略）
            if tapAttempts == 6, !warnedMissingPermission, !AXIsProcessTrusted() {
                warnedMissingPermission = true
                DispatchQueue.main.async {
                    HUD.show("手势还没生效：需要「辅助功能」权限。点菜单栏图标 → 辅助功能权限设置", seconds: 8)
                }
            }
            retryTimer?.invalidate()
            if tapAttempts < 120 {
                // common mode：拖动窗口 / 菜单打开时也能继续重试
                let t = Timer(timeInterval: 5, repeats: false) { [weak self] _ in
                    self?.installTap()
                }
                RunLoop.main.add(t, forMode: .common)
                retryTimer = t
            }
            return
        }

        tap = port
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        tapAttempts = 0
        Log.write("✅ 事件 Tap 已安装（手势功能生效）")
    }

    // MARK: - 事件处理

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        if isPaused { return Unmanaged.passUnretained(event) }
        if event.getIntegerValueField(.eventSourceUserData) == Self.magic {
            return Unmanaged.passUnretained(event)
        }

        switch type {
        case .rightMouseDown: return handleRightDown(event)
        case .rightMouseDragged: return handleRightDragged(event)
        case .rightMouseUp: return handleRightUp(event)
        case .keyDown: return handleKeyDown(event)
        case .scrollWheel: return handleScroll(event)
        case .leftMouseDown: return handleLeftDown(event)
        case .leftMouseDragged: return handleLeftDragged(event)
        case .leftMouseUp: return handleLeftUp(event)
        case .otherMouseDown: return handleOtherDown(event)
        default: return Unmanaged.passUnretained(event)
        }
    }

    // MARK: - 右键手势

    private func handleRightDown(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        guard opt.open else { return Unmanaged.passUnretained(event) }
        guard !isExcludedFrontmost() else { return Unmanaged.passUnretained(event) }

        let p = event.location
        gestureActive = true
        moved = false
        // 上一次超时留下的吞掉标记必须清掉，否则会误吞新手势的 rightUp
        swallowNextRightUp = false
        points.removeAll(keepingCapacity: true)
        points.append(p)
        startPoint = p

        overlay.begin(color: opt.drawColor, width: opt.traceWidth)
        GestureTip.dismiss()
        scheduleGestureTimeout()
        trace("down \(p) active=true")

        return nil // 吞掉，右键菜单在手势失败时补发
    }

    private func handleRightDragged(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        guard gestureActive else {
            trace("drag ignored (active=false) — 这次手势已被提前结束")
            return Unmanaged.passUnretained(event)
        }
        let p = event.location

        // 亚像素抖动不入库，减少点数与重绘成本
        if let last = points.last, hypot(p.x - last.x, p.y - last.y) < 1.0 {
            return nil
        }
        points.append(p)
        Self.trimPoints(&points, max: maxPoints)
        scheduleGestureTimeout()

        if !moved && hypot(p.x - startPoint.x, p.y - startPoint.y) > opt.startDistance {
            moved = true
        }
        if moved, opt.drawTrace {
            overlay.update(points: points)
        }
        return nil
    }

    private func handleRightUp(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        trace("up swallow=\(swallowNextRightUp) active=\(gestureActive) moved=\(moved) pts=\(points.count)")
        if swallowNextRightUp {
            // 超时已经判定过这次手势：吞掉松手并清理状态，避免残留 gestureActive
            swallowNextRightUp = false
            gestureActive = false
            cancelGestureTimeout()
            return nil
        }
        guard gestureActive else { return Unmanaged.passUnretained(event) }
        gestureActive = false
        cancelGestureTimeout()
        points.append(event.location)
        finalizeGesture()
        return nil
    }

    /// 停顿超过「停顿超时」后自动结束手势（原版 Timeout 语义）。
    /// 每次拖动都会重新计时，静止不动到时限就按当前轨迹判定。
    private func scheduleGestureTimeout() {
        gestureTimer?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.gestureActive else {
                self?.trace("timeout skipped (active=false)")
                return
            }
            // 只是按住右键没拖动：不要在这里判成手势并弹菜单，
            // 交给真正的松手去做（右键单击 = 系统菜单）。
            guard self.moved else {
                self.trace("timeout skipped (moved=false, pts=\(self.points.count))")
                return
            }
            // 按住不松手绝不能让手势失效：停顿只是「可能画完了」的提示。
            // 只有当前轨迹已经能确定地识别、且不会是更长手势的前半段时才提前执行，
            // 否则继续等松手（松手时一定会按完整轨迹判定）。
            guard self.recognizedAndComplete() else { return }
            self.gestureActive = false
            self.swallowNextRightUp = true  // 后续松手不再补发系统右键菜单
            self.trace("timeout finalize pts=\(self.points.count)")
            self.finalizeGesture()
        }
        gestureTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + opt.timeout, execute: work)
    }

    private func cancelGestureTimeout() {
        gestureTimer?.cancel()
        gestureTimer = nil
    }

    /// 当前轨迹的识别结果（方向序列 + 命中的配置行）
    private struct Recognition {
        let letters: String
        let sign: String
        let hit: Match?
    }

    /// 识别顺序（贴合原版手感）：
    /// 1) 形状高置信命中优先 —— S 这类曲线手势的方向序列常被简化成 UD/DU，先识别形状才不会误触发刷新
    /// 2) 方向序列全等匹配
    /// 3) 形状低置信兜底
    private func recognize(logShape: Bool) -> Recognition {
        let length = GestureRecognizer.pathLength(points)
        let minSegment = Self.minimumSegment(startDistance: opt.startDistance,
                                             sensitive: opt.sensitive,
                                             pathLength: length)
        let letters = String(GestureRecognizer.letters(from: points, minSegment: minSegment))
        let sign = letters

        if let shape = GestureShape.bestMatch(points, templates: shapeTemplates, threshold: 0.09),
           let row = matchRow(forSign: shape.sign) {
            if logShape { Log.write("形状手势 \(shape.sign)（距离 \(String(format: "%.3f", shape.distance))）") }
            return Recognition(letters: letters, sign: sign, hit: row)
        }
        if !letters.isEmpty, let row = matchRow(forSign: sign) {
            return Recognition(letters: letters, sign: sign, hit: row)
        }
        if let shape = GestureShape.bestMatch(points, templates: shapeTemplates),
           let row = matchRow(forSign: shape.sign) {
            if logShape { Log.write("形状手势 \(shape.sign)（距离 \(String(format: "%.3f", shape.distance))，兜底）") }
            return Recognition(letters: letters, sign: sign, hit: row)
        }
        return Recognition(letters: letters, sign: sign, hit: nil)
    }

    /// 停顿超时时用：轨迹是否已经「确定画完」，可以提前执行。
    /// 不能确定就返回 false，继续等松手 —— 长按不松手永远不该让手势失效。
    private func recognizedAndComplete() -> Bool {
        let r = recognize(logShape: false)
        guard let hit = r.hit else {
            trace("timeout keep waiting (未识别, letters=\(r.sign))")
            return false
        }
        // 形状手势（S / SQUARE / M …）是一次成型的闭合/曲线，不存在「画了一半」的歧义
        guard GestureSign.isPureDirection(hit.sign) else {
            trace("timeout ok: 形状 \(hit.sign)")
            return true
        }
        let canon = GestureSign.canonical(hit.sign)
        // 已配置的方向手势里若存在以当前序列开头的更长的（U 之于 UD），
        // 说明用户可能只是画到一半停了下，必须继续等。
        if let longer = Self.prefixOfLonger(canon, among: activeDirectionSigns()) {
            trace("timeout keep waiting (\(canon) 可能是 \(longer) 的前半段)")
            return false
        }
        trace("timeout ok: 方向 \(canon)")
        return true
    }

    /// 序列是否是某个更长手势的前半段（有则返回那个更长的）
    static func prefixOfLonger(_ canon: String, among signs: [String]) -> String? {
        guard !canon.isEmpty else { return nil }
        return signs.first { $0.count > canon.count && $0.hasPrefix(canon) }
    }

    /// 点数超限时从中间丢，保留开头（手势方向由起点决定）和结尾。
    /// 直接砍头部会让长按抖动累积后的轨迹丢掉整段手势，识别成「无效操作」。
    static func trimPoints(_ pts: inout [CGPoint], max: Int) {
        guard pts.count > max, max > 8 else { return }
        let drop = pts.count - max
        let keepHead = min(24, max / 4)
        pts.removeSubrange(keepHead..<(keepHead + drop))
    }

    /// 当前生效的方向手势序列（含浏览器等 MatchCustom，只看纯方向）
    private func activeDirectionSigns() -> [String] {
        var rows: [[String: Any]] = []
        if let custom = customCandidates() { rows.append(contentsOf: custom) }
        rows.append(contentsOf: store.array("MatchGlobal"))
        return rows.compactMap { row in
            guard (row["Valid"] as? Bool ?? true),
                  row["Actions"] != nil,
                  let s = row["Sign"] as? String,
                  GestureSign.isPureDirection(s) else { return nil }
            let c = GestureSign.canonical(s)
            return c.isEmpty ? nil : c
        }
    }

    private func finalizeGesture() {
        let restore = opt.restoreEvent
        let startDistance = opt.startDistance
        let length = GestureRecognizer.pathLength(points)

        // 右键单击（没拖动）或位移不足触发距离：始终还原成普通右键，交给系统弹菜单。
        // RestoreEvent 只影响「画了手势但没识别出来」的情况（与原版一致）。
        guard moved && length >= startDistance else {
            overlay.hide()
            postRightClick(at: startPoint)
            return
        }

        let r = recognize(logShape: true)
        let letters = r.letters
        let sign = r.sign
        let hit = r.hit
        if let hit {
            let name = hit.name ?? hit.sign
            Log.write("手势 \(hit.sign) → \(name)")
            overlay.endTrace()
            if opt.drawResult {
                // 结果固定显示在 Dock 上方正中，不再跟着轨迹跑
                GestureTip.show(name, success: true, fontSize: opt.fontSize)
            }
            runner.run(hit.actions, label: name)
            return
        }

        overlay.endTrace()
        guard !letters.isEmpty else {
            if opt.drawResult {
                GestureTip.show("无效操作", success: false, fontSize: opt.fontSize)
            }
            if restore { postRightClick(at: startPoint) }
            return
        }
        Log.write("手势 \(sign) 未匹配（已配置: \(knownSigns())）")
        if opt.drawResult {
            GestureTip.show("无效操作", success: false, fontSize: opt.fontSize)
        }
        // 画了手势但没匹配上：按 RestoreEvent 决定是否补发右键菜单（与原版一致）
        if restore { postRightClick(at: startPoint) }
    }

    /// 调试用：合成一次「右键画手势 → 按住 hold 秒 → 松手」，验证超时/长按链路。
    /// 事件不带 magic 标记，所以会被本进程的事件 Tap 正常拦截处理。
    static func simulateRightGesture(hold: TimeInterval, sign: String = "L", jitter: Bool = true) {
        let src = CGEventSource(stateID: .hidSystemState)
        let start = CGPoint(x: 900, y: 600)
        func post(_ type: CGEventType, _ p: CGPoint) {
            if let e = CGEvent(mouseEventSource: src, mouseType: type,
                               mouseCursorPosition: p, mouseButton: .right) {
                e.post(tap: .cghidEventTap)
            }
        }
        func point(_ step: Int) -> CGPoint {
            switch sign {
            case "L": return CGPoint(x: start.x - CGFloat(step) * 30, y: start.y)
            case "U": return CGPoint(x: start.x, y: start.y - CGFloat(step) * 30)
            default:  return CGPoint(x: start.x - CGFloat(step) * 30, y: start.y - CGFloat(step) * 30)
            }
        }
        Log.write("--- sim 开始（\(sign) 手势，按住 \(hold)s 后松手）---")
        post(.rightMouseDown, start)
        var step = 0
        let total = 8
        let timer = Timer(timeInterval: 0.02, repeats: true) { timer in
            step += 1
            post(.rightMouseDragged, point(step))
            if step >= total {
                timer.invalidate()
                Log.write("--- sim 画完，按住不动（抖动=\(jitter)）---")
                // 真实按住时手会轻微抖动：每 30ms 抖动 ±2px，直到松手
                var shake = 0
                let jitterTimer = Timer(timeInterval: 0.03, repeats: true) { jt in
                    shake += 1
                    let base = point(total)
                    let dx: CGFloat = shake % 2 == 0 ? 2 : -2
                    post(.rightMouseDragged, CGPoint(x: base.x + dx, y: base.y + dx))
                }
                if jitter { RunLoop.main.add(jitterTimer, forMode: .common) }
                DispatchQueue.main.asyncAfter(deadline: .now() + hold) {
                    jitterTimer.invalidate()
                    Log.write("--- sim 松手 ---")
                    post(.rightMouseUp, point(total))
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        Log.write("--- sim 结束 ---")
                        NSApp.terminate(nil)
                    }
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    private func postRightClick(at p: CGPoint) {
        let src = CGEventSource(stateID: .hidSystemState)
        if let down = CGEvent(mouseEventSource: src, mouseType: .rightMouseDown, mouseCursorPosition: p, mouseButton: .right) {
            down.setIntegerValueField(.eventSourceUserData, value: Self.magic)
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(mouseEventSource: src, mouseType: .rightMouseUp, mouseCursorPosition: p, mouseButton: .right) {
            up.setIntegerValueField(.eventSourceUserData, value: Self.magic)
            up.post(tap: .cghidEventTap)
        }
    }

    // MARK: - 匹配

    private struct Match {
        let sign: String
        let name: String?
        let actions: Any
    }

    private func matchRow(forSign sign: String) -> Match? {
        let recognized = GestureSign.canonical(sign)
        var candidates: [[String: Any]] = []

        if let custom = customCandidates() {
            candidates.append(contentsOf: custom)
        }
        candidates.append(contentsOf: store.array("MatchGlobal"))

        let valid = candidates.filter { ($0["Valid"] as? Bool ?? true) && $0["Actions"] != nil }

        // 纯方向手势（UP / LEFT-RIGHT…）按规范化字母序列全等匹配；
        // 斜向符号（/ UP、\ DOWN）与形状手势（S、SQUARE…）必须按符号全等匹配，
        // 否则 "/ UP" 会被规范化成 "U"，被 MatchCustom 里的垂直 UP（如浏览器「页面顶部」）抢答。
        let incomingIsDirection = GestureSign.isPureDirection(sign)
        for row in valid {
            guard let s = row["Sign"] as? String else { continue }
            let rowIsDirection = GestureSign.isPureDirection(s)
            let hit: Bool
            if incomingIsDirection && rowIsDirection {
                hit = GestureSign.canonical(s) == recognized
            } else if !incomingIsDirection && !rowIsDirection {
                // 双方都非纯方向：符号全等（忽略大小写与首尾空格）
                hit = s.trimmingCharacters(in: .whitespaces)
                    .caseInsensitiveCompare(sign.trimmingCharacters(in: .whitespaces)) == .orderedSame
            } else {
                // 一边方向、一边斜向/形状：绝不算命中
                hit = false
            }
            if hit {
                return Match(sign: s, name: row["Name"] as? String, actions: row["Actions"] as Any)
            }
        }
        return nil
    }

    /// 已配置且生效的手势符号，用于未匹配时的日志提示
    private func knownSigns() -> String {
        store.array("MatchGlobal").compactMap { row -> String? in
            guard (row["Valid"] as? Bool ?? true), let s = row["Sign"] as? String else { return nil }
            let c = GestureSign.canonical(s)
            return c.isEmpty ? s : c
        }.joined(separator: " ")
    }

    private func customCandidates() -> [[String: Any]]? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let names = appNames(app)
        for group in store.array("MatchCustom") {
            guard let match = group["Match"] as? [String],
                  let list = group["List"] as? [[String: Any]] else { continue }
            let hit = match.contains { pattern in
                let p = pattern.lowercased().trimmingCharacters(in: .whitespaces)
                // 空串会被 contains 判成「匹配一切」，必须跳过
                guard !p.isEmpty else { return false }
                return names.contains { $0 == p || $0.contains(p) }
            }
            if hit { return list }
        }
        return nil
    }

    private func appNames(_ app: NSRunningApplication) -> [String] {
        var out: [String] = []
        if let n = app.localizedName { out.append(n.lowercased()) }
        if let b = app.bundleIdentifier { out.append(b.lowercased()) }
        if let e = app.executableURL?.lastPathComponent { out.append(e.lowercased()) }
        return out
    }

    private func isExcludedFrontmost() -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication else { return false }
        let names = appNames(app)
        for item in store.stringArray("ExcludeList") {
            let p = item.lowercased().trimmingCharacters(in: .whitespaces)
            // 空串会让 `$0.contains("")` 恒真，等于排除所有应用，必须跳过
            guard !p.isEmpty else { continue }
            if names.contains(where: { $0 == p || $0.contains(p) }) { return true }
        }
        return false
    }

    // MARK: - 热键 / 按键回显

    private static func parseCombo(_ spec: String) -> (code: CGKeyCode, flags: CGEventFlags)? {
        let cleaned = ActionRunner.normalizeMacSymbols(spec)
            .uppercased()
            .replacingOccurrences(of: " ", with: "")
        var flags: CGEventFlags = []
        var key: String?
        for token in cleaned.split(separator: "+").map(String.init) {
            switch token {
            case "CTRL", "CONTROL": flags.insert(.maskControl)
            case "ALT", "OPTION": flags.insert(.maskAlternate)
            case "SHIFT": flags.insert(.maskShift)
            case "WIN", "CMD", "COMMAND", "META", "SUPER": flags.insert(.maskCommand)
            default: key = token
            }
        }
        guard let key, let code = ActionRunner.keyCode(for: key) else { return nil }
        return (code, flags)
    }

    private static let modifierCodes: Set<Int> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]

    private func handleKeyDown(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags.intersection([.maskControl, .maskAlternate, .maskShift, .maskCommand, .maskSecondaryFn])

        // 按键音效：修饰键和长按重复不发声；合成事件在 handle 里已被过滤
        if store.bool("KeySound", false),
           !Self.modifierCodes.contains(Int(code)),
           event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
            SoundFeedback.shared.playKey(index: store.int("KeySoundIndex"))
        }

        if keycast.isEnabled {
            keycast.push(Self.keyLabel(code: code, event: event))
        }

        for binding in hotkeys where binding.code == code && binding.flags.rawValue == flags.rawValue {
            Log.write("热键触发: \(binding.name)")
            if let c = controller { c.showTip(binding.name) }
            runner.run(binding.actions, label: binding.name)
            return nil
        }
        return Unmanaged.passUnretained(event)
    }

    private static func keyLabel(code: CGKeyCode, event: CGEvent) -> String {
        if let name = ActionRunner.name(for: code) { return name }
        var length = 0
        var buf = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &buf)
        if length > 0 {
            return String(utf16CodeUnits: buf, count: length).uppercased()
        }
        return "Key\(code)"
    }

    // MARK: - 滚轮：边缘滚动 / Alt 音量 / 自然滚动

    /// 统一的滚轮增量：高精度设备（触控板 / Magic Mouse）常常 deltaAxis1 为 0，
    /// 真正的增量在 pointDelta / fixedPtDelta 里，需要依次兜底。
    private func scrollDelta(_ event: CGEvent) -> Int64 {
        var d = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        if d == 0 { d = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) }
        if d == 0 { d = Int64(event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1).rounded()) }
        // 自然滚动方向相反，尊重配置里的 WheelNatural
        if store.bool("WheelNatural", false) { d = -d }
        return d
    }

    private func handleScroll(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let delta = scrollDelta(event)
        // delta 为 0 不能当成「向上」，否则会在惯性/静止事件里误触发
        guard delta != 0 else { return Unmanaged.passUnretained(event) }

        if let cfg = store.dict("WheelEdge"), cfg["Open"] as? Bool == true,
           let edge = edgeUnderCursor(),
           let detail = cfg[edge] as? [String: Any], (detail["Valid"] as? Bool ?? false),
           let actions = (delta > 0 ? detail["UpActions"] : detail["DownActions"]) as? [Any],
           !actions.isEmpty {
            // 音量/亮度/切标签页要高响应；调度中心这类开关动作要防连发
            let now = CACurrentMediaTime()
            let ms = (cfg["Throttle"] as? NSNumber)?.doubleValue ?? 60
            let gap = Self.edgeThrottle(for: actions, unit: max(1, ms) / 1000)
            if now - lastEdgeFire > gap {
                lastEdgeFire = now
                runner.run(actions, label: detail["Name"] as? String ?? edge)
            }
            // 边缘已配置动作时，无论是否在节流窗口内都吞掉滚轮，
            // 否则页面会跟着一起滚，和边缘功能互相打架
            return nil
        }

        if store.bool("WheelAltControl", true), event.flags.contains(.maskAlternate) {
            let now = CACurrentMediaTime()
            if now - lastVolumeFire > 0.12 {
                lastVolumeFire = now
                runner.run([["Volume", delta > 0 ? "+4" : "-4"]] as [[String]])
                return nil
            }
        }
        return Unmanaged.passUnretained(event)
    }

    /// 音量/亮度这类可连续累加的动作
    static func isContinuousActions(_ actions: [Any]) -> Bool {
        actions.contains { item in
            guard let row = item as? [Any], let cmd = row.first as? String else { return false }
            let c = cmd.lowercased()
            return c == "volume" || c == "brightness"
        }
    }

    /// 标签页切换：`Ctrl+Tab` / `Ctrl+Shift+Tab`，属于要快速连发的动作
    static func isTabSwitchActions(_ actions: [Any]) -> Bool {
        actions.contains { item in
            guard let row = item as? [Any], let cmd = row.first as? String,
                  cmd.lowercased() == "sendkeys", let spec = row.dropFirst().first as? String else { return false }
            let s = ActionRunner.normalizeMacSymbols(spec).uppercased()
            // Ctrl+Tab / Cmd+Shift+[ / ] 都算切标签页，前者没有 Shift
            return s.contains("TAB") || (s.contains("SHIFT") && (s.contains("]") || s.contains("[")))
        }
    }

    /// unit 为「触发间隔」（秒），来自 WheelEdge.Throttle（毫秒）。
    /// 连续动作按 unit、切标签页略快、其他动作放慢 5 倍；unit=0 时用内置默认档。
    static func edgeThrottle(for actions: [Any], unit: CFTimeInterval = 0) -> CFTimeInterval {
        if unit > 0 {
            if isContinuousActions(actions) { return unit }
            if isTabSwitchActions(actions) { return unit * 0.67 }
            return unit * 5
        }
        if isContinuousActions(actions) { return 0.06 }
        if isTabSwitchActions(actions) { return 0.04 }
        return 0.30
    }

    /// 边缘判定：四边都是屏幕物理边缘的窄条，宽度统一由 WheelEdge.EdgeWidth 控制。
    /// 抽出纯函数便于自检。
    static func edgeName(_ p: CGPoint, frame: CGRect, visible: CGRect, band: CGFloat = 6) -> String? {
        let width = max(1, band)
        if p.x <= frame.minX + width { return "Left" }
        if p.x >= frame.maxX - width { return "Right" }
        if p.y <= frame.minY + width { return "Bottom" }
        if p.y >= frame.maxY - width { return "Top" }
        return nil
    }

    /// CGRect.contains 是半开区间：屏幕最顶端 y == frame.maxY 会被判为“不在屏幕内”。
    /// 边缘触发必须覆盖这条边界，所以用闭区间并留 1pt 容差。
    static func screenFrameContains(_ p: CGPoint, in frame: CGRect) -> Bool {
        p.x >= frame.minX - 1 && p.x <= frame.maxX + 1 &&
        p.y >= frame.minY - 1 && p.y <= frame.maxY + 1
    }

    private func edgeUnderCursor() -> String? {
        let p = CGEvent(source: nil)?.location ?? .zero
        let cocoa = Overlay.cocoaPoint(p)
        let screen = NSScreen.screens.first { Self.screenFrameContains(cocoa, in: $0.frame) } ?? NSScreen.main
        guard let screen else { return nil }
        let width = CGFloat((store.dict("WheelEdge")?["EdgeWidth"] as? NSNumber)?.doubleValue ?? 6)
        return Self.edgeName(cocoa, frame: screen.frame, visible: screen.visibleFrame, band: width)
    }

    private func handleOtherDown(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        guard store.boolValue("WheelEdge.Open") else { return Unmanaged.passUnretained(event) }
        guard let edge = edgeUnderCursor(),
              let cfg = store.dict("WheelEdge"),
              let detail = cfg[edge] as? [String: Any],
              (detail["Valid"] as? Bool ?? false),
              let actions = detail["PressActions"] as? [Any], !actions.isEmpty else {
            return Unmanaged.passUnretained(event)
        }
        runner.run(actions, label: detail["Name"] as? String ?? edge)
        return nil
    }

    // MARK: - Alt 拖动窗口

    private func handleLeftDown(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        guard store.bool("AltDrag", true), event.flags.contains(.maskAlternate) else {
            return Unmanaged.passUnretained(event)
        }
        let p = event.location
        if let win = windowAt(p) {
            altDragWindow = win
            altDragLast = p
            return nil
        }
        return Unmanaged.passUnretained(event)
    }

    private func handleLeftDragged(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        guard let win = altDragWindow else { return Unmanaged.passUnretained(event) }
        let p = event.location
        let dx = p.x - altDragLast.x
        let dy = p.y - altDragLast.y
        guard abs(dx) > 0.5 || abs(dy) > 0.5 else { return nil }
        altDragLast = p

        var pos = CGPoint.zero
        var posRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(win, kAXPositionAttribute as CFString, &posRef) == .success,
           let posRef, AXValueGetValue(unsafeBitCast(posRef, to: AXValue.self), .cgPoint, &pos) {
            pos.x += dx
            pos.y += dy
            if let v = AXValueCreate(.cgPoint, &pos) {
                AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, v)
            }
        }
        return nil
    }

    private func handleLeftUp(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        guard altDragWindow != nil else { return Unmanaged.passUnretained(event) }
        altDragWindow = nil
        return nil
    }

    private func windowAt(_ p: CGPoint) -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        var el: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &el) == .success,
              let el else { return nil }
        var win: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXWindowAttribute as CFString, &win) == .success, let win {
            return unsafeBitCast(win, to: AXUIElement.self)
        }
        var parent: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parent) == .success, let parent {
            let pEl = unsafeBitCast(parent, to: AXUIElement.self)
            var w2: CFTypeRef?
            if AXUIElementCopyAttributeValue(pEl, kAXWindowAttribute as CFString, &w2) == .success, let w2 {
                return unsafeBitCast(w2, to: AXUIElement.self)
            }
        }
        return nil
    }

    // MARK: - 触发角

    private func startCornerTimer() {
        cornerTimer?.invalidate()
        // 只用 common mode：scheduledTimer 会把 timer 绑到 default mode，
        // 再 add(.common) 会造成同一 timer 在多 mode 注册、轮询频率翻倍
        let t = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            self?.pollCorners()
        }
        RunLoop.main.add(t, forMode: .common)
        cornerTimer = t
    }

    private func pollCorners() {
        guard !isPaused, gestureActive == false, altDragWindow == nil else { hoverCorner = nil; return }
        guard let cfg = store.dict("HotCorner"), (cfg["Open"] as? Bool ?? false) else {
            hoverCorner = nil
            return
        }
        let p = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(p) }) else { return }
        let f = screen.frame
        let band: CGFloat = 4
        var corner: String?
        if p.x <= f.minX + band {
            corner = p.y >= f.midY ? "TopLeft" : "BottomLeft"
        } else if p.x >= f.maxX - band {
            corner = p.y >= f.midY ? "TopRight" : "BottomRight"
        }
        guard let corner else {
            hoverCorner = nil
            return
        }
        let now = CACurrentMediaTime()
        if hoverCorner != corner {
            hoverCorner = corner
            cornerSince = now
            return
        }
        guard now - cornerSince > 0.18, now - lastCornerFire > 1.2 else { return }
        guard let detail = cfg[corner] as? [String: Any],
              (detail["Valid"] as? Bool ?? false),
              let actions = detail["Actions"] as? [Any], !actions.isEmpty else { return }
        lastCornerFire = now
        hoverCorner = nil
        runner.run(actions, label: detail["Name"] as? String ?? corner)
    }
}
