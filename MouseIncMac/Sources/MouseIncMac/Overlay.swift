import Cocoa

/// 手势轨迹与结果提示的顶层透明窗口（原版由 GDI 直接画在屏幕上）
///
/// 线程模型：`begin/update` 由事件 Tap 线程调用，`flush/finish/hide` 在主线程执行。
/// 注意 AppKit 不是线程安全的，因此事件线程绝不直接触碰 NSWindow，
/// 只读取加锁的 `originSnapshot`（Cocoa 坐标原点），再交回主线程渲染。
final class Overlay {
    private var window: NSWindow?
    private var view: TraceView?
    private(set) var isVisible = false

    private let lock = NSLock()
    /// 窗口原点缓存（只在主线程写）
    private var originSnapshot = CGPoint.zero
    /// 待渲染的最新一帧（主线程合并高频拖动，避免 async 任务堆积）
    private var pending: [CGPoint]?
    private var flushScheduled = false
    /// begin 的 AppKit 初始化是否已完成。完成前丢弃拖动帧，
    /// 否则会拿上一次的原点去换算，轨迹会画到屏幕外。
    private var ready = false
    /// 手势代次：防止上一轮的淡出 completion 把刚开始的新手势关掉
    private var generation = 0

    func begin(color: NSColor, width: CGFloat) {
        lock.lock()
        generation += 1
        ready = false
        lock.unlock()

        onMain {
            self.isVisible = true
            let frame = Self.unionFrame()

            self.lock.lock()
            self.originSnapshot = frame.origin
            self.pending = nil
            self.ready = true
            self.lock.unlock()

            if self.window == nil || self.window?.frame != frame {
                self.window?.orderOut(nil)
                let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
                w.backgroundColor = .clear
                w.isOpaque = false
                w.hasShadow = false
                w.ignoresMouseEvents = true
                w.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
                w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
                let v = TraceView(frame: NSRect(origin: .zero, size: frame.size))
                w.contentView = v
                self.window = w
                self.view = v
            }
            self.view?.traceColor = color
            self.view?.traceWidth = width
            self.view?.points = []
            self.view?.windowOrigin = frame.origin
            self.window?.alphaValue = 1
            self.window?.orderFrontRegardless()
        }
    }

    /// 事件线程调用：只做坐标换算，渲染交给主线程且每帧最多一次
    func update(points: [CGPoint]) {
        lock.lock()
        guard ready else { lock.unlock(); return }
        let origin = originSnapshot
        lock.unlock()

        let local = points.map { Self.local($0, origin: origin) }

        lock.lock()
        pending = local
        let needSchedule = !flushScheduled
        flushScheduled = true
        lock.unlock()

        if needSchedule {
            DispatchQueue.main.async { [weak self] in self?.flush() }
        }
    }

    private func flush() {
        lock.lock()
        let frame = pending
        pending = nil
        flushScheduled = false
        lock.unlock()

        guard let frame, let view else { return }
        view.points = frame
        view.needsDisplay = true
    }

    /// 手势结束：轨迹淡出后收起。
    /// 识别结果不在这里绘制 —— 由 `GestureTip` 显示在 Dock 上方居中。
    func endTrace(fade: TimeInterval = 0.12) {
        lock.lock()
        let gen = generation
        lock.unlock()
        onMain {
            guard let window = self.window, window.isVisible else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = fade
                window.animator().alphaValue = 0
            } completionHandler: { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let sameGesture = self.generation == gen
                self.lock.unlock()
                // 淡出期间又开始了新手势：不能把它关掉
                if sameGesture { self.hide() }
            }
        }
    }

    func hide() {
        lock.lock()
        ready = false
        pending = nil
        lock.unlock()
        onMain {
            self.isVisible = false
            self.window?.orderOut(nil)
            self.window?.alphaValue = 1
            self.view?.points = []
            self.view?.needsDisplay = true
        }
    }

    private func onMain(_ block: @escaping () -> Void) {
        if Thread.isMainThread { block() } else { DispatchQueue.main.async(execute: block) }
    }

    private static func unionFrame() -> NSRect {
        var rect = NSScreen.screens.first?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        for s in NSScreen.screens.dropFirst() { rect = rect.union(s.frame) }
        return rect
    }

    /// CG 全局坐标（左上原点）→ Cocoa 全局坐标（左下原点）
    static func cocoaPoint(_ p: CGPoint) -> CGPoint {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 900
        return CGPoint(x: p.x, y: primaryHeight - p.y)
    }

    static func local(_ cgPoint: CGPoint, origin: CGPoint) -> CGPoint {
        let c = cocoaPoint(cgPoint)
        return CGPoint(x: c.x - origin.x, y: c.y - origin.y)
    }
}

final class TraceView: NSView {
    var points: [CGPoint] = []
    var traceColor: NSColor = .systemBlue
    var traceWidth: CGFloat = 4
    var windowOrigin: CGPoint = .zero

    override var isFlipped: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        if points.count > 1 {
            ctx.setStrokeColor(traceColor.cgColor)
            ctx.setLineWidth(traceWidth)
            ctx.beginPath()
            ctx.move(to: points[0])
            for p in points.dropFirst() { ctx.addLine(to: p) }
            ctx.strokePath()

            // 起点
            ctx.setFillColor(traceColor.withAlphaComponent(0.55).cgColor)
            let startR: CGFloat = traceWidth * 1.4
            ctx.fillEllipse(in: CGRect(x: points[0].x - startR, y: points[0].y - startR,
                                       width: startR * 2, height: startR * 2))

            // 箭头
            if points.count > 2 {
                let a = points[points.count - 2], b = points[points.count - 1]
                let ang = atan2(b.y - a.y, b.x - a.x)
                let len = traceWidth * 3.2
                let p1 = CGPoint(x: b.x - len * cos(ang - 0.45), y: b.y - len * sin(ang - 0.45))
                let p2 = CGPoint(x: b.x - len * cos(ang + 0.45), y: b.y - len * sin(ang + 0.45))
                ctx.beginPath()
                ctx.move(to: p1)
                ctx.addLine(to: b)
                ctx.addLine(to: p2)
                ctx.strokePath()
            }
        }
    }
}
