//
//  DjmodRuntimeSection.swift
//  影子功能页的 djmod 运行时 UI：masterKey 注入 → 市场源安装 → 搜索验证。
//
//  依赖 BShadowGate 的 djmodCompat 子开关：关闭时此区块隐藏。
//  masterKey 来自 djmod-lab 破译成果（B 激活会话下发），仅存 bshadow 命名空间。
//

import SwiftUI
import BShadow

struct DjmodRuntimeSection: View {
    @ObservedObject private var runtime = DjmodRuntime.shared
    @State private var masterKeyInput = UserDefaults.standard.string(forKey: "bshadow.djmod.masterkey") ?? ""
    @State private var keyApplied = UserDefaults.standard.string(forKey: "bshadow.djmod.masterkey")?.isEmpty == false
    @State private var installing = false
    @State private var progress = ""
    @State private var testResults: [String: String] = [:]   // code -> 结果摘要
    @State private var testKeyword = "霸总"

    private let gate = BShadowGate.shared

    var body: some View {
        Section("djmod 插件兼容层（B 片源生态）") {
            if !gate.isEnabled("djmodCompat") {
                Text("先在上方打开「djmod 插件兼容层」开关。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                masterKeyRow
                if keyApplied { installRow }
                if !runtime.installed.isEmpty { installedList }
                if installing { Text(progress).font(.footnote).foregroundStyle(.secondary) }
            }
        }
    }

    // MARK: masterKey

    private var masterKeyRow: some View {
        Group {
            HStack {
                Text("masterKey")
                Spacer()
                Text(keyApplied ? "已注入" : "未注入")
                    .font(.footnote)
                    .foregroundStyle(keyApplied ? .green : .secondary)
            }
            SecureField("粘贴 djmod-lab 解出的 masterKey（hex 或 base64）", text: $masterKeyInput)
                .textFieldStyle(.roundedBorder)
            Button(keyApplied ? "更新 masterKey" : "注入 masterKey") {
                guard let handle = BShadowHostBridge.djmodCompat?.handle else { return }
                let raw = masterKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !raw.isEmpty else { return }
                if raw.allSatisfy({ ($0.isHexDigit && !$0.isLetter) || "abcdefABCDEF".contains($0) }), raw.count >= 40 {
                    handle.setMasterKey(hex: raw)
                } else {
                    handle.setMasterKey(base64: raw)
                }
                UserDefaults.standard.set(raw, forKey: "bshadow.djmod.masterkey")
                keyApplied = handle.isReady
            }
            .buttonStyle(.borderedProminent)
            Text("masterKey 仅保存在本机 bshadow 命名空间，用于解密 .djmod 插件包。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: 安装

    private var installRow: some View {
        Button(installing ? "安装中…" : "从 B 市场安装源（前 12 个非成人源）") {
            Task { await installBatch() }
        }
        .buttonStyle(.bordered)
        .disabled(installing)
    }

    private func installBatch() async {
        installing = true
        defer { installing = false }
        progress = "拉取市场目录…"
        guard let handle = BShadowHostBridge.djmodCompat?.handle, handle.isReady else {
            progress = "masterKey 未注入"
            return
        }
        do {
            let catalog = try await handle.market.catalog()
            // 过滤成人源：按名称黑名单粗筛（ adult 源数量不少，逐一 info 判断成本高，名称筛 + 安装时 adult 标记）
            let blocked = ["AV", "JAV", "xHamster", "XVIDEOS", "XNXX", "SpankBang", "MissAV", "吃瓜", "色途", "91Pin", "潮流AV", "JAVFC2", "黄", "禁果", "奴娜"]
            let picked = catalog.filter { item in !blocked.contains { item.name.localizedCaseInsensitiveContains($0) } }.prefix(12)
            var done = 0
            for (code, name) in picked {
                progress = "安装 \(name)（\(done + 1)/\(picked.count)）…"
                do {
                    let data = try await handle.market.codeData(code: code)
                    let plugin = try handle.decoder.decode(data, fallbackName: code)
                    let adult = blocked.contains { name.localizedCaseInsensitiveContains($0) }
                    _ = try DjmodRuntime.shared.install(code: code, name: name, plugin: plugin, adult: adult)
                    done += 1
                } catch {
                    progress = "\(name) 安装失败：\(error.localizedDescription)"
                }
            }
            progress = "已安装 \(done) 个源"
        } catch {
            progress = "市场拉取失败：\(error.localizedDescription)"
        }
    }

    // MARK: 已安装列表 + 测试

    private var installedList: some View {
        Group {
            HStack { Text("测试搜索关键词"); Spacer(); TextField("霸总", text: $testKeyword).multilineTextAlignment(.trailing).frame(maxWidth: 140) }
            ForEach(runtime.installed) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(item.name).font(.callout)
                        Spacer()
                        Text("djmod.\(item.id)").font(.caption2).foregroundStyle(.secondary)
                    }
                    let result = testResults[item.id]
                    if let result {
                        Text(result).font(.caption2).foregroundStyle(result.hasPrefix("✅") ? .green : .red)
                    }
                    Button("搜索「\(testKeyword)」") {
                        Task { await testSearch(item) }
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                }
                .padding(.vertical, 2)
            }
            if !runtime.installed.isEmpty {
                Button("卸载全部 djmod 源", role: .destructive) {
                    DjmodRuntime.shared.shutdownAll()
                    testResults.removeAll()
                }
                .font(.caption)
            }
        }
    }

    private func testSearch(_ item: DjmodRuntime.Installed) async {
        do {
            let inst = try DjmodRuntime.shared.instance(for: item.id)
            guard inst.exported.contains("search") else {
                testResults[item.id] = "⚠️ 该源未导出 search"
                return
            }
            let r = try await inst.call("search", ["keyword": testKeyword, "page": 1])
            let n = (r as? [Any])?.count ?? ((r as? [String: Any])?["items"] as? [Any])?.count ?? 0
            testResults[item.id] = "✅ 搜索返回 \(n) 条"
        } catch {
            testResults[item.id] = "❌ \(error.localizedDescription)"
        }
    }
}
