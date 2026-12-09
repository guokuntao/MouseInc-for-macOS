import Cocoa
import CoreGraphics
import Foundation

/// 无 GUI 依赖的自检：验证手势符号解析、轨迹识别、配置默认值
enum SelfTest {
    static func run() -> Bool {
        var failures = 0

        func expect(_ name: String, _ got: String, _ want: String) {
            if got == want {
                print("✓ \(name): \(got)")
            } else {
                print("✗ \(name): got \(got), want \(want)")
                failures += 1
            }
        }

        // 1. 符号解析
        expect("Sign UP", String(GestureSign.directions(from: "UP")), "U")
        expect("Sign UP-DOWN", String(GestureSign.directions(from: "UP-DOWN")), "UD")
        expect("Sign 上右下", String(GestureSign.directions(from: "上右下")), "URD")
        expect("Sign UR", String(GestureSign.directions(from: "UR")), "UR")
        expect("Sign right_left", String(GestureSign.directions(from: "right_left")), "RL")
        expect("canonical", GestureSign.canonical("Left-Right"), "LR")
        // 斜向符号与垂直方向必须分流，否则浏览器 MatchCustom 的 UP 会抢答 "/ UP"
        expect("pure dir UP", String(GestureSign.isPureDirection("UP")), "true")
        expect("pure dir LEFT-RIGHT", String(GestureSign.isPureDirection("LEFT-RIGHT")), "true")
        expect("pure dir / UP", String(GestureSign.isPureDirection("/ UP")), "false")
        expect("pure dir \\ DOWN", String(GestureSign.isPureDirection("\\ DOWN")), "false")
        expect("pure dir S", String(GestureSign.isPureDirection("S")), "false")

        // 亮度增量方向：-5 必须是负步长（曾经符号反了，调暗反而变亮）
        expect("brightness +5 up", String((ActionRunner.brightnessDelta("+5") ?? 0) > 0), "true")
        expect("brightness -5 down", String((ActionRunner.brightnessDelta("-5") ?? 0) < 0), "true")
        expect("brightness -5 magnitude", String(abs(abs(ActionRunner.brightnessDelta("-5") ?? 0) - 0.05) < 0.0001), "true")
        expect("brightness absolute none", String(ActionRunner.brightnessDelta("50") == nil), "true")

        // macOS 符号写法与符号键名
        expect("mac ⌘R", ActionRunner.normalizeMacSymbols("⌘R"), "CMD+R")
        expect("mac ⌥⌘P", ActionRunner.normalizeMacSymbols("⌥⌘P"), "ALT+CMD+P")
        expect("mac ⌘⇧R", ActionRunner.normalizeMacSymbols("⌘⇧R"), "CMD+SHIFT+R")
        expect("symbol [", String(ActionRunner.keyCode(for: "[") != nil), "true")
        expect("symbol ]", String(ActionRunner.keyCode(for: "]") != nil), "true")

        // 2. 轨迹识别（CG 坐标：y 向下为正）
        func line(_ from: CGPoint, _ to: CGPoint, steps: Int = 12) -> [CGPoint] {
            (0...steps).map { i in
                let t = CGFloat(i) / CGFloat(steps)
                return CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
            }
        }
        expect("drag right", String(GestureRecognizer.letters(from: line(.init(x: 100, y: 100), .init(x: 400, y: 104))) ), "R")
        expect("drag up", String(GestureRecognizer.letters(from: line(.init(x: 100, y: 400), .init(x: 103, y: 100)))), "U")
        expect("drag down", String(GestureRecognizer.letters(from: line(.init(x: 100, y: 100), .init(x: 100, y: 400)))), "D")
        expect("drag left", String(GestureRecognizer.letters(from: line(.init(x: 400, y: 100), .init(x: 100, y: 100)))), "L")

        var upThenRight: [CGPoint] = line(.init(x: 200, y: 400), .init(x: 200, y: 200))
        upThenRight += line(.init(x: 200, y: 200), .init(x: 420, y: 200))
        expect("up then right", String(GestureRecognizer.letters(from: upThenRight)), "UR")

        var leftThenDown: [CGPoint] = line(.init(x: 400, y: 200), .init(x: 200, y: 200))
        leftThenDown += line(.init(x: 200, y: 200), .init(x: 200, y: 420))
        expect("left then down", String(GestureRecognizer.letters(from: leftThenDown)), "LD")

        // 轻微抖动不应改变方向
        var shaky: [CGPoint] = []
        for i in 0...20 {
            let t = CGFloat(i) / 20
            shaky.append(CGPoint(x: 200 + (i % 2 == 0 ? 3 : -3), y: 400 - 300 * t))
        }
        expect("shaky up", String(GestureRecognizer.letters(from: shaky)), "U")

        // 3. 灵敏度：0-100，越大越灵敏 → 阈值越小
        let loose = GestureEngine.minimumSegment(startDistance: 16, sensitive: 0, pathLength: 400)
        let mid = GestureEngine.minimumSegment(startDistance: 16, sensitive: 50, pathLength: 400)
        let tight = GestureEngine.minimumSegment(startDistance: 16, sensitive: 100, pathLength: 400)
        expect("sensitive 0 > 50", String(loose > mid), "true")
        expect("sensitive 100 < 50", String(tight < mid), "true")
        expect("sensitive 50 baseline", String(mid == 24), "true")
        let shortT = GestureEngine.minimumSegment(startDistance: 16, sensitive: 50, pathLength: 30)
        expect("short gesture threshold", String(shortT <= 15), "true")

        // 4. 形状手势：S 这类无法用方向序列表达，靠 Gestures[].Data 模板匹配
        let sTemplate: [CGPoint] = [
            CGPoint(x: 860, y: 100), CGPoint(x: 660, y: 80), CGPoint(x: 450, y: 90),
            CGPoint(x: 280, y: 140), CGPoint(x: 180, y: 240), CGPoint(x: 200, y: 360),
            CGPoint(x: 320, y: 460), CGPoint(x: 500, y: 520), CGPoint(x: 680, y: 600),
            CGPoint(x: 800, y: 700), CGPoint(x: 820, y: 820), CGPoint(x: 720, y: 910),
            CGPoint(x: 520, y: 950), CGPoint(x: 300, y: 940), CGPoint(x: 150, y: 900)
        ]
        let templates = [GestureShape.Template(sign: "S", points: GestureShape.normalize(sTemplate))]
        // 换个位置、缩小、带抖动的手写 S
        let drawnS = sTemplate.enumerated().map { i, p in
            CGPoint(x: p.x * 0.45 + 120 + (i % 3 == 0 ? 4 : -3),
                    y: p.y * 0.45 + 60 + (i % 2 == 0 ? 3 : -4))
        }
        expect("draw S", GestureShape.bestMatch(drawnS, templates: templates)?.sign ?? "nil", "S")
        expect("reverse S", GestureShape.bestMatch(Array(drawnS.reversed()), templates: templates)?.sign ?? "nil", "S")
        let straightLine = line(.init(x: 100, y: 500), .init(x: 500, y: 500))
        expect("straight not S", String(GestureShape.bestMatch(straightLine, templates: templates) == nil), "true")
        let circle = (0...40).map { i -> CGPoint in
            let a = CGFloat(i) / 40 * .pi * 2
            return CGPoint(x: 300 + cos(a) * 120, y: 300 + sin(a) * 120)
        }
        expect("circle not S", String(GestureShape.bestMatch(circle, templates: templates) == nil), "true")
        // 高置信阈值（形状优先判定）下仍然分得开
        expect("S high-confidence", GestureShape.bestMatch(drawnS, templates: templates, threshold: 0.09)?.sign ?? "nil", "S")
        expect("straight not high-confidence", String(GestureShape.bestMatch(straightLine, templates: templates, threshold: 0.09) == nil), "true")
        print("  · S 距离=\(String(format: "%.3f", GestureShape.shapeDistance(GestureShape.normalize(drawnS), templates[0].points))), "
              + "直线=\(String(format: "%.3f", GestureShape.shapeDistance(GestureShape.normalize(straightLine), templates[0].points))), "
              + "圆=\(String(format: "%.3f", GestureShape.shapeDistance(GestureShape.normalize(circle), templates[0].points)))")

        // 5. 默认配置可被设置界面消费
        let data = DefaultConfig.json.data(using: .utf8)!
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            expect("default cfg keys", String(obj.keys.count >= 20), "true")
            expect("MatchGlobal count", String((obj["MatchGlobal"] as? [Any])?.count ?? 0), "35")

            // 特殊动作（自定义匹配）：浏览器里关闭 = 关标签页 → Cmd+W，
            // 其它应用不在这组里，仍然走全局的 Window Close
            let custom = obj["MatchCustom"] as? [[String: Any]] ?? []
            let browser = custom.first { ($0["Name"] as? String)?.contains("浏览器") == true }
            expect("browser custom group", String(browser != nil), "true")
            let browserList = browser?["List"] as? [[String: Any]] ?? []
            let browserClose = browserList.first { ($0["Sign"] as? String) == "DOWN-RIGHT" }
            expect("browser close = cmd+w", String(ConfigStore.isPlainCmdW(browserClose?["Actions"])), "true")
            let browserMatch = browser?["Match"] as? [String] ?? []
            expect("browser match has Safari", String(browserMatch.contains("Safari")), "true")
            expect("browser match has Arc", String(browserMatch.contains("Arc")), "true")
            let globalClose = (obj["MatchGlobal"] as? [[String: Any]] ?? [])
                .first { ($0["Sign"] as? String) == "DOWN-RIGHT" }
            let globalActs = globalClose?["Actions"] as? [[String]] ?? []
            expect("global close = Window Close", globalActs.first?.joined(separator: " ") ?? "", "Window Close")
            let preview = GesturePreview.map(for: obj)
            expect("preview has UP", String(preview["UP"]?.hasPrefix("data:image/svg+xml;base64,") ?? false), "true")
            expect("preview placeholder", String(preview["placeholder"] != nil), "true")
            expect("preview S uses data", String(preview["S"]?.hasPrefix("data:image/svg+xml;base64,") ?? false), "true")

            // 边缘滚动四个方向
            if let wheel = obj["WheelEdge"] as? [String: Any] {
                let top = wheel["Top"] as? [String: Any]
                let ups = top?["UpActions"] as? [[String]] ?? []
                expect("wheel top key", ups.first?.last ?? "nil", "Ctrl+Shift+Tab")
                expect("wheel open", String(wheel["Open"] as? Bool ?? false), "true")
                let names = ["Top": "切换标签页", "Left": "调节音量",
                             "Right": "调节亮度", "Bottom": "调度中心"]
                for (edge, want) in names {
                    let row = wheel[edge] as? [String: Any]
                    expect("wheel \(edge)", row?["Name"] as? String ?? "nil", want)
                    expect("wheel \(edge) valid", String(row?["Valid"] as? Bool ?? false), "true")
                    expect("wheel \(edge) actions",
                           String(((row?["UpActions"] as? [Any])?.count ?? 0) > 0), "true")
                }
            }
            // 标签页键位能被键码表解析
            expect("key ]", String(ActionRunner.keyCode(for: "]").map { Int($0) } ?? -1), "30")
            expect("key [", String(ActionRunner.keyCode(for: "[").map { Int($0) } ?? -1), "33")

            // 默认配置里的 Gestures 能被形状匹配器直接吃下
            let parsed = GestureShape.templates(from: obj["Gestures"] as? [[String: Any]] ?? [])
            expect("default shape templates", String(parsed.count), "36")
            let signs = parsed.map(\.sign)
            for required in ["\\ UP", "\\ DOWN", "/ UP", "/ DOWN", "LEFT-UP", "RIGHT-DOWN",
                             "UP-RIGHT-UP", "DOWN-RIGHT-UP", "DOWN-RIGHT-DOWN", "SQUARE", "SQUARE 2",
                             "M", "W", "C", "O", "P", "R", "B", "h", "N", "Z"] {
                expect("default sign \(required)", String(signs.contains(required)), "true")
            }
            expect("default S hit", GestureShape.bestMatch(drawnS, templates: parsed)?.sign ?? "nil", "S")

            // U 型手势：下 → 右 → 上（∪），默认映射到「刷新页面」→ Cmd+R
            expect("Sign U-shape", GestureSign.canonical("DOWN-RIGHT-UP"), "DRU")
            var uPath: [CGPoint] = line(.init(x: 100, y: 100), .init(x: 100, y: 900))
            uPath += line(.init(x: 100, y: 900), .init(x: 900, y: 900))
            uPath += line(.init(x: 900, y: 900), .init(x: 900, y: 100))
            expect("draw U letters", String(GestureRecognizer.letters(from: uPath)), "DRU")
            expect("U shape hit", GestureShape.bestMatch(uPath, templates: parsed)?.sign ?? "nil", "DOWN-RIGHT-UP")
            // 反向起笔（上→右→下）不能命中 U 型：方向型模板只认起笔顺序
            var reverseU: [CGPoint] = line(.init(x: 100, y: 900), .init(x: 100, y: 100))
            reverseU += line(.init(x: 100, y: 100), .init(x: 900, y: 100))
            reverseU += line(.init(x: 900, y: 100), .init(x: 900, y: 900))
            expect("reverse U letters", String(GestureRecognizer.letters(from: reverseU)), "URD")
            expect("reverse U not U", String(GestureShape.bestMatch(reverseU, templates: parsed)?.sign == "DOWN-RIGHT-UP"), "false")

            let rows = obj["MatchGlobal"] as? [[String: Any]] ?? []
            if let uRow = rows.first(where: { ($0["Sign"] as? String) == "DOWN-RIGHT-UP" }) {
                expect("U refresh valid", String(uRow["Valid"] as? Bool ?? false), "true")
                let action = (uRow["Actions"] as? [[Any]])?.first?.map { "\($0)" }.joined(separator: " ") ?? "nil"
                expect("U refresh action", action, "SendKeys Cmd+R")
                expect("U refresh name", uRow["Name"] as? String ?? "nil", "刷新页面")
            } else {
                print("✗ 默认配置缺少 DOWN-RIGHT-UP")
                failures += 1
            }

            // 斜上/斜下是同一条线的正反两个方向，必须靠起笔顺序区分，
            // 不能用「反向也算命中」的 shapeDistance，否则 / DOWN 会被 / UP 抢答。
            let slashTemplates = parsed.filter { $0.sign == "/ UP" || $0.sign == "/ DOWN" }
            expect("slash templates", String(slashTemplates.count), "2")
            expect("slash / UP", GestureShape.bestMatch(
                line(.init(x: 100, y: 900), .init(x: 900, y: 100)),
                templates: slashTemplates, threshold: 0.09)?.sign ?? "nil", "/ UP")
            expect("slash / DOWN", GestureShape.bestMatch(
                line(.init(x: 900, y: 100), .init(x: 100, y: 900)),
                templates: slashTemplates, threshold: 0.09)?.sign ?? "nil", "/ DOWN")
        } else {
            print("✗ 默认配置 JSON 解析失败")
            failures += 1
        }

        // 7. 最大化 toggle：只有本程序最大化过的窗口再次触发才还原
        expect("maximize toggle restore",
               String(ActionRunner.shouldRestoreOnMaximize(alreadyMax: true, maximizedByUs: true, hasSavedFrame: true)),
               "true")
        expect("maximize not system-max",
               String(ActionRunner.shouldRestoreOnMaximize(alreadyMax: true, maximizedByUs: false, hasSavedFrame: true)),
               "false")
        expect("maximize missing frame",
               String(ActionRunner.shouldRestoreOnMaximize(alreadyMax: true, maximizedByUs: true, hasSavedFrame: false)),
               "false")
        expect("maximize not full",
               String(ActionRunner.shouldRestoreOnMaximize(alreadyMax: false, maximizedByUs: true, hasSavedFrame: true)),
               "false")

        // 7.5 关闭窗口：老配置 Cmd+W 应被识别并迁移成 Window Close
        expect("plain cmd+w", String(ConfigStore.isPlainCmdW([["SendKeys", "Cmd+W"]])), "true")
        expect("plain cmd+w symbol", String(ConfigStore.isPlainCmdW([["SendKeys", "⌘W"]])), "true")
        expect("not cmd+w (shift)", String(ConfigStore.isPlainCmdW([["SendKeys", "Cmd+Shift+W"]])), "false")
        expect("not cmd+w (other key)", String(ConfigStore.isPlainCmdW([["SendKeys", "Cmd+T"]])), "false")
        expect("not window close", String(ConfigStore.isPlainCmdW([["Window", "Close"]])), "false")
        if let defObj = try? JSONSerialization.jsonObject(with: DefaultConfig.json.data(using: .utf8)!)
            as? [String: Any],
           let defRows = defObj["MatchGlobal"] as? [[String: Any]],
           let closeRow = defRows.first(where: {
               ($0["Sign"] as? String)?.uppercased() == "DOWN-RIGHT"
           }) {
            let action = (closeRow["Actions"] as? [[String]])?.first
            expect("default close action", "\(action?[0] ?? "nil").\(action?[1] ?? "nil")", "Window.Close")
        } else {
            expect("default close action", "nil", "Window.Close")
        }

        // 8. 音效：合成的 WAV 必须能被 NSSound 解码
        let soundData = SoundFeedback.selftestSoundData()
        expect("sound wav header", String(soundData.prefix(4) == Data("RIFF".utf8)), "true")
        expect("sound decodable", String(NSSound(data: soundData) != nil), "true")

        // 9. 亮度：gamma 软件路径实测，确认能改能恢复
        var dCount: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &dCount)
        var dList = [CGDirectDisplayID](repeating: 0, count: Int(dCount))
        CGGetOnlineDisplayList(dCount, &dList, &dCount)
        if let d = dList.first {
            var rmn: Float = 0, rmx: Float = 1, rgam: Float = 1
            var gmn: Float = 0, gmx: Float = 1, ggam: Float = 1
            var bmn: Float = 0, bmx: Float = 1, bgam: Float = 1
            CGGetDisplayTransferByFormula(d, &rmn, &rmx, &rgam, &gmn, &gmx, &ggam, &bmn, &bmx, &bgam)
            let st = CGSetDisplayTransferByFormula(d, rmn, 0.7, rgam, gmn, 0.7, ggam, bmn, 0.7, bgam)
            var c1: Float = 0, c2: Float = 0, c3: Float = 0, c4: Float = 0, c5: Float = 0
            var c6: Float = 0, c7: Float = 0, c8: Float = 0, c9: Float = 0
            CGGetDisplayTransferByFormula(d, &c1, &c2, &c3, &c4, &c5, &c6, &c7, &c8, &c9)
            expect("brightness apply status", String(st.rawValue), "0")
            expect("brightness applied", String(abs(c2 - 0.7) < 0.01), "true")
            CGDisplayRestoreColorSyncSettings()
        }
        // 8. 边缘触发区：菜单栏顶部 / Dock 底部 / 四边中部
        let frame = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let visible = CGRect(x: 0, y: 90, width: 2560, height: 1325) // Dock 90pt + 菜单栏 25pt
        expect("screen top edge inclusive", String(GestureEngine.screenFrameContains(CGPoint(x: 1280, y: 1440), in: frame)), "true")
        expect("screen bottom edge inclusive", String(GestureEngine.screenFrameContains(CGPoint(x: 1280, y: 0), in: frame)), "true")
        expect("screen outside rejected", String(GestureEngine.screenFrameContains(CGPoint(x: 1280, y: 1443), in: frame)), "false")
        expect("edge menu bar top", GestureEngine.edgeName(CGPoint(x: 1280, y: 1438), frame: frame, visible: visible) ?? "nil", "Top")
        expect("edge dock bottom", GestureEngine.edgeName(CGPoint(x: 1280, y: 2), frame: frame, visible: visible) ?? "nil", "Bottom")
        expect("edge left", GestureEngine.edgeName(CGPoint(x: 2, y: 700), frame: frame, visible: visible) ?? "nil", "Left")
        expect("edge right", GestureEngine.edgeName(CGPoint(x: 2558, y: 700), frame: frame, visible: visible) ?? "nil", "Right")
        expect("edge middle none", String(GestureEngine.edgeName(CGPoint(x: 1280, y: 700), frame: frame, visible: visible) == nil), "true")
        expect("edge just below menu", String(GestureEngine.edgeName(CGPoint(x: 1280, y: 1400), frame: frame, visible: visible) == nil), "true")
        expect("edge menu bar middle none", String(GestureEngine.edgeName(CGPoint(x: 1280, y: 1420), frame: frame, visible: visible) == nil), "true")
        expect("edge dock middle none", String(GestureEngine.edgeName(CGPoint(x: 1280, y: 60), frame: frame, visible: visible) == nil), "true")
        expect("edge custom top band", GestureEngine.edgeName(CGPoint(x: 1280, y: 1428), frame: frame, visible: visible, band: 20) ?? "nil", "Top")
        expect("edge custom band", GestureEngine.edgeName(CGPoint(x: 15, y: 700), frame: frame, visible: visible, band: 20) ?? "nil", "Left")
        expect("edge default narrow", String(GestureEngine.edgeName(CGPoint(x: 15, y: 700), frame: frame, visible: visible) == nil), "true")

        // 9. 节流档位：切标签页最快
        let volume: [[Any]] = [["Volume", "+5"]]
        let tabs: [[Any]] = [["SendKeys", "Ctrl+Tab"]]
        let mission: [[Any]] = [["MissionControl", ""]]
        expect("throttle volume", String(GestureEngine.edgeThrottle(for: volume)), "0.06")
        expect("throttle tabs", String(GestureEngine.edgeThrottle(for: tabs)), "0.04")
        expect("throttle mission", String(GestureEngine.edgeThrottle(for: mission)), "0.3")
        expect("throttle custom volume", String(abs(GestureEngine.edgeThrottle(for: volume, unit: 0.1) - 0.1) < 0.001), "true")
        expect("throttle custom tabs", String(abs(GestureEngine.edgeThrottle(for: tabs, unit: 0.1) - 0.067) < 0.001), "true")
        expect("throttle custom mission", String(abs(GestureEngine.edgeThrottle(for: mission, unit: 0.1) - 0.5) < 0.001), "true")

        // 停顿超时：只有确定画完才提前执行，长按不松手不能让手势失效
        expect("prefix U in UD", GestureEngine.prefixOfLonger("U", among: ["U", "UD", "LR"]) ?? "nil", "UD")
        expect("prefix L free", GestureEngine.prefixOfLonger("L", among: ["L", "UD", "DR"]) ?? "nil", "nil")
        expect("prefix DR not R", GestureEngine.prefixOfLonger("R", among: ["DR", "R"]) ?? "nil", "nil")
        expect("prefix empty", GestureEngine.prefixOfLonger("", among: ["U"]) ?? "nil", "nil")
        // 点数超限保留开头，避免长按抖动把整段手势挤掉
        var many = (0..<100).map { CGPoint(x: CGFloat($0), y: CGFloat($0)) }
        GestureEngine.trimPoints(&many, max: 40)
        expect("trim keeps head", String(many.count) + "|" + String(Int(many.first!.x)), "40|0")
        expect("trim keeps tail", String(Int(many.last!.x)), "99")
        expect("default custom params", String(DefaultConfig.json.contains("\"Timeout\": 1000") &&
            DefaultConfig.json.contains("\"EdgeWidth\": 6") && DefaultConfig.json.contains("\"Throttle\": 60")), "true")
        expect("default top direction", String(DefaultConfig.json.contains("\"UpActions\": [[\"SendKeys\", \"Ctrl+Shift+Tab\"]]") &&
            DefaultConfig.json.contains("\"DownActions\": [[\"SendKeys\", \"Ctrl+Tab\"]]")), "true")
        expect("default bottom mission control", String(DefaultConfig.json.contains("[\"MissionControl\", \"\"]")), "true")
        // 10. 音量 HUD 分段数量与音量条几何（静态常量验证）
        expect("volume hud segments", String(VolumeHUD.segmentCountForTest), "16")
        print(failures == 0 ? "SELFTEST PASSED" : "SELFTEST FAILED (\(failures))")
        return failures == 0
    }
}
