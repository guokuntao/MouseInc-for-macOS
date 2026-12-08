import AppKit
import CoreGraphics

let S: CGFloat = 1024
let cs = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(data: nil, width: Int(S), height: Int(S),
                          bitsPerComponent: 8, bytesPerRow: 0,
                          space: cs,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    exit(1)
}

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: a)
}

// 圆角矩形底（近似 macOS squircle）
let inset: CGFloat = 64
let rect = CGRect(x: inset, y: inset, width: S - inset * 2, height: S - inset * 2)
let radius: CGFloat = (S - inset * 2) * 0.2237
let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

ctx.saveGState()
ctx.addPath(path)
ctx.clip()

// 渐变背景
let grad = CGGradient(colorsSpace: cs,
                      colors: [color(0x5B6CFF), color(0x8E4DFF), color(0xC13FD6)] as CFArray,
                      locations: [0, 0.55, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: rect.minX, y: rect.maxY),
                       end: CGPoint(x: rect.maxX, y: rect.minY), options: [])

// 左上高光
let hi = CGGradient(colorsSpace: cs,
                    colors: [color(0xFFFFFF, 0.26), color(0xFFFFFF, 0.0)] as CFArray,
                    locations: [0, 1])!
ctx.drawRadialGradient(hi,
                       startCenter: CGPoint(x: rect.minX + 210, y: rect.maxY - 190), startRadius: 0,
                       endCenter: CGPoint(x: rect.minX + 210, y: rect.maxY - 190), endRadius: 560,
                       options: [])

// 手势轨迹：左上起笔 → 下坠 → 右上收笔（∪ 形）
let trail = CGMutablePath()
trail.move(to: CGPoint(x: 268, y: 650))
trail.addCurve(to: CGPoint(x: 516, y: 296),
               control1: CGPoint(x: 268, y: 430),
               control2: CGPoint(x: 352, y: 296))
trail.addCurve(to: CGPoint(x: 764, y: 650),
               control1: CGPoint(x: 680, y: 296),
               control2: CGPoint(x: 764, y: 452))

ctx.setLineCap(.round)
ctx.setLineJoin(.round)
// 外发光
ctx.addPath(trail)
ctx.setStrokeColor(color(0xFFFFFF, 0.14))
ctx.setLineWidth(106)
ctx.strokePath()
// 主线
ctx.addPath(trail)
ctx.setStrokeColor(color(0xFFFFFF))
ctx.setLineWidth(74)
ctx.strokePath()

// 起笔圆点
ctx.setFillColor(color(0xFFFFFF))
ctx.fillEllipse(in: CGRect(x: 268 - 30, y: 650 - 30, width: 60, height: 60))

// 收笔箭头：沿末段切线方向的实心三角
let tip = CGPoint(x: 764, y: 766)
let dir = CGVector(dx: 0.06, dy: 1.0) // 末端切线朝上
let dlen = sqrt(dir.dx * dir.dx + dir.dy * dir.dy)
let ux = dir.dx / dlen, uy = dir.dy / dlen
let px = -uy, py = ux // 法线
let back: CGFloat = 134, half: CGFloat = 100
let arrow = CGMutablePath()
arrow.move(to: tip)
arrow.addLine(to: CGPoint(x: tip.x - ux * back + px * half, y: tip.y - uy * back + py * half))
arrow.addLine(to: CGPoint(x: tip.x - ux * back - px * half, y: tip.y - uy * back - py * half))
arrow.closeSubpath()
ctx.addPath(arrow)
ctx.setFillColor(color(0xFFFFFF))
ctx.fillPath()

// 鼠标指针（白色描边的小箭头，压低存在感）
ctx.restoreGState()

// 内部描边，让圆角更立体
ctx.saveGState()
ctx.addPath(path)
ctx.setStrokeColor(color(0xFFFFFF, 0.22))
ctx.setLineWidth(3)
ctx.strokePath()
ctx.restoreGState()

guard let img = ctx.makeImage() else { exit(1) }
let rep = NSBitmapImageRep(cgImage: img)
guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/icon_1024.png"
try! png.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
