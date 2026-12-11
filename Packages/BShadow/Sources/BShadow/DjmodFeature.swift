//
//  DjmodFeature.swift
//  djmod 兼容影子功能：市场目录浏览 + 解密 + 标准化输出。
//
//  宿主（STV 的 QuickJS PluginRuntime）拿到标准化 DjmodPlugin 后，
//  在自有运行时内做 API shim 转译（host.httpGet 同步语义 → idj1 异步 promise），
//  影子层不触碰 QuickJS——保持零依赖与完全隔离。
//

import Foundation

public final class DjmodHandle {

    public let decoder = DjmodDecoder()
    public let market = DjmodMarketClient()

    /// 是否已注入 masterKey。
    public var isReady: Bool { decoder.djmodKeyAvailable }

    public func setMasterKey(base64: String) { decoder.setMasterKey(base64: base64) }
    public func setMasterKey(hex: String) { decoder.setMasterKey(hex: hex) }

    /// 拉市场目录并逐个解密（masterKey 未注入时只返回目录不解密）。
    public func importAll() async -> [(info: DjmodMarketInfo, plugin: DjmodPlugin?)] {
        guard let items = try? await market.catalog() else { return [] }
        var out: [(DjmodMarketInfo, DjmodPlugin?)] = []
        for (code, name) in items {
            guard let info = try? await market.info(code: code) else { continue }
            let shown = DjmodMarketInfo(ok: true, code: code, filename: info.filename, name: name)
            if isReady, let plugin = try? await market.fetchAndDecode(code: code, using: decoder) {
                out.append((shown, plugin))
            } else {
                out.append((shown, nil))
            }
        }
        return out
    }
}

public final class DjmodCompatFeature: BShadowFeature {

    public let id = "djmodCompat"
    public let displayName = "djmod 插件兼容层"
    public let subtitle: String? = "解密并转换 B 生态 .djmod 源为标准插件定义（QuickJS 适配由宿主完成）"

    public private(set) var isInstalled = false
    public private(set) var handle: DjmodHandle?

    public init() {}

    public func setEnabled(_ enabled: Bool, host: BShadowHost) {
        if enabled {
            handle = DjmodHandle()
            isInstalled = true
            host.log("[BShadow] djmodCompat installed")
        } else {
            handle = nil
            isInstalled = false
            host.log("[BShadow] djmodCompat uninstalled")
        }
    }
}
