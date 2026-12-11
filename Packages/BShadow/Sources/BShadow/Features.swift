//
//  Features.swift
//  影子功能声明：dandanplay 弹幕源 + 画质增强。
//
//  每个功能都是一个 BShadowFeature。安装/卸载逻辑只动自己的东西：
//  - DanmakuSourceFeature：仅暴露弹幕服务客户端工厂，不触碰宿主播放器。
//  - EnhancementFeature：仅暴露着色器目录与 URL，不注入 mpv 属性。
//  宿主在自己代码里查询这两个 feature 的产物做接合——因此关闭开关时
//  宿主侧保持原行为，零污染。
//

import Foundation

// MARK: - dandanplay 弹幕源

/// 弹幕源对外产物（宿主读取使用）。
public final class DanmakuSourceHandle {
    let client: DandanClient

    init(client: DandanClient) { self.client = client }

    /// 由剧名+集名拉规范化弹幕。失败返回空数组（不打断播放）。
    public func fetch(anime: String, episode: String?) async -> [DandanComment] {
        do {
            return DandanNormalizer.normalized(try await client.fetchBestComments(anime: anime, episode: episode))
        } catch {
            return []
        }
    }
}

public final class DanmakuSourceFeature: BShadowFeature {

    public let id = "danmakuSource"
    public let displayName = "弹幕增强源（dandanplay 兼容）"
    public let subtitle: String? = "为播放器提供 dandanplay 协议弹幕匹配与下载"

    public private(set) var isInstalled = false
    public private(set) var handle: DanmakuSourceHandle?
    public var serverURL: URL

    public init(serverURL: URL = URL(string: "https://danmu.336318.xyz")!) {
        self.serverURL = serverURL
    }

    public func setEnabled(_ enabled: Bool, host: BShadowHost) {
        if enabled {
            handle = DanmakuSourceHandle(client: DandanClient(baseURL: serverURL))
            isInstalled = true
            host.log("[BShadow] danmakuSource installed → \(serverURL.absoluteString)")
        } else {
            handle = nil
            isInstalled = false
            host.log("[BShadow] danmakuSource uninstalled")
        }
    }
}

// MARK: - 画质增强（Anime4K/FSRCNNX/RAVU）

public final class EnhancementHandle {
    /// 内置着色器清单。
    public let shaders: [BShadowShader]
    init(shaders: [BShadowShader]) { self.shaders = shaders }

    /// 按文件名取着色器 bundle URL，宿主传给 MPVKit 的 glsl-shaders。
    public func shaderURL(_ id: String) -> URL? { ShaderCatalog.shaderURL(id) }

    /// 用户选择启用的着色器集合（UserDefaults 驱动；默认全部启用）。
    public var selectedIDs: [String] {
        get {
            let defaults = UserDefaults.standard
            guard let saved = defaults.stringArray(forKey: "bshadow.enhancement.selected") else {
                return shaders.map(\.id)
            }
            let valid = Set(shaders.map(\.id))
            return saved.filter { valid.contains($0) }
        }
        set {
            UserDefaults.standard.set(Array(Set(newValue)), forKey: "bshadow.enhancement.selected")
        }
    }

    /// 组好的 mpv glsl-shaders 值（":" 分隔路径）；未选择任何着色器时返回 nil。
    public func mpvShaderOptionValue() -> String? {
        let paths = selectedIDs.compactMap { shaderURL($0)?.path }
        guard !paths.isEmpty else { return nil }
        return paths.joined(separator: ":")
    }
}

public final class EnhancementFeature: BShadowFeature {

    public let id = "enhancement"
    public let displayName = "画质增强（Anime4K / FSRCNNX / RAVU）"
    public let subtitle: String? = "mpv 社区预缩放着色器，配合 MPVKit 内核使用"

    public private(set) var isInstalled = false
    public private(set) var handle: EnhancementHandle?

    public init() {}

    public func setEnabled(_ enabled: Bool, host: BShadowHost) {
        if enabled {
            let shaders = ShaderCatalog.allShaders()
            // 资产完整性自检：不一致的资源不上架（还原 B manifest 校验行为）。
            let ok = ShaderCatalog.verifyAll().filter(\.ok).count
            handle = EnhancementHandle(shaders: shaders)
            isInstalled = !shaders.isEmpty && ok == shaders.count
            host.log("[BShadow] enhancement installed, shaders=\(ok)/\(shaders.count) verified")
        } else {
            handle = nil
            isInstalled = false
            host.log("[BShadow] enhancement uninstalled")
        }
    }
}

// MARK: - 一站式注册

extension BShadowGate {
    /// 宿主一行注册全部影子功能。
    @discardableResult
    public static func bootstrap(host: BShadowHost,
                                 danmakuServer: URL = URL(string: "https://danmu.336318.xyz")!) -> BShadowGate {
        let gate = BShadowGate.shared
        gate.register([
            DanmakuSourceFeature(serverURL: danmakuServer),
            EnhancementFeature(),
            EmbyFeature(),
            WatchStatsFeature(),
            AdultGateFeature(),
            ReservationFeature(),
            XiaozhiFeature(),
            DownloadsFeature(),
            CastingFeature(),
            DjmodCompatFeature()
        ], host: host)
        return gate
    }
}
