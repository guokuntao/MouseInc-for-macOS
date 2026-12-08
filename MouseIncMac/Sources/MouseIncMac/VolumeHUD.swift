import Cocoa

/// 自绘音量 HUD（仅用于 --voldemo 对比调试）。
/// 正常音量动作现在直接发系统媒体键，由 macOS 弹出原生 HUD，不再走这里。
final class VolumeHUD {
    private static var panel: NSPanel?
    private static var iconView: NSImageView?
    private static var segments: [NSView] = []
    private static var hideWork: DispatchWorkItem?

    static let segmentCountForTest = 16
    private static let segmentCount = segmentCountForTest

    /// - Parameter level: 0.0 ~ 1.0 的音量；muted 时 icon 换成静音
    static func show(level: Float, muted: Bool = false, seconds: Double = 1.2) {
        DispatchQueue.main.async {
            guard let screen = frontScreen() else { return }
            let w: CGFloat = 170, h: CGFloat = 170
            let frame = NSRect(x: (screen.frame.midX - w / 2).rounded(),
                               y: (screen.frame.midY - h / 2).rounded(),
                               width: w, height: h)

            let p = ensurePanel(frame)
            p.setFrame(frame, display: false)

            let box = ensureContent(frame.size)
            box.layer?.backgroundColor = NSColor(calibratedWhite: 0.32, alpha: 0.82).cgColor

            // 图标
            let icon = ensureIcon()
            let sym = muted ? "speaker.slash.fill" : (level <= 0.001 ? "speaker.fill" :
                      (level < 0.34 ? "speaker.wave.1.fill" :
                       (level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill")))
            icon.image = NSImage(systemSymbolName: sym, accessibilityDescription: nil)
            icon.contentTintColor = .white
            icon.frame = NSRect(x: 0, y: 88, width: w, height: 44)

            // 16 段音量条
            ensureSegments(in: box)
            let filled = Int((level * Float(segmentCount)).rounded())
            for (i, seg) in segments.enumerated() {
                seg.layer?.backgroundColor = (muted || i < filled)
                    ? NSColor.white.withAlphaComponent(muted ? 0.28 : (i < filled ? 0.92 : 0.18)).cgColor
                    : NSColor.white.withAlphaComponent(0.18).cgColor
            }

            p.alphaValue = 1
            p.orderFrontRegardless()

            hideWork?.cancel()
            let work = DispatchWorkItem { fadeOut() }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        }
    }

    static func dismiss() {
        DispatchQueue.main.async {
            hideWork?.cancel()
            hideWork = nil
            panel?.orderOut(nil)
        }
    }

    private static func fadeOut() {
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            panel.animator().alphaValue = 0
        } completionHandler: {
            panel.orderOut(nil)
            panel.alphaValue = 1
        }
    }

    private static func frontScreen() -> NSScreen? {
        let mouse = CGEvent(source: nil)?.location ?? .zero
        return NSScreen.screens.first(where: { $0.frame.contains(Overlay.cocoaPoint(mouse)) }) ?? NSScreen.main
    }

    private static func ensurePanel(_ frame: NSRect) -> NSPanel {
        if let panel { return panel }
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel = p
        return p
    }

    private static var contentBox: NSView?

    private static func ensureContent(_ size: CGSize) -> NSView {
        if let box = contentBox { return box }
        let v = NSView(frame: NSRect(origin: .zero, size: size))
        v.wantsLayer = true
        v.layer?.cornerRadius = 18
        v.layer?.masksToBounds = true
        panel?.contentView = v
        contentBox = v
        return v
    }

    private static func ensureIcon() -> NSImageView {
        if let icon = iconView { return icon }
        let iv = NSImageView(frame: .zero)
        iv.imageScaling = .scaleProportionallyDown
        panel?.contentView?.addSubview(iv)
        iconView = iv
        return iv
    }

    private static func ensureSegments(in box: NSView) {
        guard segments.isEmpty else { return }
        let count = segmentCount
        let totalW: CGFloat = 116
        let segW: CGFloat = 5.5
        let gap: CGFloat = (totalW - segW * CGFloat(count)) / CGFloat(count - 1)
        for i in 0..<count {
            let v = NSView(frame: NSRect(x: (170 - totalW) / 2 + CGFloat(i) * (segW + gap),
                                         y: 52, width: segW, height: 13))
            v.wantsLayer = true
            v.layer?.cornerRadius = 1.5
            box.addSubview(v)
            segments.append(v)
        }
    }
}
