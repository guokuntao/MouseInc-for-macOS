import CoreGraphics

/// 轨迹 → 方向字母序列（U/D/L/R）
enum GestureRecognizer {
    /// Ramer–Douglas–Peucker 折线简化
    static func simplify(_ points: [CGPoint], epsilon: CGFloat) -> [CGPoint] {
        guard points.count > 2 else { return points }
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true
        simplifySegment(points, 0, points.count - 1, epsilon, &keep)
        return points.enumerated().filter { keep[$0.offset] }.map(\.element)
    }

    private static func simplifySegment(_ pts: [CGPoint], _ first: Int, _ last: Int, _ eps: CGFloat, _ keep: inout [Bool]) {
        guard last > first + 1 else { return }
        let a = pts[first], b = pts[last]
        var maxDist: CGFloat = 0
        var index = first
        for i in (first + 1)..<last {
            let d = perpendicularDistance(pts[i], a, b)
            if d > maxDist {
                maxDist = d
                index = i
            }
        }
        if maxDist > eps {
            keep[index] = true
            simplifySegment(pts, first, index, eps, &keep)
            simplifySegment(pts, index, last, eps, &keep)
        }
    }

    private static func perpendicularDistance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        if abs(dx) < 0.0001 && abs(dy) < 0.0001 {
            return hypot(p.x - a.x, p.y - a.y)
        }
        let num = abs(dy * p.x - dx * p.y + b.x * a.y - b.y * a.x)
        return num / hypot(dx, dy)
    }

    static func pathLength(_ points: [CGPoint]) -> CGFloat {
        guard points.count > 1 else { return 0 }
        var total: CGFloat = 0
        for i in 1..<points.count {
            total += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
        }
        return total
    }

    /// 方向序列，例如 [U, R] 表示先上后右
    static func letters(from points: [CGPoint], minSegment: CGFloat = 24) -> [Character] {
        guard points.count >= 2 else { return [] }
        let simplified = simplify(points, epsilon: 10)
        var out: [Character] = []

        var i = 1
        var anchor = simplified[0]
        while i < simplified.count {
            let p = simplified[i]
            let dx = p.x - anchor.x
            let dy = p.y - anchor.y
            if hypot(dx, dy) >= minSegment {
                let letter: Character
                if abs(dx) >= abs(dy) {
                    letter = dx > 0 ? "R" : "L"
                } else {
                    letter = dy > 0 ? "D" : "U"
                }
                if out.last != letter { out.append(letter) }
                anchor = p
            }
            i += 1
        }

        // 若相邻同向字母被合并后为空，用整体位移兜底
        if out.isEmpty {
            let a = simplified.first!, b = simplified.last!
            let dx = b.x - a.x, dy = b.y - a.y
            if hypot(dx, dy) >= minSegment {
                out.append(abs(dx) >= abs(dy) ? (dx > 0 ? "R" : "L") : (dy > 0 ? "D" : "U"))
            }
        }
        return out
    }
}
