import Cocoa

/// 音效反馈：音量调节提示音 + 打字按键音。
///
/// 原版 MouseInc 自带若干 wav，这里不额外带资源文件，直接合成短 PCM/WAV，
/// 通过 NSSound 播放。缓存 Data 但每次新建 NSSound，保证连续滚轮/快速打字能叠加发声。
final class SoundFeedback: NSObject, NSSoundDelegate {
    static let shared = SoundFeedback()

    private var active = Set<NSSound>()

    private let volumeData: [Data]
    private let keyData: [Data]

    private override init() {
        // 音量 0：轻快滴声；1：沉稳提示
        volumeData = [
            Self.tone(freq: 1180, duration: 0.032, kind: 0, gain: 0.55),
            Self.tone(freq: 720, duration: 0.055, kind: 2, gain: 0.60)
        ]
        // 按键 0-4：清脆、机械、柔和、低沉、打字机
        keyData = [
            Self.tone(freq: 1650, duration: 0.016, kind: 0, gain: 0.34),
            Self.tone(freq: 900, duration: 0.020, kind: 1, gain: 0.30),
            Self.tone(freq: 1250, duration: 0.030, kind: 2, gain: 0.32),
            Self.tone(freq: 520, duration: 0.026, kind: 3, gain: 0.34),
            Self.tone(freq: 760, duration: 0.022, kind: 4, gain: 0.33)
        ]
        super.init()
    }

    /// 自检用：确认生成的 WAV 能被 NSSound 解码
    static func selftestSoundData() -> Data { shared.volumeData[0] }

    func playVolume(index: Int) {
        guard let data = volumeData[safe: index] ?? volumeData.first else { return }
        play(data, volume: 0.7)
    }

    func playKey(index: Int) {
        guard let data = keyData[safe: index] ?? keyData.first else { return }
        play(data, volume: 0.55)
    }

    func soundDidFinishPlaying(_ sound: NSSound) {
        active.remove(sound)
    }

    private func play(_ data: Data, volume: Float) {
        DispatchQueue.main.async {
            guard let sound = NSSound(data: data) else { return }
            sound.volume = volume
            sound.delegate = self
            self.active.insert(sound)
            sound.play()
        }
    }

    // MARK: - WAV 合成

    private enum Kind: Int {
        case sine = 0
        case square = 1
        case soft = 2
        case triangle = 3
        case typewriter = 4
    }

    private static func tone(freq: Double, duration: Double, kind: Int, gain: Double) -> Data {
        let rate = 44100
        let count = max(1, Int(Double(rate) * duration))
        var seed: UInt64 = 0x2545F4914F6CDD1D
        func noise() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double((seed >> 33) & 0xFFFF) / 32767.5 - 1
        }

        var samples = [Int16]()
        samples.reserveCapacity(count)
        for i in 0..<count {
            let t = Double(i) / Double(rate)
            let attack = min(1, t / 0.002)
            let release = min(1, Double(count - i) / Double(rate) / 0.010)
            let env = attack * release
            let phase = 2 * .pi * freq * t
            let n = noise()
            let wave: Double
            switch Kind(rawValue: kind) ?? .sine {
            case .sine: wave = sin(phase) * 0.85 + n * 0.12
            case .square: wave = (sin(phase) >= 0 ? 1 : -1) * 0.55 + n * 0.10
            case .soft: wave = sin(phase) * 0.65 + sin(phase * 2) * 0.15
            case .triangle: wave = (2 / .pi) * asin(sin(phase)) * 0.75
            case .typewriter: wave = n * 0.55 + sin(phase) * 0.25
            }
            let v = max(-1, min(1, wave * env * gain))
            samples.append(Int16(v * 16000))
        }
        return wav(samples: samples, rate: rate)
    }

    private static func wav(samples: [Int16], rate: Int) -> Data {
        var d = Data()
        d.reserveCapacity(44 + samples.count * 2)
        appendASCII("RIFF", to: &d)
        appendLE(UInt32(36 + samples.count * 2), to: &d)
        appendASCII("WAVE", to: &d)
        appendASCII("fmt ", to: &d)
        appendLE(UInt32(16), to: &d)              // fmt chunk size
        appendLE(UInt16(1), to: &d)               // PCM
        appendLE(UInt16(1), to: &d)               // mono
        appendLE(UInt32(rate), to: &d)
        appendLE(UInt32(rate * 2), to: &d)        // byte rate
        appendLE(UInt16(2), to: &d)               // block align
        appendLE(UInt16(16), to: &d)              // bits per sample
        appendASCII("data", to: &d)
        appendLE(UInt32(samples.count * 2), to: &d)
        for s in samples {
            var v = s.littleEndian
            withUnsafeBytes(of: &v) { d.append(contentsOf: $0) }
        }
        return d
    }

    private static func appendASCII(_ text: String, to data: inout Data) {
        data.append(contentsOf: Array(text.utf8))
    }

    private static func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        index >= 0 && index < count ? self[index] : nil
    }
}
