import Cocoa

/// 手势识别结果提示
///
/// 原版 MouseInc 把识别结果显示在屏幕下方中间，而不是跟着轨迹走。
/// 这里固定在 Dock（任务栏）上沿之上、水平居中，与手势轨迹完全分离。
final class GestureTip {
    private static var panel: NSPanel?
    private static var box: NSView?
    private static var label: NSTextField?
    private static var hideWork: DispatchWorkItem?

    static func show(_ text: String, success: Bool, fontSize: CGFloat = 22, seconds: Double = 0.9) {
        DispatchQueue.main.async {
            guard !text.isEmpty, let screen = frontScreen() else { return }

            let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
            let measure = (text as NSString).size(withAttributes: [.font: font])
            let hPad: CGFloat = 20, vPad: CGFloat = 10
            let w = ceil(measure.width) + hPad * 2
            let h = ceil(measure.height) + vPad * 2

            // visibleFrame 已经扣掉菜单栏和 Dock，minY 就是 Dock 上沿
            let vf = screen.visibleFrame
            let frame = NSRect(x: (vf.midX - w / 2).rounded(), y: vf.minY + 18, width: w, height: h)

            let panel = ensurePanel(frame)
            panel.setFrame(frame, display: false)

            let box = ensureContent()
            box.frame = NSRect(origin: .zero, size: frame.size)
            box.layer?.backgroundColor = NSColor.black.withAlphaComponent(success ? 0.74 : 0.78).cgColor
            box.layer?.borderColor = (success
                ? NSColor.white.withAlphaComponent(0.10)
                : NSColor.systemRed.withAlphaComponent(0.55)).cgColor
            box.layer?.borderWidth = 1

            let label = ensureLabel()
            label.stringValue = text
            label.font = font
            label.textColor = success ? .white : .systemRed
            label.frame = NSRect(x: hPad, y: (h - measure.height) / 2, width: measure.width, height: measure.height)

            panel.alphaValue = 1
            panel.orderFrontRegardless()
            Log.write("tip \"\(text)\" @ \(Int(frame.midX)),\(Int(frame.minY)) size=\(Int(w))x\(Int(h))")

            hideWork?.cancel()
            let work = DispatchWorkItem { fadeOut(seconds: 0.16) }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        }
    }

    /// 立即收起（下一次手势开始时不残留上一个结果）
    static func dismiss() {
        DispatchQueue.main.async {
            hideWork?.cancel()
            hideWork = nil
            panel?.orderOut(nil)
        }
    }

    private static func fadeOut(seconds: Double) {
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = seconds
            panel.animator().alphaValue = 0
        } completionHandler: {
            panel.orderOut(nil)
            panel.alphaValue = 1
        }
    }

    private static func ensurePanel(_ frame: NSRect) -> NSPanel {
        if let panel { return panel }
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        // 高于 Dock，确保浮在任务栏之上
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel = p
        return p
    }

    private static func ensureContent() -> NSView {
        if let box { return box }
        let v = NSView(frame: .zero)
        v.wantsLayer = true
        v.layer?.cornerRadius = 10
        v.layer?.masksToBounds = true
        panel?.contentView = v
        box = v
        return v
    }

    private static func ensureLabel() -> NSTextField {
        if let label { return label }
        let l = NSTextField(labelWithString: "")
        l.alignment = .center
        l.drawsBackground = false
        l.isBezeled = false
        l.isEditable = false
        box?.addSubview(l)
        label = l
        return l
    }

    /// 鼠标所在屏幕（多显示器时提示跟着当前操作的屏幕）
    private static func frontScreen() -> NSScreen? {
        let loc = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(loc, $0.frame, false) } ?? NSScreen.main
    }
}
