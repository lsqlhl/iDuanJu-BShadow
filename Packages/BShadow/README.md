# BShadow — i 短剧影子功能模块

逆向自 InPlayer（短剧之家 duanjuzhijia-phone 4.6.213）的**完全隔离**功能模块集。
宿主为 [iDuanJu](https://github.com/my-name-is-alan/iDuanJu)（i 短剧）。

## 设计铁律

1. **零依赖**：本 Package 不 import 任何 STV 模块，仅 Foundation/CryptoKit/Network/NetworkExtension 系统框架；
2. **两级开关**：总开关 `bshadow.master.enabled` + 每功能子开关 `bshadow.<id>.enabled`（UserDefaults 独立命名空间）；
3. **关闭即无痕**：总开关关闭时不注册、不加载、不显示、零网络——宿主行为与原版一致；
4. **删除即移除**：删掉 `Packages/BShadow/` 与 `STV/BShadowHostBridge.swift` 两个路径即彻底移除，无残留。

## 功能清单（10）

| id | 功能 | 还原自 B | 状态 |
|---|---|---|---|
| danmakuSource | dandanplay 兼容弹幕源 | danmu.336318.xyz 协议 | ✅ 完整 |
| enhancement | Anime4K/FSRCNNX/RAVU 着色器 | video_enhancement 资产 | ✅ 完整（SHA-256 校验） |
| emby | Emby 服务器对接 | embyProvider | ✅ 完整（标准 Emby API） |
| reservations | 预约追更 | reservation_* 家族 | ✅ 完整（Provider 注入） |
| watchStats | 观看统计 | watch_stats 家族 | ✅ 完整（本地） |
| adultGate | 成人内容 PIN 门 | adult_auth/adult_pin | ✅ 完整（SHA256+冷却） |
| xiaozhi | 小智 AI 语音 | XiaozhiController 协议层 | ✅ 协议层（Opus 编解码宿主注入） |
| downloads | 下载管理 | app_downloads 家族 | ✅ 基础（后台下载队列） |
| casting | AirPlay 设备发现 | app_airplay 发现层 | 🔧 骨架（传输栈分阶段还原） |
| djmodCompat | djmod 插件兼容 | duanjuapp/native/core | ✅ 解密+标准化（QuickJS 适配在宿主） |

## 使用

```swift
// App 启动早期（如 STVApp.init）：
BShadowHostBridge.prepare()

// 设置页：
if BShadowHostBridge.settingsEntryVisible {
    NavigationLink("B 影子功能") { BShadowSettingsView() }
}

// 查询能力（示例：弹幕源）：
let source = BShadowHostBridge.danmakuSource
let comments = await source?.fetch(anime: "剧名", episode: "第1集")
```

## djmod masterKey 注入

解密 B 生态 `.djmod` 需要 masterKey（B 激活会话下发，`djmod-lab` 已破译密钥链）：

```swift
BShadowHostBridge.djmodCompat?.setMasterKey(hex: "…32字节…")
// 或 setMasterKey(base64: "…")
```

注入后即可解密市场源并转出标准化插件定义（manifest.hosts + ES5 script）。

## 测试

```bash
swift test --package-path Packages/BShadow   # 或 xcodebuild -only-testing:BShadowTests
```

覆盖：开关隔离（总开关关闭必须整体卸载）、注册幂等、dandanplay/Emby 模型解码、
观看统计聚合、PIN 生命周期、预约检查 mock 链路、着色器 SHA-256 校验、
djmod 解密回环、gzip roundtrip、坏魔数拒绝。

## 许可

随宿主项目 GPL-3.0。内置着色器 Anime4K(MIT)/FSRCNNX/RAVU(LGPL-3.0) 见 manifest.json 上游链接。
