import Cocoa

/// 按键回显（Keycast）：屏幕上悬浮显示按下的按键
final class KeycastOverlay {
    private var window: NSPanel?
    private var label: NSTextField?
    private var items: [String] = []
    private var hideWork: DispatchWorkItem?
    private var config: [String: Any] = [:]

    func configure(_ cfg: [String: Any]?) {
        config = cfg ?? [:]
    }

    var isEnabled: Bool { config["Open"] as? Bool ?? false }

    func push(_ text: String) {
        guard isEnabled else { return }
        if (config["IgnoreSingle"] as? Bool ?? false) && text.count <= 1 { return }

        DispatchQueue.main.async {
            self.items.append(text)
            if self.items.count > 6 { self.items.removeFirst() }
            self.updateWindow()
            self.scheduleHide()
        }
    }

    func clear() {
        DispatchQueue.main.async {
            self.items.removeAll()
            self.window?.orderOut(nil)
        }
    }

    private func scheduleHide() {
        hideWork?.cancel()
        let fade = max(1, (config["Fade"] as? Int ?? 5))
        let work = DispatchWorkItem { [weak self] in
            self?.items.removeAll()
            self?.window?.orderOut(nil)
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(fade), execute: work)
    }

    private func updateWindow() {
        guard let screen = NSScreen.main else { return }
        let fontSize = CGFloat(config["FontSize"] as? Int ?? 32)
        let x = CGFloat(config["X"] as? Int ?? 40)
        let y = CGFloat(config["Y"] as? Int ?? 84)

        let text = items.joined(separator: "  ")
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .semibold)
        let bg = NSColor(hex: config["BackgroundColor"] as? String ?? "#353535").withAlphaComponent(0.85)
        let fg = NSColor(hex: config["TextColor"] as? String ?? "#FFFFFF")

        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fg]
        let size = (text as NSString).size(withAttributes: attrs)

        let pad: CGFloat = fontSize * 0.55
        let w = size.width + pad * 2
        let h = size.height + pad * 1.2

        var originX = screen.frame.minX + x
        if x < 0 { originX = screen.frame.maxX + x - w }
        var originY = screen.frame.maxY - y - h
        if y < 0 { originY = screen.frame.minY - y + h - h }

        let frame = NSRect(x: originX, y: originY, width: w, height: h)

        if window == nil {
            let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

            let bgView = NSView(frame: NSRect(origin: .zero, size: frame.size))
            bgView.wantsLayer = true
            bgView.layer?.cornerRadius = 10
            bgView.layer?.backgroundColor = bg.cgColor
            panel.contentView = bgView

            let l = NSTextField(labelWithString: text)
            l.font = font
            l.textColor = fg
            l.alignment = .center
            l.frame = NSRect(x: pad, y: (h - size.height) / 2, width: size.width, height: size.height)
            bgView.addSubview(l)

            window = panel
            label = l
        }

        window?.setFrame(frame, display: true)
        label?.stringValue = text
        label?.font = font
        label?.textColor = fg
        label?.frame = NSRect(x: pad, y: (h - size.height) / 2, width: size.width, height: size.height)
        window?.contentView?.layer?.backgroundColor = bg.cgColor
        window?.orderFrontRegardless()
    }
}

extension NSColor {
    convenience init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 {
            s = s.map { "\($0)\($0)" }.joined()
        }
        var value: UInt64 = 0
        Scanner(string: s).scanHexInt64(&value)
        let r = CGFloat((value >> 16) & 0xFF) / 255
        let g = CGFloat((value >> 8) & 0xFF) / 255
        let b = CGFloat(value & 0xFF) / 255
        self.init(calibratedRed: r, green: g, blue: b, alpha: 1)
    }
}
