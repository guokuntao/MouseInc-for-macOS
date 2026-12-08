import Foundation

/// 生成设置界面里用的手势预览图（原版由 Windows 宿主下发 data URI，这里用 SVG 复刻）
enum GesturePreview {
    static func map(for cfg: [String: Any]) -> [String: String] {
        var out: [String: String] = ["placeholder": placeholderURI]

        // WheelSwitch 的两项在原版里没有缩略图，这里给个空串让界面按原逻辑跳过
        out["WheelSwitchUp"] = ""
        out["WheelSwitchDown"] = ""

        if let gestures = cfg["Gestures"] as? [[String: Any]] {
            for item in gestures {
                guard let sign = item["Sign"] as? String, !sign.isEmpty else { continue }
                out[sign] = uri(for: sign, data: item["Data"] as? [Any])
            }
        }
        return out
    }

    /// 带 Data 的形状手势（S、圆圈…）按轨迹点绘制，方向手势按 U/D/L/R 折线绘制
    static func uri(for sign: String, data: [Any]? = nil) -> String {
        if let data {
            let pts = GestureShape.points(from: data)
            if pts.count >= 6 {
                return dataURI(svg(for: pts))
            }
        }
        return dataURI(svg(forDirections: GestureSign.directions(from: sign)))
    }

    private static func dataURI(_ svg: String) -> String {
        "data:image/svg+xml;base64," + Data(svg.utf8).base64EncodedString()
    }

    private static let placeholderURI: String = {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="48" height="48" viewBox="0 0 48 48">
          <rect x="4" y="4" width="40" height="40" rx="8" fill="none" stroke="#8b949e" stroke-width="2" stroke-dasharray="4 4"/>
          <path d="M16 24h16M24 16v16" stroke="#8b949e" stroke-width="2" stroke-linecap="round"/>
        </svg>
        """
        return "data:image/svg+xml;base64," + Data(svg.utf8).base64EncodedString()
    }()

    private static func svg(forDirections dirs: [Character]) -> String {
        // 以 48x48 画布，按方向逐段绘制折线，最后加箭头
        let step: CGFloat = 12
        var pts: [CGPoint] = []
        var x: CGFloat = 24, y: CGFloat = 24
        pts.append(CGPoint(x: x, y: y))
        for d in dirs {
            switch d {
            case "U": y -= step
            case "D": y += step
            case "L": x -= step
            case "R": x += step
            default: break
            }
            x = min(max(x, 10), 38)
            y = min(max(y, 10), 38)
            pts.append(CGPoint(x: x, y: y))
        }
        return svg(for: pts)
    }

    /// 把任意点列等比缩放进 48x48 画布并居中
    private static func svg(for raw: [CGPoint]) -> String {
        guard raw.count >= 2 else {
            return """
            <svg xmlns="http://www.w3.org/2000/svg" width="48" height="48" viewBox="0 0 48 48">
              <circle cx="24" cy="24" r="4" fill="none" stroke="#8b949e" stroke-width="2"/>
            </svg>
            """
        }

        let minX = raw.map(\.x).min() ?? 0, maxX = raw.map(\.x).max() ?? 0
        let minY = raw.map(\.y).min() ?? 0, maxY = raw.map(\.y).max() ?? 0
        let w = max(maxX - minX, 0.001), h = max(maxY - minY, 0.001)
        let scale = min(40 / w, 40 / h)
        let dx = (48 - w * scale) / 2 - minX * scale
        let dy = (48 - h * scale) / 2 - minY * scale
        let shifted = raw.map { CGPoint(x: $0.x * scale + dx, y: $0.y * scale + dy) }

        let path = shifted.enumerated().map { i, p in
            (i == 0 ? "M" : "L") + fmt(p)
        }.joined(separator: " ")

        var arrow = ""
        if shifted.count >= 2 {
            let a = shifted[shifted.count - 2], b = shifted[shifted.count - 1]
            let ang = atan2(b.y - a.y, b.x - a.x)
            let len: CGFloat = 6
            let p1 = CGPoint(x: b.x - len * cos(ang - .pi / 7), y: b.y - len * sin(ang - .pi / 7))
            let p2 = CGPoint(x: b.x - len * cos(ang + .pi / 7), y: b.y - len * sin(ang + .pi / 7))
            arrow = """
            <path d="M\(fmt(p1)) L\(fmt(b)) L\(fmt(p2))" fill="none" stroke="#3B9EFF" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"/>
            """
        }

        return """
        <svg xmlns="http://www.w3.org/2000/svg" width="48" height="48" viewBox="0 0 48 48">
          <path d="\(path)" fill="none" stroke="#3B9EFF" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round"/>
          \(arrow)
        </svg>
        """
    }

    private static func fmt(_ p: CGPoint) -> String {
        String(format: "%.1f %.1f", p.x, p.y)
    }
}
