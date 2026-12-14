//
//  BShadowHostBridge.swift
//  STV 侧唯一新增文件：BShadow 影子功能宿主桥。
//
//  集成原则（重要）：
//  1. 本文件是 STV 本体与 BShadow 的唯一接合点；删除本文件即彻底移除影子功能。
//  2. 总开关关闭时：不注册 feature、不显示设置入口、零网络、零资源加载。
//  3. 各功能的接合查询（如弹幕源 handle）必须走 BShadowGate.shared 的
//     开关判断，禁止绕过 Gate 直接持有 handle。
//
//  project.yml 需要的改动（XcodeGen）：
//    packages: 下加
//      BShadow:
//        path: Packages/BShadow
//    STV target dependencies: 下加
//      - package: BShadow
//        product: BShadow
//

import Foundation
import SwiftUI
import BShadow

/// 宿主能力实现：只喂给 BShadow 必要信息。
final class STVBShadowHost: BShadowHost {
    func currentPlaybackTitle() -> String? {
        // 接合点：返回当前播放剧名（如正在播的短剧标题）。
        // 初版返回 nil，宿主接线时由播放协调器填充。
        nil
    }

    func currentEpisodeTitle() -> String? {
        // 接合点：返回当前集标题。
        nil
    }

    func log(_ message: String) {
        // 独立前缀日志，方便与 A 本体日志区分。
        print("[BShadow]", message)
    }
}

/// 影子功能开关中心。在 App 启动早期调用 `BShadowHostBridge.prepare()`。
enum BShadowHostBridge {

    /// 宿主实例必须常驻（Gate 持 weak 引用）。
    private static let hostInstance = STVBShadowHost()

    /// App 启动时调用（STVApp.swift 的 init/onAppear 处加一行）。
    /// 总开关默认关闭：不注册、不加载、不显示任何东西。
    static func prepare() {
        BShadowGate.bootstrap(host: hostInstance)
    }

    /// 沉浸式界面（B 风格首页）：独立于影子功能总开关的 UI 偏好，
    /// 关闭 = A 经典首页。存于 bshadow.ui.immersive。
    static var uiImmersive: Bool {
        UserDefaults.standard.bool(forKey: "bshadow.ui.immersive")
    }

    static func setUIImmersive(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: "bshadow.ui.immersive")
    }

    /// 沉浸式界面是否可用（至少装有一个可用片源才有意义）。
    static var uiImmersiveAvailable: Bool { true }

    /// 设置页角标：显示已启用子功能数量。
    static var shadowBadge: String {
        let gate = BShadowGate.shared
        guard gate.isMasterEnabled else { return "未开启" }
        let on = gate.features.filter { gate.isEnabled($0.id) }.count
        return on > 0 ? "已启用 \(on) 项" : "总开关已开"
    }

    /// 弹幕源句柄（宿主播放器在需要弹幕时查询；未安装返回 nil）。
    static var danmakuSource: DanmakuSourceHandle? {
        guard BShadowGate.shared.isMasterEnabled,
              BShadowGate.shared.isEnabled("danmakuSource") else { return nil }
        return (BShadowGate.shared.feature(id: "danmakuSource") as? DanmakuSourceFeature)?.handle
    }

    /// 画质增强句柄（宿主 MPVKit 播放器查询；未安装返回 nil）。
    static var enhancement: EnhancementHandle? {
        guard BShadowGate.shared.isMasterEnabled,
              BShadowGate.shared.isEnabled("enhancement") else { return nil }
        return (BShadowGate.shared.feature(id: "enhancement") as? EnhancementFeature)?.handle
    }

    /// Emby 功能句柄（管理服务器列表与客户端；未安装返回 nil）。
    static var emby: EmbyFeature? {
        guard BShadowGate.shared.isMasterEnabled,
              BShadowGate.shared.isEnabled("emby") else { return nil }
        return BShadowGate.shared.feature(id: "emby") as? EmbyFeature
    }

    /// 观看统计句柄（播放器开始/结束时 record；未安装返回 nil）。
    static var watchStats: WatchStatsHandle? {
        guard BShadowGate.shared.isMasterEnabled,
              BShadowGate.shared.isEnabled("watchStats") else { return nil }
        return (BShadowGate.shared.feature(id: "watchStats") as? WatchStatsFeature)?.handle
    }

    /// 成人门句柄（进入成人源前 verify；未安装返回 nil）。
    static var adultGate: AdultGateHandle? {
        guard BShadowGate.shared.isMasterEnabled,
              BShadowGate.shared.isEnabled("adultGate") else { return nil }
        return (BShadowGate.shared.feature(id: "adultGate") as? AdultGateFeature)?.handle
    }

    /// 预约追更句柄（设置 provider 后 startAutoCheck；未安装返回 nil）。
    static var reservations: ReservationHandle? {
        guard BShadowGate.shared.isMasterEnabled,
              BShadowGate.shared.isEnabled("reservations") else { return nil }
        return (BShadowGate.shared.feature(id: "reservations") as? ReservationFeature)?.handle
    }

    /// 小智语音客户端（挂 codec 后 connect；未安装返回 nil）。
    static var xiaozhi: XiaozhiClient? {
        guard BShadowGate.shared.isMasterEnabled,
              BShadowGate.shared.isEnabled("xiaozhi") else { return nil }
        return (BShadowGate.shared.feature(id: "xiaozhi") as? XiaozhiFeature)?.client
    }

    /// 下载管理句柄（未安装返回 nil）。
    static var downloads: DownloadsHandle? {
        guard BShadowGate.shared.isMasterEnabled,
              BShadowGate.shared.isEnabled("downloads") else { return nil }
        return (BShadowGate.shared.feature(id: "downloads") as? DownloadsFeature)?.handle
    }

    /// djmod 兼容层句柄（未安装返回 nil）。
    static var djmodCompat: DjmodHandle? {
        guard BShadowGate.shared.isMasterEnabled,
              BShadowGate.shared.isEnabled("djmodCompat") else { return nil }
        return (BShadowGate.shared.feature(id: "djmodCompat") as? DjmodCompatFeature)?.handle
    }

    /// 投屏发现层（未安装返回 nil）。
    static var casting: CastingFeature? {
        guard BShadowGate.shared.isMasterEnabled,
              BShadowGate.shared.isEnabled("casting") else { return nil }
        return BShadowGate.shared.feature(id: "casting") as? CastingFeature
    }
}

/// 设置页挂接视图：设置页加一行 NavigationLink 指向此视图即可。
struct BShadowSettingsView: View {
    @State private var master = BShadowGate.shared.isMasterEnabled
    @State private var danmakuOn = BShadowGate.shared.isEnabled("danmakuSource")
    @State private var enhanceOn = BShadowGate.shared.isEnabled("enhancement")
    @State private var embyOn = BShadowGate.shared.isEnabled("emby")
    @State private var statsOn = BShadowGate.shared.isEnabled("watchStats")
    @State private var gateOn = BShadowGate.shared.isEnabled("adultGate")
    @State private var reserveOn = BShadowGate.shared.isEnabled("reservations")
    @State private var xiaozhiOn = BShadowGate.shared.isEnabled("xiaozhi")
    @State private var downloadsOn = BShadowGate.shared.isEnabled("downloads")
    @State private var immersiveOn = BShadowHostBridge.uiImmersive

    var body: some View {
        Form {
            Section("B 影子功能（完全隔离实验区）") {
                Toggle("启用影子功能总开关", isOn: $master)
                    .onChange(of: master) { newValue in
                        BShadowGate.shared.isMasterEnabled = newValue
                    }
                if master {
                    Text("影子功能运行在独立模块中，不影响 A 本体任何行为；随时可整体关闭或删除。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if master {
                Section("播放体验") {
                    Toggle("弹幕增强源（dandanplay 兼容）", isOn: $danmakuOn)
                        .onChange(of: danmakuOn) { n in BShadowGate.shared.setEnabled(n, for: "danmakuSource") }
                    Toggle("画质增强着色器（Anime4K/FSRCNNX/RAVU）", isOn: $enhanceOn)
                        .onChange(of: enhanceOn) { n in BShadowGate.shared.setEnabled(n, for: "enhancement") }
                }
                Section("媒体与同步") {
                    Toggle("Emby 服务器对接", isOn: $embyOn)
                        .onChange(of: embyOn) { n in BShadowGate.shared.setEnabled(n, for: "emby") }
                    Toggle("预约追更", isOn: $reserveOn)
                        .onChange(of: reserveOn) { n in BShadowGate.shared.setEnabled(n, for: "reservations") }
                    Toggle("下载管理", isOn: $downloadsOn)
                        .onChange(of: downloadsOn) { n in BShadowGate.shared.setEnabled(n, for: "downloads") }
                }
                Section("记录与安全") {
                    Toggle("观看统计（本地）", isOn: $statsOn)
                        .onChange(of: statsOn) { n in BShadowGate.shared.setEnabled(n, for: "watchStats") }
                    Toggle("成人内容 PIN 门", isOn: $gateOn)
                        .onChange(of: gateOn) { n in BShadowGate.shared.setEnabled(n, for: "adultGate") }
                }
                Section("AI 语音") {
                    Toggle("小智 AI 语音助手", isOn: $xiaozhiOn)
                        .onChange(of: xiaozhiOn) { n in BShadowGate.shared.setEnabled(n, for: "xiaozhi") }
                    if xiaozhiOn {
                        Text("需在宿主侧注入 Opus 编解码实现后方可通话。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Section("界面") {
                    Toggle("沉浸式首页（B 风格）", isOn: $immersiveOn)
                        .onChange(of: immersiveOn) { _, n in
                            BShadowHostBridge.setUIImmersive(n)
                        }
                    if immersiveOn {
                        Text("全屏海报首页 + 源胶囊切换；关闭即恢复 A 经典首页。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                DjmodRuntimeSection()
                Section("说明") {
                    Text("弹幕源默认服务：danmu.336318.xyz（B 同款 dandanplay 兼容服务），可替换为任意兼容服务器。")
                    Text("画质增强着色器内置于影子模块，经 SHA-256 校验后启用。")
                    Text("全部数据仅存于本机 bshadow.* 命名空间；关闭开关即卸载运行时状态。")
                }
            }
        }
        .navigationTitle("B 影子功能")
    }
}
