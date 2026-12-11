//
//  ReservationFeature.swift
//  预约追更（还原 B 的 reservation_* 家族【观察】）。
//
//  B 的行为：
//  - 本地存储 profile.reservations（剧集预约列表）；
//  - reservation_auto：定期检查追更（红果源联动键 reservation.auto.hongguoSeenOnline.v1）；
//  - 有新集时提示。
//
//  A 侧设计：预约列表本地化；"查询最新集"由宿主注入 Provider 闭包
//  （接 A 已有的各源 Provider），影子模块不直接访问 A 的源实现——保持隔离。
//

import Foundation

public struct ReservationItem: Codable, Identifiable, Equatable {
    public var id: String                  // dramaId 或 sourceId+dramaKey 复合
    public let title: String
    public let sourceId: String            // 来源插件/站点标识
    public var lastSeenEpisode: Int        // 最后一次见到的集数
    public var enabled: Bool
    public var addedAt: Date
    public var lastCheckedAt: Date?

    public init(id: String, title: String, sourceId: String,
                lastSeenEpisode: Int, enabled: Bool = true,
                addedAt: Date = Date(), lastCheckedAt: Date? = nil) {
        self.id = id
        self.title = title
        self.sourceId = sourceId
        self.lastSeenEpisode = lastSeenEpisode
        self.enabled = enabled
        self.addedAt = addedAt
        self.lastCheckedAt = lastCheckedAt
    }
}

/// 宿主注入的"最新集查询"实现（A 的源 Provider 适配器）。
public protocol ReservationEpisodeProvider: AnyObject {
    /// 返回该剧当前最新集数；查询失败返回 nil（本轮跳过）。
    func latestEpisode(for item: ReservationItem) async -> Int?
    /// 有新集时的宿主通知（弹 banner / 角标 / 推送由宿主决定）。
    func notifyNewEpisode(_ item: ReservationItem, newEpisode: Int)
}

public final class ReservationHandle {

    private let defaults: UserDefaults
    private let storeKey = "bshadow.reservations.v1"
    public weak var provider: ReservationEpisodeProvider?

    /// 检查间隔（秒），默认 3 小时；宿主可在设置页调节。
    public var checkInterval: TimeInterval = 3 * 3600
    private var timer: Timer?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // MARK: 存储

    public var items: [ReservationItem] {
        guard let data = defaults.data(forKey: storeKey),
              let list = try? JSONDecoder().decode([ReservationItem].self, from: data) else { return [] }
        return list
    }

    public func add(_ item: ReservationItem) {
        var list = items
        if let i = list.firstIndex(where: { $0.id == item.id }) {
            list[i] = item
        } else {
            list.append(item)
        }
        persist(list)
    }

    public func remove(id: String) { persist(items.filter { $0.id != id }) }
    public func setEnabled(id: String, _ enabled: Bool) {
        var list = items
        if let i = list.firstIndex(where: { $0.id == id }) { list[i].enabled = enabled }
        persist(list)
    }

    private func persist(_ list: [ReservationItem]) {
        if let data = try? JSONEncoder().encode(list) {
            defaults.set(data, forKey: storeKey)
        }
    }

    // MARK: 检查

    /// 立即手动检查全部启用项（设置页"现在检查"按钮）。
    @discardableResult
    public func checkNow() async -> [ReservationItem] {
        var updated: [ReservationItem] = []
        guard let provider else { return updated }
        var list = items
        for i in list.indices where list[i].enabled {
            guard let latest = await provider.latestEpisode(for: list[i]) else { continue }
            let old = list[i].lastSeenEpisode
            list[i].lastCheckedAt = Date()
            if latest > old {
                list[i].lastSeenEpisode = latest
                provider.notifyNewEpisode(list[i], newEpisode: latest)
                updated.append(list[i])
            }
        }
        persist(list)
        return updated
    }

    /// 启动自动检查（前台运行期间）。
    public func startAutoCheck() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: checkInterval, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { await self.checkNow() }
        }
    }

    public func stopAutoCheck() {
        timer?.invalidate()
        timer = nil
    }
}

public final class ReservationFeature: BShadowFeature {

    public let id = "reservations"
    public let displayName = "预约追更"
    public let subtitle: String? = "本地预约列表 + 定期检查新集（由宿主源查询）"

    public private(set) var isInstalled = false
    public private(set) var handle: ReservationHandle?

    public init() {}

    public func setEnabled(_ enabled: Bool, host: BShadowHost) {
        if enabled {
            handle = ReservationHandle()
            isInstalled = true
            host.log("[BShadow] reservations installed")
        } else {
            handle?.stopAutoCheck()
            handle = nil
            isInstalled = false
            host.log("[BShadow] reservations uninstalled")
        }
    }
}
