import Foundation
import CoreGraphics

/// 形状手势匹配
///
/// 原版 MouseInc 除了 U/D/L/R 方向序列，还能识别 S、圆圈、四边形这类形状：
/// 模板存在 `Gestures[].Data` 里（x/y 交替的轨迹点）。这里把用户轨迹和每个模板
/// 都重采样 + 归一化成等长点链，再用 DTW 算平均距离，取最接近且低于阈值的那个。
enum GestureShape {
    /// 重采样后的点数
    static let sampleCount = 24
    /// 判定阈值（归一化后单位框内的 DTW 平均距离），越小越严格
    static let threshold: CGFloat = 0.115

    struct Template {
        let sign: String
        let points: [CGPoint]
    }

    /// 把配置里的 Data 数组（x, y, x, y…）转成点列
    static func points(from data: [Any]) -> [CGPoint] {
        var nums: [CGFloat] = []
        nums.reserveCapacity(data.count)
        for item in data {
            if let n = item as? NSNumber { nums.append(CGFloat(n.doubleValue)) }
            else if let d = item as? Double { nums.append(CGFloat(d)) }
            else if let i = item as? Int { nums.append(CGFloat(i)) }
            else { return [] }
        }
        guard nums.count >= 8 else { return [] }
        var out: [CGPoint] = []
        var i = 0
        while i + 1 < nums.count {
            out.append(CGPoint(x: nums[i], y: nums[i + 1]))
            i += 2
        }
        return out
    }

    /// 去重 → 等弧长重采样 → 等比缩放到单位框（保持长宽比）
    static func normalize(_ points: [CGPoint], samples: Int = sampleCount) -> [CGPoint] {
        var input: [CGPoint] = []
        input.reserveCapacity(points.count)
        for p in points {
            if let last = input.last, hypot(p.x - last.x, p.y - last.y) < 0.5 { continue }
            input.append(p)
        }
        guard input.count >= 2 else { return [] }

        let resampled = resample(input, count: samples)
        guard resampled.count >= 2 else { return resampled }

        var minX = resampled[0].x, maxX = minX
        var minY = resampled[0].y, maxY = minY
        for p in resampled {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        let scale = max(maxX - minX, maxY - minY)
        guard scale > 0 else { return resampled.map { _ in .zero } }
        return resampled.map { CGPoint(x: ($0.x - minX) / scale, y: ($0.y - minY) / scale) }
    }

    private static func resample(_ points: [CGPoint], count: Int) -> [CGPoint] {
        guard points.count > 1, count > 1 else { return points }
        var total: CGFloat = 0
        for i in 1..<points.count {
            total += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
        }
        guard total > 0 else { return Array(repeating: points[0], count: count) }

        let step = total / CGFloat(count - 1)
        var out: [CGPoint] = [points[0]]
        var prev = points[0]
        var acc: CGFloat = 0
        var i = 1

        while i < points.count && out.count < count {
            let cur = points[i]
            let seg = hypot(cur.x - prev.x, cur.y - prev.y)
            if seg > 0 {
                if acc + seg >= step {
                    let t = (step - acc) / seg
                    let np = CGPoint(x: prev.x + (cur.x - prev.x) * t, y: prev.y + (cur.y - prev.y) * t)
                    out.append(np)
                    prev = np
                    acc = 0
                } else {
                    acc += seg
                    prev = cur
                    i += 1
                }
            } else {
                i += 1
            }
        }
        while out.count < count { out.append(points[points.count - 1]) }
        return out
    }

    /// DTW 平均距离（已按点数归一化）
    static func distance(_ a: [CGPoint], _ b: [CGPoint]) -> CGFloat {
        guard !a.isEmpty, !b.isEmpty else { return .greatestFiniteMagnitude }
        let n = a.count, m = b.count
        var prev = [CGFloat](repeating: .greatestFiniteMagnitude, count: m + 1)
        var cur = prev
        prev[0] = 0
        for i in 1...n {
            cur[0] = .greatestFiniteMagnitude
            for j in 1...m {
                let d = hypot(a[i - 1].x - b[j - 1].x, a[i - 1].y - b[j - 1].y)
                cur[j] = d + min(prev[j], min(cur[j - 1], prev[j - 1]))
            }
            swap(&prev, &cur)
        }
        return prev[m] / CGFloat(n + m)
    }

    /// 允许从另一端起笔：取正序 / 逆序里更小的那个距离。
    /// 注意：方向型手势（UP-DOWN、/ UP、\\ DOWN …）不能双向匹配，
    /// 否则 "/ UP" 与 "/ DOWN" 是同一条线的正反两个方向，会被当成同一个手势。
    static func shapeDistance(_ a: [CGPoint], _ b: [CGPoint]) -> CGFloat {
        min(distance(a, b), distance(a, Array(b.reversed())))
    }

    /// 模板是否对起笔方向敏感：方向序列和斜向手势必须区分正反向；
    /// S / 圆圈这类形状才允许从任一端起笔。
    private static func isDirectional(_ sign: String) -> Bool {
        let s = sign.uppercased()
        if s.contains("/") || s.contains("\\") { return true }
        let canon = GestureSign.canonical(s)
        return !canon.isEmpty && canon.allSatisfy { "UDLR".contains($0) }
    }

    /// 在模板里找最接近的符号
    static func bestMatch(_ trace: [CGPoint], templates: [Template],
                          threshold limit: CGFloat = threshold) -> (sign: String, distance: CGFloat)? {
        guard trace.count >= 6, !templates.isEmpty else { return nil }
        let norm = normalize(trace)
        guard norm.count >= 2 else { return nil }

        var best: (sign: String, distance: CGFloat)?
        for t in templates {
            guard t.points.count >= 6 else { continue }
            // 方向型只按起笔顺序比较，避免 "/" 上下斜互相抢答；其余形状仍支持反向起笔
            let d = isDirectional(t.sign) ? distance(norm, t.points) : shapeDistance(norm, t.points)
            if best == nil || d < best!.distance {
                best = (t.sign, d)
            }
        }
        guard let best, best.distance <= limit else { return nil }
        return best
    }

    /// 预先把配置里的 Gestures 归一化缓存起来（只保留带 Data 的形状模板）
    static func templates(from gestures: [[String: Any]]) -> [Template] {
        var out: [Template] = []
        for row in gestures {
            guard let sign = row["Sign"] as? String,
                  let data = row["Data"] as? [Any] else { continue }
            let pts = points(from: data)
            guard pts.count >= 6 else { continue }
            let norm = normalize(pts)
            guard norm.count >= 6 else { continue }
            out.append(Template(sign: sign, points: norm))
        }
        return out
    }
}
