//
//  DjmodSandbox.swift
//  djmod 插件运行时适配器：把 B 生态 .djmod 插件跑在 A 的 QuickJS 沙箱里。
//
//  复用：idj_* C API（QuickJS 封装）、PluginHostContext（域名白名单/UA/安全策略/
//  同步 http.request）、PluginNet（网络栈）。差异：
//  - prelude 为 djmod 专用（同步 host，goja 语义）——A 沙箱底层 call() 本身就是
//    同步的（PluginHostContext.handle 在 JS 调用栈内完成），只有 idj1 的
//    async 包装是我们不需要的；
//  - 导出集为 djmod 五函数：categories / catalogPage / search / detail / resolveMedia；
//  - 插件对象 = 脚本尾表达式（function 声明提升后直接引用）；
//  - idj_call 自动 await Promise：djmod 同步函数与 async 函数都兼容。
//
//  隔离：实例、存储、目录全部位于 djmod 前缀命名空间；开关关闭即全部卸载。
//

import Foundation
import CQuickJS
import BShadow

// MARK: - djmod prelude（同步 host shim）

enum DjmodPrelude {
    static let source = #"""
(function (h) {
  'use strict';
  const call = (n, a) => { const r = h(n, JSON.stringify(a === undefined ? null : a)); return r === undefined ? undefined : JSON.parse(r); };
  const bodyText = (r) => { if (!r) return ''; if (typeof r.body === 'string') return r.body; return JSON.stringify(r.body); };
  const missing = [];
  const host = {
    httpGet: (url, headers) => bodyText(call('http.request', { url: String(url), headers: headers || {} })),
    httpPost: (url, body, headers) => bodyText(call('http.request', { url: String(url), method: 'POST', body: body == null ? '' : String(body), headers: headers || {} })),
    httpJson: (url, headers) => { const r = call('http.request', { url: String(url), headers: headers || {} }); return r && r.body !== undefined && typeof r.body !== 'string' ? r.body : bodyText(r); },
    md5: (s) => call('crypto.hash', { alg: 'md5', data: String(s) }),
    sha1: (s) => call('crypto.hash', { alg: 'sha1', data: String(s) }),
    sha256: (s) => call('crypto.hash', { alg: 'sha256', data: String(s) }),
    base64Encode: (s) => call('codec.convert', { data: String(s), from: 'utf8', to: 'base64' }),
    base64Decode: (s) => call('codec.convert', { data: String(s), from: 'base64', to: 'utf8' }),
    hexDecode: (s) => call('codec.convert', { data: String(s), from: 'hex', to: 'utf8' }),
    urlEncode: (s) => encodeURIComponent(String(s)),
    urlDecode: (s) => decodeURIComponent(String(s)),
    gunzip: (b64) => call('codec.gunzip', { data: String(b64) }),
    storage: {
      get: (k) => call('storage.get', { k: String(k) }),
      set: (k, v) => { call('storage.set', { k: String(k), v: v === undefined ? null : v }); },
      remove: (k) => { call('storage.remove', { k: String(k) }); }
    },
    log: (...a) => { call('log', { m: '[djmod] ' + a.map(x => typeof x === 'string' ? x : JSON.stringify(x)).join(' ') }); },
    version: call('host.version'),
    has: (cap) => call('host.has', { cap: String(cap) })
  };
  Object.defineProperty(globalThis, 'host', { value: host, enumerable: false, writable: false, configurable: false });
  globalThis.console = { log: host.log, info: host.log, warn: host.log, error: host.log };
  // 未覆盖的 B 桥接 API：调用即记录（插件继续以 undefined 行为运行，便于按需补齐）。
  globalThis.__missingApi = (name) => { if (missing.indexOf(name) < 0) { missing.push(name); host.log('missing bridge api: ' + name); } };
})(globalThis.__host);
delete globalThis.__host;
"""#
}

// MARK: - manifest 转换

enum DjmodManifestFactory {
    /// DjmodPlugin（BShadow 解密产物）→ idj1 PluginManifest。
    /// id 固定 `djmod.<code>` 反向域名；域名白名单 = manifest.hosts。
    static func makeManifest(_ plugin: DjmodPlugin, adult: Bool = false) -> PluginManifest? {
        let code = plugin.id.lowercased().trimmingCharacters(in: .alphanumerics.inverted)
        let safeCode = String(code.prefix(40)).isEmpty ? "unknown" : String(code.prefix(40))
        let hosts = plugin.hosts.isEmpty ? ["example.invalid"] : plugin.hosts
        return PluginManifest(
            schema: 1,
            id: "djmod.\(safeCode)",
            name: String(plugin.name.prefix(40)),
            version: "1.0.0",
            author: .init(name: "djmod:\(plugin.id)", contact: nil),
            description: "由 djmod 兼容层转换（\(plugin.id)）",
            type: .shortdrama,
            adult: adult,
            language: ["zh"],
            minAppVersion: "1.0.0",
            entry: "main.js",
            icon: nil,
            loginUrl: nil,
            permissions: .init(http: hosts),
            capabilities: ["home", "category", "search", "detail", "play"],
            settings: nil,
            update: nil,
            integrity: nil
        )
    }
}

// MARK: - 运行实例

final class DjmodInstance: @unchecked Sendable {
    static let memoryLimit = 64 << 20
    static let stackLimit = 2 << 20
    /// djmod 五标准导出。
    static let exports = ["categories", "catalogPage", "search", "detail", "resolveMedia"]

    let manifest: PluginManifest
    let host: PluginHostContext
    private let thread: PluginThread
    private var box: OpaquePointer?
    private(set) var exported: Set<String> = []

    /// dir = 插件工作目录（存储/缓存），与 A 原生插件目录完全分离。
    init(plugin: DjmodPlugin, dir: URL, adult: Bool = false) throws {
        guard let manifest = DjmodManifestFactory.makeManifest(plugin, adult: adult) else {
            throw PluginError.runtime(code: "E_MANIFEST", message: "djmod manifest 转换失败")
        }
        self.manifest = manifest
        host = PluginHostContext(manifest: manifest, dir: dir, settings: [:], extraDomains: [], learnedUA: nil)
        thread = PluginThread(name: "djmod." + manifest.id)
        thread.start()
        var failure: PluginError?
        let sem = DispatchSemaphore(value: 0)
        let h = host
        thread.enqueue { [self] in
            let b = idj_new(Self.memoryLimit, Self.stackLimit, idjHostCallback, Unmanaged.passUnretained(h).toOpaque())
            var err: UnsafeMutablePointer<CChar>?
            // 尾表达式：function 声明提升后直接引用五个导出（缺失 → undefined）。
            let tail = "\n;({ categories: typeof categories !== 'undefined' ? categories : null," +
                " catalogPage: typeof catalogPage !== 'undefined' ? catalogPage : null," +
                " search: typeof search !== 'undefined' ? search : null," +
                " detail: typeof detail !== 'undefined' ? detail : null," +
                " resolveMedia: typeof resolveMedia !== 'undefined' ? resolveMedia : null });"
            if let b, idj_load(b, DjmodPrelude.source, plugin.script + tail, "main.js", 5, &err) == 0 {
                box = b
                exported = Set(Self.exports.filter { idj_has(b, $0) != 0 })
            } else {
                failure = err.map { PluginError.runtime(json: String(cString: $0)) } ?? .runtime(code: "E_INTERNAL", message: "QuickJS 初始化失败")
                if let err { idj_str_free(err) }
                if let b { idj_free(b) }
            }
            h.endCall()
            sem.signal()
        }
        sem.wait()
        if let failure { h.net.cancel(); thread.stop(); throw failure }
    }

    deinit { shutdown() }

    func shutdown() {
        guard let b = box else { return }
        box = nil
        let t = thread
        let h = host
        h.net.cancel()
        t.enqueue { idj_free(b); _ = h }
        t.stop()
    }

    /// 同步语义函数调用（idj_call 自动 await，djmod 同步/async 函数均兼容）。
    func call(_ fn: String, _ arg: [String: Any], timeout: Double = 15) async throws -> Any {
        let argJSON = String(decoding: (try? JSONSerialization.data(withJSONObject: arg)) ?? Data("{}".utf8), as: UTF8.self)
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Any, Error>) in
            thread.enqueue { [self] in
                guard let b = box else { cont.resume(throwing: PluginError.runtime(code: "E_INTERNAL", message: "插件已停用")); return }
                host.beginCall()
                var err: UnsafeMutablePointer<CChar>?
                let r = idj_call(b, fn, argJSON, timeout, &err)
                host.endCall()
                if let r {
                    let s = String(cString: r)
                    idj_str_free(r)
                    let v = (try? JSONSerialization.jsonObject(with: Data(s.utf8), options: [.fragmentsAllowed])) ?? NSNull()
                    cont.resume(returning: v)
                } else {
                    let e = err.map { PluginError.runtime(json: String(cString: $0)) } ?? .runtime(code: "E_INTERNAL", message: "unknown")
                    if let err { idj_str_free(err) }
                    cont.resume(throwing: e)
                }
            }
        }
    }
}

// MARK: - 运行时管理器

/// djmod 插件运行时：安装（解密→落盘）、实例缓存、按需调用。
/// 生命周期由 BShadowGate 的 djmodCompat 子开关控制。
@MainActor
final class DjmodRuntime: ObservableObject {

    static let shared = DjmodRuntime()

    struct Installed: Identifiable {
        let id: String            // 插件 code，如 HG66
        let name: String
        let manifest: PluginManifest
        let exported: [String]
    }

    @Published private(set) var installed: [Installed] = []

    private var instances: [String: DjmodInstance] = [:]

    // 分类缓存 + 已安装快照（nonisolated 存储：SiteKit.all 可能在任意线程调用）
    nonisolated static func installedSources() -> [DramaSource] {
        StateBox.lock.lock(); defer { StateBox.lock.unlock() }
        return StateBox.installedCodes.map { DramaSource.djmod($0) }
    }

    nonisolated static func cachedCategories(_ code: String) -> [(id: String, name: String)] {
        StateBox.lock.lock(); defer { StateBox.lock.unlock() }
        return StateBox.categoryCache[code] ?? []
    }

    nonisolated static func cacheCategories(_ code: String, _ cats: [(id: String, name: String)]) {
        StateBox.lock.lock(); defer { StateBox.lock.unlock() }
        StateBox.categoryCache[code] = cats
    }

    nonisolated static func isInstalled(_ code: String) -> Bool {
        StateBox.lock.lock(); defer { StateBox.lock.unlock() }
        return StateBox.installedCodes.contains(code)
    }

    /// 非 actor 隔离的全局状态容器（DjmodRuntime 是 @MainActor，但其快照必须跨线程可读）。
    private enum StateBox {
        static let lock = NSLock()
        static var categoryCache: [String: [(id: String, name: String)]] = [:]
        static var installedCodes: [String] = []
        static var instances: [String: DjmodInstance] = [:]
    }

    nonisolated static var workDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("BShadow/djmod", isDirectory: true)
    }

    private init() {
        try? FileManager.default.createDirectory(at: Self.workDir, withIntermediateDirectories: true)
    }

    /// 安装一个 djmod 源（市场 code + 解密产物）。落盘 main.js + manifest.json 供运行时读取。
    @discardableResult
    func install(code: String, name: String, plugin: DjmodPlugin, adult: Bool = false) throws -> Installed {
        guard let manifest = DjmodManifestFactory.makeManifest(plugin, adult: adult) else {
            throw PluginError.runtime(code: "E_MANIFEST", message: "manifest 转换失败")
        }
        let dir = Self.workDir.appendingPathComponent(manifest.id, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try plugin.script.write(to: dir.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
        let mdata = try JSONEncoder().encode(manifest)
        try mdata.write(to: dir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        let item = Installed(id: code, name: name, manifest: manifest, exported: Array(DjmodInstance.exports))
        installed.removeAll { $0.id == code }
        installed.append(item)
        StateBox.lock.lock()
        if !StateBox.installedCodes.contains(code) { StateBox.installedCodes.append(code) }
        StateBox.lock.unlock()
        return item
    }

    func shutdownAll() {
        StateBox.lock.lock()
        StateBox.instances.values.forEach { $0.shutdown() }
        StateBox.instances.removeAll()
        StateBox.installedCodes.removeAll()
        StateBox.lock.unlock()
        installed.removeAll()
    }

    /// 取（或建）运行实例。nonisolated：Provider 在任意上下文调用。
    nonisolated func instance(for code: String) throws -> DjmodInstance {
        StateBox.lock.lock()
        if let i = StateBox.instances[code] { StateBox.lock.unlock(); return i }
        StateBox.lock.unlock()
        guard StateBox.installedCodes.contains(code) else {
            throw PluginError.runtime(code: "E_NOT_INSTALLED", message: "djmod \(code) 未安装")
        }
        let manifestID = "djmod." + code.lowercased().trimmingCharacters(in: .alphanumerics.inverted)
        let dir = Self.workDir.appendingPathComponent(manifestID, isDirectory: true)
        let manifest = try PluginManifest.decode(try Data(contentsOf: dir.appendingPathComponent("manifest.json")))
        let script = try String(contentsOf: dir.appendingPathComponent("main.js"), encoding: .utf8)
        let plugin = DjmodPlugin(id: code, name: manifest.name, filename: nil,
                                 hosts: manifest.permissions.http, script: script, rawManifest: [:])
        let inst = try DjmodInstance(plugin: plugin, dir: dir)
        StateBox.lock.lock()
        StateBox.instances[code] = inst
        StateBox.lock.unlock()
        return inst
    }
}
