//
//  XiaozhiModels.swift
//  小智 AI 语音协议模型（xiaozhi-esp32 开源协议；还原自 B 的 XiaozhiOtaConfig/
//  XiaozhiController/XiaozhiMcpHandler 类结构【观察】）。
//
//  协议流程：
//  1. GET OTA 接口（B 默认 https://api.tenclass.net/xiaozhi/ota/）拿 WebSocket 配置；
//  2. 建立 WS，发送 hello（含音频参数与 mcp 能力声明）；
//  3. 语音会话：listen(start/stop) → 服务器下发 stt/llm/tts → Opus 音频二进制帧；
//  4. MCP：服务器下发工具调用 payload，宿主执行后回传结果。
//

import Foundation

// MARK: - OTA 配置

public struct XiaozhiOtaConfig: Decodable, Equatable {
    public struct WebSocketConfig: Decodable, Equatable {
        public let url: String
        public let token: String?
    }
    /// xiaozhi OTA 响应的 websocket 键；部分部署版本为顶层 url/token，两者都容错。
    public let websocket: WebSocketConfig?
    public let url: String?
    public let token: String?
    public let firmwareVersion: String?

    enum CodingKeys: String, CodingKey {
        case websocket
        case url
        case token
        case firmware = "firmware"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        websocket = try? c.decode(WebSocketConfig.self, forKey: .websocket)
        url = try? c.decode(String.self, forKey: .url)
        token = try? c.decode(String.self, forKey: .token)
        firmwareVersion = try? c.decode(String.self, forKey: .firmware)
    }

    /// 规范化：取到可用 WS 端点与令牌。
    public var resolvedURL: String? { websocket?.url ?? url }
    public var resolvedToken: String? { websocket?.token ?? token }
}

// MARK: - 连接状态（还原 XiaozhiConnectionState）

public enum XiaozhiConnectionState: String, Equatable {
    case idle, connecting, connected, listening, speaking, closed, failed
}

/// 聊天消息（还原 XiaozhiChatMessage / XiaozhiMessageRole）。
public struct XiaozhiChatMessage: Identifiable, Equatable {
    public enum Role: String { case user, assistant, system }
    public let id = UUID()
    public let role: Role
    public let text: String
    public let emotion: String?
}

// MARK: - WS 消息

public struct XiaozhiHelloMessage: Encodable {
    public struct AudioParams: Encodable {
        public let format = "opus"
        public let sampleRate = 16000
        public let channels = 1
        public let frameDuration = 60
        enum CodingKeys: String, CodingKey {
            case format, channels
            case sampleRate = "sample_rate"
            case frameDuration = "frame_duration"
        }
    }
    public struct Features: Encodable {
        public let mcp = true
    }
    public let type = "hello"
    public let version = 1
    public let transport = "websocket"
    public let features = Features()
    public let audioParams = AudioParams()

    enum CodingKeys: String, CodingKey {
        case type, version, transport, features
        case audioParams = "audio_params"
    }

    public init() {}
}

/// 服务器下行 JSON 消息（宽松解码：type 不认识的忽略）。
public enum XiaozhiServerMessage {
    case hello(result: Bool)
    case tts(state: String, text: String?)
    case stt(text: String?)
    case llm(text: String?, emotion: String?)
    case listen(state: String)
    case mcp(payload: [String: Any])
    case system(text: String?)
    case unknown(type: String)

    public static func parse(_ data: Data) -> XiaozhiServerMessage? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else { return nil }
        switch type {
        case "hello":
            return .hello(result: (obj["result"] as? Bool) ?? true)
        case "tts":
            return .tts(state: obj["state"] as? String ?? "", text: obj["text"] as? String)
        case "stt":
            return .stt(text: obj["text"] as? String)
        case "llm":
            return .llm(text: obj["text"] as? String, emotion: obj["emotion"] as? String)
        case "listen":
            return .listen(state: obj["state"] as? String ?? "")
        case "mcp":
            return .mcp(payload: (obj["payload"] as? [String: Any]) ?? [:])
        case "system":
            return .system(text: obj["text"] as? String)
        default:
            return .unknown(type: type)
        }
    }
}

// MARK: - Opus 编解码注入协议

/// 音频编解码器接口。xiaozhi 线上协议为 Opus（16kHz/单声道/60ms 帧），
/// iOS 系统无公开 Opus 编码器，宿主侧通过 SPM 挂接 libopus 实现后注入。
/// B 原生实现为 XiaozhiAudioBridge + XiaozhiOpus.framework【观察】。
public protocol XiaozhiAudioCodec: AnyObject {
    /// 麦克风 PCM（16kHz mono Int16）→ Opus 帧。
    func encode(pcm: Data) throws -> Data
    /// 服务器 Opus 帧 → 播放用 PCM（16kHz mono Int16）。
    func decode(opus: Data) throws -> Data
}

// MARK: - 错误

public enum XiaozhiError: LocalizedError {
    case noWebSocketConfig
    case notConnected
    case noCodec

    public var errorDescription: String? {
        switch self {
        case .noWebSocketConfig: return "OTA 未返回 WebSocket 配置"
        case .notConnected: return "小智语音未连接"
        case .noCodec: return "未注入 Opus 编解码器（宿主需挂接 libopus 实现）"
        }
    }
}
