import Cocoa

/// 轻量提示气泡（对应原版右下角通知）
final class HUD {
    private static var window: NSPanel?
    private static var work: DispatchWorkItem?

    static func show(_ text: String, seconds: Double = 1.6) {
        DispatchQueue.main.async {
            guard let screen = NSScreen.main else { return }
            let font = NSFont.systemFont(ofSize: 15, weight: .medium)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
            let size = (text as NSString).size(withAttributes: attrs)
            let pad: CGFloat = 14
            let w = size.width + pad * 2
            let h = size.height + pad
            let frame = NSRect(x: screen.frame.midX - w / 2, y: screen.visibleFrame.minY + 90, width: w, height: h)

            if window == nil {
                let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
                p.isOpaque = false
                p.backgroundColor = .clear
                p.hasShadow = true
                p.ignoresMouseEvents = true
                p.level = .floating
                p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
                window = p
            }
            window?.setFrame(frame, display: true)

            let bg = NSView(frame: NSRect(origin: .zero, size: frame.size))
            bg.wantsLayer = true
            bg.layer?.cornerRadius = 10
            bg.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.78).cgColor

            let label = NSTextField(labelWithString: text)
            label.font = font
            label.textColor = .white
            label.alignment = .center
            label.frame = NSRect(x: pad, y: (h - size.height) / 2, width: size.width, height: size.height)
            bg.addSubview(label)
            window?.contentView = bg
            window?.orderFrontRegardless()

            work?.cancel()
            let w2 = DispatchWorkItem { window?.orderOut(nil) }
            work = w2
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w2)
        }
    }
}
