//
//  XiaozhiClient.swift
//  小智语音客户端：OTA 配置 → WebSocket 会话 → JSON 状态机 → MCP 工具分发。
//
//  音频帧只做收发与回调；编解码由宿主注入的 XiaozhiAudioCodec 完成
//  （B 用原生 XiaozhiAudioBridge + libopus【观察】，A 侧同样应在原生桥实现）。
//

import Foundation

public final class XiaozhiClient: NSObject {

    public let otaURL: URL
    public var codec: XiaozhiAudioCodec?

    /// 事件回调（全部主线程派发）。
    public var onStateChange: ((XiaozhiConnectionState) -> Void)?
    public var onChat: ((XiaozhiChatMessage) -> Void)?
    public var onTTSAudio: ((Data /* PCM Int16 */) -> Void)?
    public var onMcpToolCall: ((_ method: String, _ params: [String: Any], _ respond: @escaping (Any) -> Void) -> Void)?

    public private(set) var state: XiaozhiConnectionState = .idle {
        didSet {
            let cb = onStateChange
            DispatchQueue.main.async { cb?(self.state) }
        }
    }

    public private(set) var deviceIdentity: String   // deviceId/clientId（还原 xiaozhiDeviceId 键【观察】）
    public private(set) var chatHistory: [XiaozhiChatMessage] = []

    private var ws: URLSessionWebSocketTask?
    private var session: URLSession?
    private var otaConfig: XiaozhiOtaConfig?

    public init(otaURL: URL = URL(string: "https://api.tenclass.net/xiaozhi/ota/")!) {
        self.otaURL = otaURL
        self.deviceIdentity = "stv-bshadow-\(String(format: "%08x", Int.random(in: 0..<Int.max)))"
    }

    // MARK: - OTA

    public func fetchOtaConfig() async throws -> XiaozhiOtaConfig {
        var req = URLRequest(url: otaURL, timeoutInterval: 15)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(deviceIdentity, forHTTPHeaderField: "Device-Id")
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw XiaozhiError.noWebSocketConfig
        }
        let config = try JSONDecoder().decode(XiaozhiOtaConfig.self, from: data)
        otaConfig = config
        return config
    }

    // MARK: - 连接

    public func connect() async throws {
        let config: XiaozhiOtaConfig
        if let existing = otaConfig {
            config = existing
        } else {
            config = try await fetchOtaConfig()
        }
        guard let endpoint = config.resolvedURL, let url = URL(string: endpoint) else {
            throw XiaozhiError.noWebSocketConfig
        }
        state = .connecting
        let s = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        session = s
        var req = URLRequest(url: url)
        if let token = config.resolvedToken {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        req.setValue(deviceIdentity, forHTTPHeaderField: "Device-Id")
        let task = s.webSocketTask(with: req)
        ws = task
        task.resume()
        try await sendJSON(XiaozhiHelloMessage())
        receiveLoop()
    }

    public func disconnect() {
        ws?.cancel(with: .goingAway, reason: nil)
        ws = nil
        state = .closed
    }

    // MARK: - 会话控制

    /// 开始拾音（宿主持续喂 PCM 走 feedMicFrame）。
    public func startListening(mode: String = "auto") {
        state = .listening
        sendJSONNoThrow(["type": "listen", "state": "start", "mode": mode])
    }

    public func stopListening() {
        sendJSONNoThrow(["type": "listen", "state": "stop"])
    }

    /// 打断 TTS。
    public func abort() {
        sendJSONNoThrow(["type": "abort"])
    }

    /// 麦克风帧：PCM → 编码 → 上行（音频二进制帧）。
    public func feedMicFrame(pcm: Data) {
        guard state == .listening else { return }
        guard let codec else { return }   // 无 codec 时静默丢弃，不崩
        guard let opus = try? codec.encode(pcm: pcm) else { return }
        ws?.send(.data(opus), completionHandler: { _ in })
    }

    // MARK: - 收发内部

    private func sendJSONNoThrow(_ body: [String: Any]) {
        guard let ws else { return }
        guard JSONSerialization.isValidJSONObject(body),
              let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        ws.send(.data(data), completionHandler: { _ in })
    }

    private func sendJSON<T: Encodable>(_ body: T) throws {
        guard let ws else { throw XiaozhiError.notConnected }
        let data = try JSONEncoder().encode(body)
        ws.send(.data(data), completionHandler: { _ in })
    }

    private func receiveLoop() {
        ws?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure:
                DispatchQueue.main.async { self.state = .failed }
            case .success(let msg):
                self.handle(msg)
                self.receiveLoop()
            }
        }
    }

    private func handle(_ msg: URLSessionWebSocketTask.Message) {
        switch msg {
        case .string(let text):
            guard let m = XiaozhiServerMessage.parse(Data(text.utf8)) else { return }
            DispatchQueue.main.async { self.route(m) }
        case .data(let data):
            // 二进制帧 = 服务器 TTS Opus 音频。
            if let pcm = codec.flatMap({ try? $0.decode(opus: data) }) {
                let cb = onTTSAudio
                DispatchQueue.main.async { cb?(pcm) }
            }
        @unknown default:
            break
        }
    }

    private func route(_ m: XiaozhiServerMessage) {
        switch m {
        case .hello(let ok):
            state = ok ? .connected : .failed
        case .tts(let st, let text):
            state = st == "start" ? .speaking : .connected
            if let text, !text.isEmpty {
                append(role: .assistant, text: text, emotion: nil)
            }
        case .stt(let text):
            if let text, !text.isEmpty { append(role: .user, text: text, emotion: nil) }
        case .llm(let text, let emotion):
            if let text, !text.isEmpty { append(role: .assistant, text: text, emotion: emotion) }
        case .listen:
            break
        case .mcp(let payload):
            handleMcp(payload)
        case .system(let text):
            if let text { append(role: .system, text: text, emotion: nil) }
        case .unknown:
            break
        }
    }

    private func append(role: XiaozhiChatMessage.Role, text: String, emotion: String?) {
        let msg = XiaozhiChatMessage(role: role, text: text, emotion: emotion)
        chatHistory.append(msg)
        let cb = onChat
        cb?(msg)
    }

    // MARK: - MCP（还原 XiaozhiMcpHandler / XiaozhiMcpHost）

    private func handleMcp(_ payload: [String: Any]) {
        // xiaozhi MCP payload 形如 {"jsonrpc":"2.0","id":..,"method":"tools/call","params":{"name":...,"arguments":...}}
        let method = payload["method"] as? String ?? ""
        let params = payload["params"] as? [String: Any] ?? [:]
        let id = payload["id"]
        switch method {
        case "tools/list":
            var tools: [[String: Any]] = []
            for t in [
                ["name": "get_playing_status", "description": "获取当前播放状态"],
                ["name": "pause_playback", "description": "暂停播放"],
                ["name": "resume_playback", "description": "恢复播放"],
                ["name": "set_volume", "description": "设置音量"]
            ] { tools.append(t) }
            respond(id, ["tools": tools])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            let cb = onMcpToolCall
            DispatchQueue.main.async {
                cb?(name, args) { [weak self] result in
                    self?.respond(id, ["content": [["type": "text", "text": "\(result)"]]])
                }
            }
        default:
            respond(id, ["error": "unknown method"])
        }
    }

    private func respond(_ id: Any?, _ result: Any) {
        guard let ws else { return }
        let body: [String: Any] = ["type": "mcp", "payload": ["jsonrpc": "2.0", "id": id ?? 0, "result": result]]
        if let data = try? JSONSerialization.data(withJSONObject: body),
           let text = String(data: data, encoding: .utf8) {
            ws.send(.string(text), completionHandler: { _ in })
        }
    }
}

extension XiaozhiClient: URLSessionWebSocketDelegate {
    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                           didOpenWithProtocol protocol: String?) {
        // hello 已在 connect 中发送，等待服务器 hello 回包由 route 处理。
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                           didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        state = .closed
    }
}
