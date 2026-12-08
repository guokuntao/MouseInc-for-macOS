import Foundation

/// 手势符号的规范化：把 "UP-DOWN"、"上右下"、"UR" 等写法统一成方向字母序列
enum GestureSign {
    static func directions(from sign: String) -> [Character] {
        var normalized = sign.uppercased()
        normalized = normalized
            .replacingOccurrences(of: "上", with: "U")
            .replacingOccurrences(of: "下", with: "D")
            .replacingOccurrences(of: "左", with: "L")
            .replacingOccurrences(of: "右", with: "R")

        var out: [Character] = []
        var token = ""

        func flush() {
            guard !token.isEmpty else { return }
            out.append(contentsOf: mapToken(token))
            token = ""
        }

        for ch in normalized {
            if ch.isASCII && ch.isLetter {
                token.append(ch)
            } else {
                flush()
            }
        }
        flush()
        return out
    }

    private static func mapToken(_ token: String) -> [Character] {
        switch token {
        case "UP", "U": return ["U"]
        case "DOWN", "D": return ["D"]
        case "LEFT", "L": return ["L"]
        case "RIGHT", "R": return ["R"]
        case "UPPER": return ["U"]
        case "LOWER": return ["D"]
        default:
            // "UL" / "DR" 这种缩写
            let letters = token.filter { "UDLR".contains($0) }
            if !letters.isEmpty && letters.count == token.count {
                return Array(letters)
            }
            return []
        }
    }

    static func canonical(_ sign: String) -> String {
        String(directions(from: sign))
    }

    /// 是否为纯方向序列（UP / DOWN / LEFT-RIGHT ...）。
    /// 斜向符号（/ UP、\ DOWN）虽然规范化后也是 U/D，但属于独立形状手势，
    /// 不能与垂直方向混为一谈，否则会被 MatchCustom 的 UP 抢答。
    static func isPureDirection(_ sign: String) -> Bool {
        let upper = sign.uppercased()
        guard !upper.contains("/") && !upper.contains("\\") else { return false }
        return !canonical(sign).isEmpty
    }
}
