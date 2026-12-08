import Foundation
import Network
import CryptoKit

/// 本地 HTTP + WebSocket 服务：
/// - GET /mouseinc/* 托管原版 Vue 设置界面（dist 目录）
/// - GET /ws 升级为 WebSocket，实现与原版 MouseInc.exe 完全一致的 JSON 协议
final class LocalServer {
    private let queue = DispatchQueue(label: "com.mouseincmac.server")
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: Client] = [:]
    private let webRoot: URL
    private let store: ConfigStore
    private(set) var port: UInt16 = 0
    var onReady: ((UInt16) -> Void)?
    /// 首选端口失败后是否已回退到临时端口（避免 .failed 里无限重试）
    private var usingEphemeralPort = false

    private final class Client {
        let conn: NWConnection
        var buffer: [UInt8] = []
        var isWebSocket = false
        var upgraded = false
        init(_ conn: NWConnection) { self.conn = conn }
    }

    init(webRoot: URL, store: ConfigStore) {
        self.webRoot = webRoot
        self.store = store
    }

    // MARK: - 启动

    func start() {
        let preferred = UInt16(ProcessInfo.processInfo.environment["MOUSEINC_PORT"] ?? "") ?? 46321
        usingEphemeralPort = false
        if startListener(port: preferred) { return }
        Log.write("port \(preferred) busy, falling back to ephemeral port")
        usingEphemeralPort = true
        _ = startListener(port: 0)
    }

    private func startListener(port: UInt16) -> Bool {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        // 只允许 loopback 接口（127.0.0.1），不把设置接口暴露到局域网
        params.requiredInterfaceType = .loopback
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return false }

        do {
            let l = try NWListener(using: params, on: nwPort)
            l.newConnectionHandler = { [weak self] conn in
                self?.accept(conn)
            }
            l.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.port = l.port?.rawValue ?? port
                    let p = self.port
                    Log.write("server ready on 127.0.0.1:\(p)")
                    DispatchQueue.main.async { self.onReady?(p) }
                case .failed(let err):
                    Log.write("listener failed on port \(port): \(err)")
                    // NWListener 往往是「创建成功、bind 时才失败」，所以端口被占用
                    // 必须在这里回退，否则设置界面永远连不上。
                    if !self.usingEphemeralPort {
                        self.usingEphemeralPort = true
                        l.cancel()
                        self.listener = nil
                        Log.write("falling back to ephemeral port")
                        _ = self.startListener(port: 0)
                    }
                default:
                    break
                }
            }
            l.start(queue: queue)
            listener = l
            return true
        } catch {
            Log.write("listener create failed: \(error)")
            return false
        }
    }

    func stop() {
        listener?.cancel()
        for (_, c) in clients { c.conn.cancel() }
        clients.removeAll()
    }

    // MARK: - 连接

    private func accept(_ conn: NWConnection) {
        let client = Client(conn)
        clients[ObjectIdentifier(client)] = client
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.queue.async { self?.drop(client) }
            default:
                break
            }
        }
        conn.start(queue: queue)
        receive(client)
    }

    private func receive(_ client: Client) {
        client.conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                client.buffer.append(contentsOf: [UInt8](data))
                if client.isWebSocket {
                    self.processFrames(client)
                } else {
                    self.processHTTP(client)
                }
            }
            if error != nil || isComplete {
                self.drop(client)
                return
            }
            self.receive(client)
        }
    }

    private func drop(_ client: Client) {
        clients.removeValue(forKey: ObjectIdentifier(client))
        client.conn.cancel()
    }

    // MARK: - HTTP

    private func processHTTP(_ client: Client) {
        let sep: [UInt8] = [13, 10, 13, 10]
        guard let idx = indexOf(sep, in: client.buffer) else { return }
        let headBytes = Array(client.buffer[0..<idx])
        client.buffer.removeAll(keepingCapacity: true)

        guard let head = String(bytes: headBytes, encoding: .utf8) else {
            respond(client, status: "400 Bad Request", contentType: "text/plain", body: Data("bad request".utf8))
            return
        }
        let lines = head.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return }
        let requestParts = requestLine.split(separator: " ")
        guard requestParts.count >= 2 else { return }
        let method = String(requestParts[0]).uppercased()
        var rawPath = String(requestParts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[line.startIndex..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }

        if headers["upgrade"]?.lowercased() == "websocket" || rawPath.hasSuffix("/ws") {
            upgrade(client, headers: headers)
            return
        }

        if let q = rawPath.firstIndex(of: "?") { rawPath = String(rawPath[..<q]) }

        guard method == "GET" || method == "HEAD" else {
            respond(client, status: "405 Method Not Allowed", contentType: "text/plain", body: Data())
            return
        }

        serveFile(client, path: rawPath, isHead: method == "HEAD")
    }

    private func serveFile(_ client: Client, path: String, isHead: Bool) {
        let fm = FileManager.default

        if path == "/" || path == "/mouseinc" || path == "/mouseinc/" {
            let target = "/mouseinc/index.html?port=\(port)"
            let body = Data("redirect".utf8)
            let head = "HTTP/1.1 302 Found\r\n"
                + "Location: \(target)\r\n"
                + "Content-Length: \(body.count)\r\n"
                + "Connection: close\r\n\r\n"
            send(client, Data(head.utf8) + (isHead ? Data() : body), closeAfter: true)
            return
        }

        if path == "/favicon.ico" {
            let icon = webRoot.appendingPathComponent("favicon.png")
            sendFile(client, fileURL: icon, contentType: "image/png", isHead: isHead)
            return
        }

        var rel = path
        if rel.hasPrefix("/mouseinc/") {
            rel = String(rel.dropFirst("/mouseinc/".count))
        } else {
            respond(client, status: "404 Not Found", contentType: "text/plain", body: Data("not found".utf8))
            return
        }

        // 防路径穿越：../ 或解析后跑出 webRoot 一律 404
        var fileURL = webRoot.appendingPathComponent(rel).standardizedFileURL
        let rootPath = webRoot.standardizedFileURL.path
        guard fileURL.path == rootPath || fileURL.path.hasPrefix(rootPath + "/") else {
            respond(client, status: "404 Not Found", contentType: "text/plain", body: Data("not found".utf8))
            return
        }
        if fm.fileExists(atPath: fileURL.path) && !isDirectory(fileURL) {
            sendFile(client, fileURL: fileURL, contentType: mimeType(fileURL.pathExtension), isHead: isHead)
            return
        }

        // SPA 路由回退
        if !rel.contains(".") {
            fileURL = webRoot.appendingPathComponent("index.html")
            sendFile(client, fileURL: fileURL, contentType: "text/html; charset=utf-8", isHead: isHead)
            return
        }

        respond(client, status: "404 Not Found", contentType: "text/plain", body: Data("not found".utf8))
    }

    private func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        return isDir.boolValue
    }

    private func sendFile(_ client: Client, fileURL: URL, contentType: String, isHead: Bool) {
        guard let body = try? Data(contentsOf: fileURL) else {
            respond(client, status: "404 Not Found", contentType: "text/plain", body: Data("not found".utf8))
            return
        }
        let head = "HTTP/1.1 200 OK\r\n"
            + "Content-Type: \(contentType)\r\n"
            + "Content-Length: \(body.count)\r\n"
            + "Cache-Control: no-cache\r\n"
            + "Connection: close\r\n\r\n"
        send(client, Data(head.utf8) + (isHead ? Data() : body), closeAfter: true)
    }

    private func respond(_ client: Client, status: String, contentType: String, body: Data) {
        let head = "HTTP/1.1 \(status)\r\n"
            + "Content-Type: \(contentType)\r\n"
            + "Content-Length: \(body.count)\r\n"
            + "Connection: close\r\n\r\n"
        send(client, Data(head.utf8) + body, closeAfter: true)
    }

    private func send(_ client: Client, _ data: Data, closeAfter: Bool = false) {
        client.conn.send(content: data, completion: .contentProcessed { [weak self] error in
            if error != nil || closeAfter {
                self?.drop(client)
            }
        })
    }

    private func mimeType(_ ext: String) -> String {
        switch ext.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "svg": return "image/svg+xml"
        case "ico": return "image/x-icon"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "ttf": return "font/ttf"
        case "map": return "application/json"
        default: return "application/octet-stream"
        }
    }

    // MARK: - WebSocket

    private func upgrade(_ client: Client, headers: [String: String]) {
        guard let key = headers["sec-websocket-key"] else {
            respond(client, status: "400 Bad Request", contentType: "text/plain", body: Data())
            return
        }
        let magic = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        let digest = Insecure.SHA1.hash(data: Data((key + magic).utf8))
        let accept = Data(digest).base64EncodedString()
        let response = "HTTP/1.1 101 Switching Protocols\r\n"
            + "Upgrade: websocket\r\n"
            + "Connection: Upgrade\r\n"
            + "Sec-WebSocket-Accept: \(accept)\r\n\r\n"
        client.isWebSocket = true
        client.upgraded = true
        send(client, Data(response.utf8))
        Log.write("websocket client connected (total: \(websocketCount()))")
        // 同一个 TCP 包里可能已经带着第一帧，立即消费掉
        processFrames(client)
    }

    private func websocketCount() -> Int {
        clients.values.filter { $0.isWebSocket }.count
    }

    private func processFrames(_ client: Client) {
        while let (op, payload) = readFrame(client) {
            switch op {
            case 0x1:
                if let text = String(data: payload, encoding: .utf8) {
                    handle(text, from: client)
                }
            case 0x9:
                writeFrame(client, opcode: 0xA, payload: payload)
            case 0x8:
                writeFrame(client, opcode: 0x8, payload: Data())
                drop(client)
                return
            default:
                break
            }
        }
    }

    private func readFrame(_ client: Client) -> (UInt8, Data)? {
        var buf = client.buffer
        guard buf.count >= 2 else { return nil }
        let op = buf[0] & 0x0F
        let masked = (buf[1] & 0x80) != 0
        var len = Int(buf[1] & 0x7F)
        var offset = 2

        if len == 126 {
            guard buf.count >= 4 else { return nil }
            len = Int(buf[2]) << 8 | Int(buf[3])
            offset = 4
        } else if len == 127 {
            guard buf.count >= 10 else { return nil }
            var l: UInt64 = 0
            for i in 0..<8 { l = (l << 8) | UInt64(buf[2 + i]) }
            // 防止恶意/异常长度导致 Int 溢出崩溃
            guard l <= 32 * 1024 * 1024 else {
                drop(client)
                return nil
            }
            len = Int(l)
            offset = 10
        }
        guard len <= 32 * 1024 * 1024 else {
            drop(client)
            return nil
        }

        let maskLen = masked ? 4 : 0
        guard buf.count >= offset + maskLen + len else { return nil }

        var payload = Array(buf[(offset + maskLen)..<(offset + maskLen + len)])
        if masked {
            let mask = Array(buf[offset..<(offset + 4)])
            for i in 0..<payload.count { payload[i] ^= mask[i % 4] }
        }
        buf.removeSubrange(0..<(offset + maskLen + len))
        client.buffer = buf
        return (op, Data(payload))
    }

    private func writeFrame(_ client: Client, opcode: UInt8, payload: Data) {
        var frame = Data()
        frame.append(0x80 | opcode)
        let count = payload.count
        if count < 126 {
            frame.append(UInt8(count))
        } else if count <= 0xFFFF {
            frame.append(126)
            frame.append(UInt8((count >> 8) & 0xFF))
            frame.append(UInt8(count & 0xFF))
        } else {
            frame.append(127)
            for shift in stride(from: 56, through: 0, by: -8) {
                frame.append(UInt8((UInt64(count) >> UInt64(shift)) & 0xFF))
            }
        }
        frame.append(payload)
        send(client, frame)
    }

    // MARK: - 协议

    private func handle(_ text: String, from client: Client) {
        guard let data = text.data(using: .utf8),
              let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = msg["type"] as? String else {
            Log.write("invalid ws message")
            return
        }
        Log.write("ws message: \(type)")

        switch type {
        case "load_settings":
            reply("load_settings", to: client)
        case "save_settings":
            let configText = msg["config"] as? String ?? ""
            if store.apply(text: configText) {
                reply("save_settings", to: client)
            } else {
                reply("load_settings", to: client)
            }
        case "reset_settings":
            store.resetToDefaults(writeToDisk: true)
            reply("reset_settings", to: client)
        default:
            Log.write("unknown message type: \(type)")
        }
    }

    private func reply(_ type: String, to client: Client) {
        let envelope: [String: Any] = ["type": type, "data": store.payload()]
        guard let data = try? JSONSerialization.data(withJSONObject: envelope) else { return }
        writeFrame(client, opcode: 0x1, payload: data)
    }

    /// 配置变更后通知所有已连接的设置界面
    func broadcastSettings() {
        let envelope: [String: Any] = ["type": "load_settings", "data": store.payload()]
        guard let data = try? JSONSerialization.data(withJSONObject: envelope) else { return }
        queue.async { [weak self] in
            guard let self else { return }
            for client in self.clients.values where client.isWebSocket {
                self.writeFrame(client, opcode: 0x1, payload: data)
            }
        }
    }

    private func indexOf(_ pattern: [UInt8], in buffer: [UInt8]) -> Int? {
        guard buffer.count >= pattern.count else { return nil }
        for i in 0...(buffer.count - pattern.count) {
            var match = true
            for j in 0..<pattern.count where buffer[i + j] != pattern[j] {
                match = false
                break
            }
            if match { return i }
        }
        return nil
    }
}

enum WebRoot {
    /// 优先使用 app 包内 Resources/web，其次环境变量，最后 ./dist
    static func resolve() -> URL {
        if let res = Bundle.main.resourceURL?.appendingPathComponent("web"),
           FileManager.default.fileExists(atPath: res.appendingPathComponent("index.html").path) {
            return res
        }
        if let env = ProcessInfo.processInfo.environment["MOUSEINC_WEB_ROOT"] {
            return URL(fileURLWithPath: env)
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        return cwd.appendingPathComponent("dist")
    }
}
