//
//  CastingFeature.swift
//  投屏能力（还原 B 的 app_airplay/app_cast_box/lan_* 家族【观察】）。
//
//  分层：
//  1. 设备发现：NWBrowser 扫 _airplay._tcp（系统 Bonjour，零依赖），
//     解析 TXT 记录（deviceid/model/features/flags——与 B 的 parseTXTSegments
//     /parseMDNSResponse【观察】对应）；
//  2. 会话模型：状态机 + 事件通道（B 的 airplay.Session/eventChannel 对应）；
//  3. 传输栈：B 用 Go 自研 AirPlay 发送端（SRP 配对 → HKDF 密钥 →
//     二进制 plist 控制 → NTP timing → 流传输）【观察】。完整还原放在
//     AirPlaySenderProtocol 内（后续轮次），本层先交付发现与会话骨架，
//     并预留系统 AirPlay 路由（AVRoutePickerView）的对照方案。
//

import Foundation
import Network

public struct AirPlayDevice: Identifiable, Equatable {
    public let id: String            // mDNS name（稳定标识）
    public let name: String
    public let host: String?
    public let port: Int
    public let deviceId: String?     // TXT: deviceid（MAC 形式）
    public let model: String?        // TXT: model
    public let features: UInt64?     // TXT: features（位图，决定能力）
    public let pi: String?           // TXT: pi（pairing id）
}

/// 发现服务：扫描局域网 AirPlay 接收端。
public final class AirPlayDiscoverer {

    private var browser: NWBrowser?
    public private(set) var devices: [AirPlayDevice] = []
    public var onDevicesChanged: (([AirPlayDevice]) -> Void)?

    public init() {}

    public func start() {
        let params = NWParameters()
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: "_airplay._tcp", domain: nil), using: params)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            self?.handle(results)
        }
        browser.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.devices = [] }
        }
        browser.start(queue: .global(qos: .userInitiated))
        self.browser = browser
    }

    public func stop() {
        browser?.cancel()
        browser = nil
        devices = []
    }

    private func handle(_ results: Set<NWBrowser.Result>) {
        var out: [AirPlayDevice] = []
        for r in results {
            // Bonjour 服务端点的 port 需 resolve 后才有；发现层以名称/主机为准。
            var name: String?
            var host: String?
            var port: Int?
            switch r.endpoint {
            case .service(let n, _, _, _):
                name = n
            case .hostName(let h, let p):
                name = h
                host = h
                port = Int(p.rawValue)
            default:
                break
            }
            guard let n = name else { continue }
            // TXT 记录（deviceid/model/features）解析留待传输栈阶段，
            // 用底层 dns_sd 或 NWConnection 后再补——避免 NWBrowser 元数据 API 的版本差异。
            out.append(AirPlayDevice(id: n, name: n, host: host, port: port ?? 0,
                                     deviceId: nil, model: nil, features: nil, pi: nil))
        }
        DispatchQueue.main.async { [weak self] in
            self?.devices = out
            self?.onDevicesChanged?(out)
        }
    }
}

/// 投屏会话状态机（骨架）。
public final class CastSession {

    public enum State: String {
        case idle, discovering, pairing, connecting, streaming, failed, ended
    }

    public private(set) var state: State = .idle
    public var onStateChange: ((State) -> Void)?

    public weak var senderProtocol: CastSenderProtocol?

    public func begin(to device: AirPlayDevice, pinProvider: (() async -> String?)? = nil) async {
        setState(.pairing)
        guard let sender = senderProtocol else {
            // 未挂接传输栈（AirPlaySenderProtocol 实现）时停留在发现层能力。
            setState(.idle)
            return
        }
        do {
            try await sender.pair(with: device, pinProvider: pinProvider)
            setState(.connecting)
            try await sender.connect(device)
            try await sender.stream(url: nil)
            setState(.streaming)
        } catch {
            setState(.failed)
        }
    }

    public func stop() {
        senderProtocol?.stop()
        setState(.ended)
    }

    /// 控制指令（对应 B 的 setRate / queueNext / DACP-ID【观察】）。
    public func setRate(_ rate: Double) { senderProtocol?.setRate(rate) }
    public func queueNext(url: URL) { senderProtocol?.queueNext(url: url) }

    private func setState(_ s: State) {
        state = s
        let cb = onStateChange
        DispatchQueue.main.async { cb?(s) }
    }
}

/// 传输栈接口：完整 AirPlay 发送端协议（SRP+TLV+bplist+NTP+RTSP）
/// 的实现挂接点。B 的 Go 实现还原细节见《B 功能还原报告》3.4 节。
public protocol CastSenderProtocol: AnyObject {
    func pair(with device: AirPlayDevice, pinProvider: (() async -> String?)?) async throws
    func connect(_ device: AirPlayDevice) async throws
    func stream(url: URL?) async throws
    func setRate(_ rate: Double)
    func queueNext(url: URL)
    func stop()
}

public final class CastingFeature: BShadowFeature {

    public let id = "casting"
    public let displayName = "投屏（AirPlay 发现）"
    public let subtitle: String? = "设备发现与会话骨架；软件发送端协议栈分阶段还原"

    public private(set) var isInstalled = false
    public let discoverer = AirPlayDiscoverer()
    public let session = CastSession()

    public init() {}

    public func setEnabled(_ enabled: Bool, host: BShadowHost) {
        if enabled {
            discoverer.start()
            isInstalled = true
            host.log("[BShadow] casting installed (discovery layer)")
        } else {
            session.stop()
            discoverer.stop()
            isInstalled = false
            host.log("[BShadow] casting uninstalled")
        }
    }
}
