import Foundation

/// 轻量日志：串行写入 + 自动轮转（超过 2MB 换成 `MouseIncMac.log.1`），
/// 避免长时间运行后日志无限增长。
enum Log {
    static let fileURL: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("MouseIncMac.log")
    }()

    private static let queue = DispatchQueue(label: "com.mouseinc.mac.log")
    private static var handle: FileHandle?
    private static var written: UInt64 = 0
    private static let maxBytes: UInt64 = 2 * 1024 * 1024

    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss.SSS"
        return f
    }()

    static func write(_ message: String) {
        queue.sync {
            // DateFormatter 非线程安全，格式化与写盘都放在这条串行队列里
            let line = "[\(fmt.string(from: Date()))] \(message)\n"
            guard let data = line.data(using: .utf8) else { return }
            FileHandle.standardError.write(data)

            if handle == nil { open() }
            if written + UInt64(data.count) > maxBytes { rotate() }
            handle?.write(data)
            written += UInt64(data.count)
        }
    }

    private static func open() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: fileURL.path) {
            fm.createFile(atPath: fileURL.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: fileURL)
        handle?.seekToEndOfFile()
        let size = (try? fm.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.uint64Value ?? 0
        written = size
    }

    private static func rotate() {
        handle?.closeFile()
        handle = nil
        let fm = FileManager.default
        let backup = fileURL.appendingPathExtension("1")
        try? fm.removeItem(at: backup)
        try? fm.moveItem(at: fileURL, to: backup)
        fm.createFile(atPath: fileURL.path, contents: nil)
        written = 0
        open()
    }
}
