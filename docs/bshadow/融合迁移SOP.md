# BShadow 功能正式融合 SOP（影子 → STV 本体）

> 前提：该功能在影子模块里已跑稳、你决定"转正"。
> 原则：一次只迁一个功能；迁移后影子层立即删除对应注册，杜绝双份。

## 迁移流程（以 danmakuSource 为例）

1. **代码搬迁**
   ```
   Packages/BShadow/Sources/BShadow/
     DandanModels.swift、DandanClient.swift   →  STV/Providers/Danmaku/（或合适目录）
   ```
   - 类名改前缀 `Dandan*` → `STVDanmaku*`（或保持，看 A 命名风格）；
   - `DandanClient` 改为使用 A 的网络栈（SegmentFeed / PluginNet 的既有通道），删除影子
     独立 URLSession（合并后统一超时/代理/日志策略）；
   - `DandanError` 文案并入 A 的错误体系。

2. **持久化迁移**
   - `bshadow.danmaku.*` 键 → A 命名空间（如 `danmaku.dandan.*`）；
   - 写一次性迁移函数：首次启动检测旧键 → 复制 → 删除旧键（用户无感）。

3. **注册转换**
   - 删除 `Features.swift` 里 `DanmakuSourceFeature` 注册项 + `Features2/3` 对应声明；
   - A 本体设置页把该功能从「B 影子功能」移到正式功能分区；
   - `BShadowHostBridge.danmakuSource` 查询接口删除，接线点改为直接持有。

4. **验证**
   - `xcodebuild test` 全绿（影子测试移进 STVTests 改名）；
   - 开关回归：确认该功能不再出现在影子开关列表；
   - 总开关关闭时其余影子功能不受影响。

5. **清理**
   - git 删除迁移走的影子文件；README 功能表状态改「已转正」；
   - bump `bshadow.*` 保留项版本。

## 批量放弃（整组丢弃）

删 `Packages/BShadow/` + `STV/BShadowHostBridge.swift` + project.yml 两行 → 提交。无任何残留数据
（全部在 `bshadow.*` 命名空间，随卸载自然遗留在沙盒、可无害保留）。

## 当前状态表（随迁移更新）

| 功能 | 影子 id | 状态 |
|---|---|---|
| dandanplay 弹幕源 | danmakuSource | 影子（就绪） |
| 画质增强着色器 | enhancement | 影子（就绪） |
| Emby 对接 | emby | 影子（就绪） |
| 预约追更 | reservations | 影子（就绪） |
| 观看统计 | watchStats | 影子（就绪） |
| 成人 PIN 门 | adultGate | 影子（就绪） |
| 小智语音 | xiaozhi | 影子（协议层；codec 宿主注入） |
| 下载管理 | downloads | 影子（基础队列） |
| 投屏 | casting | 影子（发现层；传输栈分阶段） |
| djmod 兼容 | djmodCompat | 影子（解密就绪；QuickJS 适配待宿主） |
