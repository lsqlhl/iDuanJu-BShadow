# djmod → idj1 宿主适配方案（QuickJS 侧，配合 BShadow/DjmodCompat）

> BShadow 影子层负责解密（DJM1/DJM14）与标准化（`DjmodPlugin{hosts, script}`），
> 本文定义宿主 QuickJS 运行时（`STV/Plugins/PluginRuntime.swift` 家族）的转译层。
> B 插件契约（22 个桥接 API、5 个标准函数）依据：djmod-lab/PLUGIN_CONTRACT.md（宿主机）
> + Go 符号 `duanjuapp/native/core` 反编译结论。与 PLUGIN_CONTRACT.md 并读核对。

## 1. 函数映射

| B（goja，同步） | idj1（QuickJS，Promise） | 说明 |
|---|---|---|
| `categories()` | `home()` 或 `category()` | B 返回分类数组 → A `{categories:[{id,name}]}` |
| `catalogPage({categoryId,page})` | `category({id, page, offset?})` | 条目 → `{items:[{id,title,cover,remarks?}], hasMore}` |
| `search({keyword, page})` | `search({keyword, page})` | 同上；`totalEpisode` 未知时**返回 0**（硬凑 1 会显示"共一集"，见知识库） |
| `detail({id})` | `detail({id})` | B 章节数组 → A `lines:[{name:"线路1", episodes:[{id,name}]}]`（B 无多线路概念时固定一条线） |
| `resolveMedia({id, episode})` | `play({id, lineId?, episodeId?})` | 返回 `{streams:[{name,url,format}]}`；B 换真实流的 token 型站在此处换 |
| — | `capabilities` | 固定 `["detail","play","search","home","category"]`（按插件实际导出裁剪） |

manifest 转换：djmod `manifest.hosts` → idj1 `permissions.http` 白名单；`name` → `name`；
`author` 缺省填 `{name:"djmod-convert"}`；`version` 缺省 `"0.0.1"`。

## 2. 桥接 API shim（宿主 QuickJS 绑定）

B 插件调用 `host.httpGet(url, headers?)` 为**同步**返回。idj1 的 PluginNet 是 Promise 异步模型。
转译策略：在 djmod 专用沙箱里注册**同步版**桥接函数（QuickJS 宿主绑定可在 JS 调用栈内直接完成）：

```swift
// 宿主侧示意：同步 httpGet = URLSession + semaphore（djmod 专用绑定，不进 idj1 通用通道）
func httpGetSync(_ url: String, _ headers: [String:String]) -> String {
    let sem = DispatchSemaphore(value: 0)
    var payload: (Int, String)?
    var req = URLRequest(url: URL(string: url)!, timeoutInterval: 20)
    headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
    URLSession.shared.dataTask(with: req) { d, r, _ in
        payload = ((r as? HTTPURLResponse)?.statusCode ?? 0,
                   String(data: d ?? Data(), encoding: .utf8) ?? "")
        sem.signal()
    }.resume()
    sem.wait()
    return payload?.1 ?? ""
}
```

其余 B 桥接 API 到 idj1 的对应（逐个核对 PLUGIN_CONTRACT.md 后补齐实现）：
`httpPost`（同步版同上）、`base64Encode/Decode`、`md5/sha1/sha256`（CryptoKit）→ idj1 若无则
注册为 djmod 沙箱附加全局；`urlEncode/Decode`；`jsonParse/Stringify`（JS 自身可做）；
`encryptAES/des/key 过滤`——B 用 Go crypto，宿主侧用 CryptoKit 逐个对齐算法与填充。
**域名白名单强制**：shim 里校验 URL host ∈ manifest.hosts，越权直接拒绝（对齐 idj1 安全模型）。

## 3. 分发形态

- 转译后的 idj1 插件对象为内存态；落盘为标准 `.idjplugin`（`{"manifest":…, "files":{"main.js":…}}`）
  时，main.js = djmod 原始 script + 头部 shim 前导（`host.httpGet` 等由沙箱注入，不写入文件）；
- 影子开关 `djmodCompat` 关闭时宿主沙箱不注册任何 djmod 绑定，零影响；
- 每个转换出的插件独立于 A 原生插件体系（插件 id 前缀 `djmod:`），卸载/禁用互不影响。

## 4. 已知风险

1. B 插件脚本可能探测 `host.__bridge` 差异（goja vs QuickJS）——shim 补齐常见的
   `console`/`setTimeout` 全局（QuickJS 默认无 setTimeout，需宿主提供定时器绑定）；
2. token 延迟型站（resolveMedia 才换真实流）依赖 resolveMedia 时序——A 的 play() 调用时机
   与 B 一致（点击播放时），无差异；
3. `totalEpisode` 语义：B 约定未知返回 0，转换层保持原样传给 A（A 按 0=未知处理需在适配层
   确认，若 A 无此语义则转换层补 `remarks:"更新中"` 类标注）。
