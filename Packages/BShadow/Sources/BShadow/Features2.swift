//
//  Features2.swift
//  Emby / 观看统计 / 成人门 —— 三个影子功能。
//
//  全部遵循 BShadowFeature 协议：自持开关、独立存储（bshadow.* 命名空间）、
//  卸载即清运行时状态。宿主通过 handle 查询能力，不持有内部实现。
//

import Foundation
import CryptoKit

// MARK: - Emby 对接

public final class EmbyFeature: BShadowFeature {

    public let id = "emby"
    public let displayName = "Emby 服务器对接"
    public let subtitle: String? = "浏览/搜索/播放/进度上报/外挂字幕（标准 Emby API）"

    public private(set) var isInstalled = false

    /// 服务器列表持久化（bshadow 命名空间）。
    private let defaults: UserDefaults
    private let storeKey = "bshadow.emby.servers.v1"
    private(set) var clients: [String: EmbyClient] = [:]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // MARK: 服务器管理（embyProvider: ServerHistory）

    public var servers: [EmbyServer] {
        guard let data = defaults.data(forKey: storeKey),
              let list = try? JSONDecoder().decode([EmbyServer].self, from: data) else { return [] }
        return list
    }

    public func addOrUpdate(server: EmbyServer) {
        var list = servers
        if let i = list.firstIndex(where: { $0.id == server.id }) {
            list[i] = server
        } else {
            list.append(server)
        }
        persist(list)
    }

    public func removeServer(id: String) {
        persist(servers.filter { $0.id != id })
        clients.removeValue(forKey: id)
    }

    public func client(for serverId: String) -> EmbyClient? {
        if let c = clients[serverId] { return c }
        guard let s = servers.first(where: { $0.id == serverId }) else { return nil }
        let c = EmbyClient(server: s)
        clients[serverId] = c
        return c
    }

    private func persist(_ list: [EmbyServer]) {
        if let data = try? JSONEncoder().encode(list) {
            defaults.set(data, forKey: storeKey)
        }
    }

    // MARK: BShadowFeature

    public func setEnabled(_ enabled: Bool, host: BShadowHost) {
        if enabled {
            isInstalled = true
            host.log("[BShadow] emby installed, servers=\(servers.count)")
        } else {
            clients.removeAll()           // 卸载 = 清运行时会话；服务器配置保留供重新启用
            isInstalled = false
            host.log("[BShadow] emby uninstalled")
        }
    }
}

// MARK: - 观看统计（watch_stats 家族还原）

public struct WatchSession: Codable, Identifiable {
    public var id: String { "\(drama)#\(episode)#\(startedAt.timeIntervalSince1970)" }
    public let drama: String
    public let episode: String
    public let startedAt: Date
    public var seconds: Double
}

public struct WatchDailySummary: Codable, Identifiable {
    public var id: String { day }
    public let day: String            // yyyy-MM-dd
    public var sessions: Int
    public var seconds: Double
}

/// 观看统计句柄：宿主播放器在开始/暂停/结束时调用，查询接口供 UI 使用。
public final class WatchStatsHandle {

    private let defaults: UserDefaults
    private let storeKey = "bshadow.watchstats.sessions.v1"
    private let checkpointKey = "bshadow.watchstats.checkpoint.v1"   // 还原 watchStatsCheckpoint.v1 键名

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func record(drama: String, episode: String, startedAt: Date, seconds: Double) {
        guard seconds > 0 else { return }
        var all = sessions()
        all.append(WatchSession(drama: drama, episode: episode, startedAt: startedAt, seconds: seconds))
        // 上限保护：保留最近 2000 条（约一年高频使用量）。
        if all.count > 2000 { all = Array(all.suffix(2000)) }
        if let data = try? JSONEncoder().encode(all) {
            defaults.set(data, forKey: storeKey)
        }
        defaults.set(Date().timeIntervalSince1970, forKey: checkpointKey)
    }

    public func sessions() -> [WatchSession] {
        guard let data = defaults.data(forKey: storeKey),
              let list = try? JSONDecoder().decode([WatchSession].self, from: data) else { return [] }
        return list
    }

    /// 按天聚合（watch_stats_v2 图表数据）。
    public func dailySummaries() -> [WatchDailySummary] {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        var byDay: [String: (Int, Double)] = [:]
        for s in sessions() {
            let day = fmt.string(from: s.startedAt)
            let cur = byDay[day] ?? (0, 0)
            byDay[day] = (cur.0 + 1, cur.1 + s.seconds)
        }
        return byDay.map { WatchDailySummary(day: $0.key, sessions: $0.value.0, seconds: $0.value.1) }
            .sorted { $0.day > $1.day }
    }

    /// 总时长（小时）与总集数。
    public func totals() -> (hours: Double, episodes: Int) {
        let all = sessions()
        let totalSeconds = all.reduce(0) { $0 + $1.seconds }
        return (totalSeconds / 3600, all.count)
    }

    public func clear() {
        defaults.removeObject(forKey: storeKey)
        defaults.removeObject(forKey: checkpointKey)
    }
}

public final class WatchStatsFeature: BShadowFeature {

    public let id = "watchStats"
    public let displayName = "观看统计"
    public let subtitle: String? = "播放时长/集数记录与每日聚合（本地存储，不上传）"

    public private(set) var isInstalled = false
    public private(set) var handle: WatchStatsHandle?

    public init(defaults: UserDefaults = .standard) {
        _handleDefaults = defaults
    }

    private let _handleDefaults: UserDefaults

    public func setEnabled(_ enabled: Bool, host: BShadowHost) {
        if enabled {
            handle = WatchStatsHandle(defaults: _handleDefaults)
            isInstalled = true
            host.log("[BShadow] watchStats installed")
        } else {
            handle = nil
            isInstalled = false
            host.log("[BShadow] watchStats uninstalled")
        }
    }
}

// MARK: - 成人内容 PIN 门（adult_auth/adult_pin 还原）

/// 成人门句柄：宿主在进入成人源前调用 verify()。
public final class AdultGateHandle {

    private let defaults: UserDefaults
    private let saltKey = "bshadow.adultgate.salt.v1"
    private let pinKey = "bshadow.adultgate.pin.v1"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// 是否已设置 PIN。
    public var isConfigured: Bool { defaults.string(forKey: pinKey) != nil }

    /// 设置/修改 PIN。
    public func setPin(_ pin: String) throws {
        guard pin.count >= 4, pin.allSatisfy(\.isNumber) else {
            throw NSError(domain: "BShadow.AdultGate", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "PIN 需为至少 4 位数字"])
        }
        let salt = UUID().uuidString
        defaults.set(salt, forKey: saltKey)
        defaults.set(digest(pin: pin, salt: salt), forKey: pinKey)
    }

    /// 验证。连续失败 5 次冷却 60 秒（防暴力穷举）。
    public func verify(_ pin: String) -> Bool {
        guard let salt = defaults.string(forKey: saltKey),
              let stored = defaults.string(forKey: pinKey) else { return false }
        let ok = digest(pin: pin, salt: salt) == stored
        if ok { failures = 0 } else {
            failures += 1
            lastFailureAt = Date()
        }
        return ok
    }

    public var isLockedOut: Bool {
        guard failures >= 5, let last = lastFailureAt else { return false }
        return Date().timeIntervalSince(last) < 60
    }

    private var failures = 0
    private var lastFailureAt: Date?

    private func digest(pin: String, salt: String) -> String {
        let data = Data("\(salt):\(pin)".utf8)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

public final class AdultGateFeature: BShadowFeature {

    public let id = "adultGate"
    public let displayName = "成人内容 PIN 门"
    public let subtitle: String? = "进入成人源前需验证本地 PIN"

    public private(set) var isInstalled = false
    public private(set) var handle: AdultGateHandle?

    public init() {}

    public func setEnabled(_ enabled: Bool, host: BShadowHost) {
        if enabled {
            handle = AdultGateHandle()
            isInstalled = true
            host.log("[BShadow] adultGate installed")
        } else {
            handle = nil
            isInstalled = false
            host.log("[BShadow] adultGate uninstalled")
        }
    }
}
