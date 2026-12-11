//
//  BShadowFeature.swift
//  BShadow 影子功能核心协议与开关中枢
//
//  设计还原自 B（短剧之家）功能集，实现完全隔离：
//  - 每个功能是一个独立 BShadowFeature，自持开关、自持状态。
//  - BShadowGate 是唯一持久化入口，全部键位于 "bshadow." 命名空间，
//    绝不读写宿主的 UserDefaults 其他键（不污染）。
//  - 宿主（STV）只在总开关开启时注册 feature；关闭 = 与原版行为一致。
//

import Foundation

/// 宿主能力注入协议。BShadow 通过它向 STV 索要能力，绝不反向依赖。
/// STV 侧实现时只暴露必要的句柄，不泄漏内部类型。
public protocol BShadowHost: AnyObject {
    /// 用于弹幕等功能的播放上下文标识（剧名/集名/文件名），由宿主提供。
    func currentPlaybackTitle() -> String?
    /// 当前集标识（如 S01E05 或集名），供 dandanplay 匹配。
    func currentEpisodeTitle() -> String?
    /// 宿主日志出口（BShadow 不使用 os_log 主通道，避免与宿主日志混淆）。
    func log(_ message: String)
    /// （后续 feature 扩展在此追加：播放器挂载、存储、路由等）
}

/// 单个影子功能的声明。
public protocol BShadowFeature: AnyObject {
    /// 功能唯一 id，同时是子开关键名后缀，如 "danmakuSource"。
    var id: String { get }
    /// 展示名（设置页用）。
    var displayName: String { get }
    /// 该功能是否需要额外说明（如外部服务地址）。
    var subtitle: String? { get }

    /// 开关状态变化回调。enabled == true 时安装，false 时彻底卸载。
    func setEnabled(_ enabled: Bool, host: BShadowHost)
    /// 当前是否已安装生效。
    var isInstalled: Bool { get }
}

/// 开关中枢。两级开关：
///   - 总开关：`bshadow.master.enabled`
///   - 子开关：`bshadow.<featureId>.enabled`
/// 全部写入 standard UserDefaults 的 "bshadow." 前缀命名空间。
public final class BShadowGate {

    public static let shared = BShadowGate()

    private let defaults: UserDefaults
    private let masterKey = "bshadow.master.enabled"
    public private(set) var features: [BShadowFeature] = []
    private weak var host: BShadowHost?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // MARK: - 总开关

    /// 总开关。为 false 时 BShadow 不做任何事。
    public var isMasterEnabled: Bool {
        get { defaults.bool(forKey: masterKey) }
        set {
            defaults.set(newValue, forKey: masterKey)
            if newValue { reinstallAll() } else { uninstallAll() }
        }
    }

    // MARK: - 注册

    /// 宿主在总开关开启时调用。重复注册幂等。
    public func register(_ features: [BShadowFeature], host: BShadowHost) {
        self.host = host
        for f in features where !self.features.contains(where: { $0.id == f.id }) {
            self.features.append(f)
        }
        if isMasterEnabled { reinstallAll() }
    }

    /// 宿主退出或需要整体回收时调用。
    public func unregisterAll() {
        uninstallAll()
        features.removeAll()
    }

    /// 按 id 取已注册实例（宿主桥用它获取 feature 的运行时句柄）。
    public func feature(id: String) -> BShadowFeature? {
        features.first { $0.id == id }
    }

    // MARK: - 子开关

    public func isEnabled(_ featureId: String) -> Bool {
        defaults.bool(forKey: "bshadow.\(featureId).enabled")
    }

    public func setEnabled(_ enabled: Bool, for featureId: String) {
        defaults.set(enabled, forKey: "bshadow.\(featureId).enabled")
        guard let f = features.first(where: { $0.id == featureId }), let host else { return }
        if enabled && isMasterEnabled {
            f.setEnabled(true, host: host)
        } else {
            f.setEnabled(false, host: host)
        }
    }

    // MARK: - 内部

    private func reinstallAll() {
        guard let host else { return }
        for f in features {
            let on = isEnabled(f.id)
            f.setEnabled(on, host: host)
        }
    }

    private func uninstallAll() {
        for f in features { f.setEnabled(false, host: host ?? NilHost()) }
    }

    /// host 未注入时的空实现，保证功能卸载路径永不崩溃。
    private final class NilHost: BShadowHost {
        func currentPlaybackTitle() -> String? { nil }
        func currentEpisodeTitle() -> String? { nil }
        func log(_ message: String) { }
    }
}
