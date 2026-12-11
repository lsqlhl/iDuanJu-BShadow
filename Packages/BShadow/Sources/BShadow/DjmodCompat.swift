//
//  DjmodCompat.swift
//  djmod 插件兼容层（还原 B 的 .djmod 插件体系【已破译，见知识库 djmod-lab】）。
//
//  格式（DJM1，已反向确认）：
//    [0:4]  魔数 "DJM1"（4.6.213 出现新魔数 "DJM14"，头长 5）
//    [H:H+12] 12 字节 AES-GCM nonce
//    [H+12:] 密文 + 16 字节 tag
//    AES-256-GCM，AAD = 魔数字节（"DJM1" / "DJM14"）
//    明文 = gzip(JSON 插件定义)
//
//  密钥：djmodKey = SHA256(masterKey ‖ "djmod:v1")。
//  masterKey 由 B 激活会话下发（ext_s.dat 解封 JSON 的 .m 字段 base64），
//  通过本层 `setMasterKey` 注入（用户从 djmod-lab 成果或设备会话导出）。
//
//  解密产物（插件定义）：
//    { "manifest": { "hosts": ["..."] , ... }, "script": "<ES5 JS>" }
//  script 必须导出 5 个标准函数：
//    categories / catalogPage / search / detail / resolveMedia
//  桥接 API 22 个（host.httpGet 同步语义等），由宿主 QuickJS 适配层
//  转译为 A 的 idj1 插件接口——BShadow 只负责解密与标准化，不碰运行时。
//

import Foundation
import CryptoKit

// MARK: - Gzip（Foundation 无 gzip 容器解码，手剥头部 + raw deflate）

enum Gzip {
    static func decompress(_ data: Data) throws -> Data {
        // RFC 1952 头：1f 8b CM FLG [MTIME 4][XFL OS] [EXTRA][NAME][COMMENT][HCRC]
        let b = [UInt8](data)
        guard b.count > 10, b[0] == 0x1f, b[1] == 0x8b, b[2] == 8 else {
            throw DjmodError.notGzip
        }
        let flg = b[3]
        var offset = 10
        if flg & 0x04 != 0 {                       // FEXTRA
            guard offset + 2 <= b.count else { throw DjmodError.notGzip }
            let xlen = Int(b[offset]) | (Int(b[offset + 1]) << 8)
            offset += 2 + xlen
        }
        if flg & 0x08 != 0 {                       // FNAME
            while offset < b.count, b[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flg & 0x10 != 0 {                       // FCOMMENT
            while offset < b.count, b[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flg & 0x02 != 0 { offset += 2 }         // FHCRC
        guard offset < b.count else { throw DjmodError.notGzip }
        let deflate = data.subdata(in: offset ..< data.count - 8)   // 去 CRC32+ISIZE 尾
        return try (deflate as NSData).decompressed(using: .zlib) as Data
    }

    static func compress(_ data: Data) -> Data {
        let body = ((try? (data as NSData).compressed(using: .zlib)) as Data?) ?? data
        // 写最小 gzip 头（mtime=0，无额外字段）+ CRC32 + ISIZE。
        var out = Data([0x1f, 0x8b, 0x08, 0x00, 0, 0, 0, 0, 0x00, 0xff])
        out.append(body)
        out.append(contentsOf: crc32(data).littleEndianBytes)
        out.append(contentsOf: UInt32(truncatingIfNeeded: data.count).littleEndianBytes)
        return out
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var table: [UInt32] = (0..<256).map { i -> UInt32 in
            var c: UInt32 = UInt32(i)
            for _ in 0..<8 { c = (c & 1) != 0 ? (0xedb88320 ^ (c >> 1)) : (c >> 1) }
            return c
        }
        var crc: UInt32 = 0xffffffff
        for byte in [UInt8](data) { crc = table[Int((crc ^ UInt32(byte)) & 0xff)] ^ (crc >> 8) }
        return crc ^ 0xffffffff
    }
}

private extension UInt32 {
    var littleEndianBytes: [UInt8] {
        [UInt8(truncatingIfNeeded: self), UInt8(truncatingIfNeeded: self >> 8),
         UInt8(truncatingIfNeeded: self >> 16), UInt8(truncatingIfNeeded: self >> 24)]
    }
}

// MARK: - 错误

public enum DjmodError: LocalizedError {
    case badMagic
    case shortPayload
    case decryptFailed
    case notGzip
    case badManifest
    case noMasterKey

    public var errorDescription: String? {
        switch self {
        case .badMagic: return "djmod 魔数不符（非 DJM1/DJM14）"
        case .shortPayload: return "djmod 载荷过短"
        case .decryptFailed: return "djmod 解密失败（masterKey 不匹配或格式变更）"
        case .notGzip: return "解密产物不是 gzip 数据"
        case .badManifest: return "插件定义缺少 manifest/script"
        case .noMasterKey: return "未注入 masterKey"
        }
    }
}

// MARK: - 插件定义

public struct DjmodPlugin: Identifiable {
    public let id: String          // 插件 code（如 HG66）或文件名
    public let name: String
    public let filename: String?
    /// 域名白名单（manifest.hosts）。
    public let hosts: [String]
    /// ES5 脚本源码（须导出 categories/catalogPage/search/detail/resolveMedia）。
    public let script: String
    public let rawManifest: [String: Any]

    public init(id: String, name: String, filename: String?, hosts: [String], script: String, rawManifest: [String: Any]) {
        self.id = id
        self.name = name
        self.filename = filename
        self.hosts = hosts
        self.script = script
        self.rawManifest = rawManifest
    }
}

// MARK: - 解码器

public final class DjmodDecoder {

    private(set) var djmodKey: Data?

    public init() {}

    /// 注入 masterKey（32 字节，base64 或 hex 或原始 Data 皆可）。
    public func setMasterKey(_ raw: Data) {
        let k = raw.count == 32 ? raw : Data(SHA256.hash(data: raw))
        djmodKey = Data(SHA256.hash(data: k + Data("djmod:v1".utf8)))
    }

    public func setMasterKey(base64: String) {
        if let d = Data(base64Encoded: base64) { setMasterKey(d) }
    }

    public func setMasterKey(hex: String) {
        if let d = Data(hexString: hex) { setMasterKey(d) }
    }

    /// 解密单个 .djmod 文件。
    public func decode(_ data: Data, fallbackName: String = "unknown") throws -> DjmodPlugin {
        guard let key = djmodKey else { throw DjmodError.noMasterKey }
        // 魔数与头长：DJM1=4 / DJM14=5。
        let magic4 = data.prefix(4)
        let magic5 = data.prefix(5)
        let (magic, headerLen): (Data, Int)
        if magic5 == Data("DJM14".utf8) { magic = magic5; headerLen = 5 }
        else if magic4 == Data("DJM1".utf8) { magic = magic4; headerLen = 4 }
        else { throw DjmodError.badMagic }
        guard data.count >= headerLen + 12 + 16 else { throw DjmodError.shortPayload }

        let nonce = data.subdata(in: headerLen ..< headerLen + 12)
        let body = data.subdata(in: headerLen + 12 ..< data.count)
        let sealedBox = try AES.GCM.SealedBox(combined: nonce + body)
        let plain: Data
        do {
            plain = try AES.GCM.open(sealedBox, using: SymmetricKey(data: key), authenticating: magic)
        } catch {
            throw DjmodError.decryptFailed
        }
        let json = try Gzip.decompress(plain)
        return try plugin(from: json, id: fallbackName)
    }

    /// 从市场 API 组合解码：info（name/filename）+ code 产物。
    public func decode(info: DjmodMarketInfo, codeData: Data) throws -> DjmodPlugin {
        try decode(codeData, fallbackName: info.code)
    }

    private func plugin(from json: Data, id: String) throws -> DjmodPlugin {
        guard let obj = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else {
            throw DjmodError.badManifest
        }
        let manifest = obj["manifest"] as? [String: Any] ?? [:]
        guard let script = (obj["script"] as? String) ?? (obj["code"] as? String), !script.isEmpty else {
            throw DjmodError.badManifest
        }
        let hosts = (manifest["hosts"] as? [Any])?.compactMap { $0 as? String } ?? []
        let name = (manifest["name"] as? String) ?? (manifest["title"] as? String) ?? id
        return DjmodPlugin(id: id, name: name, filename: manifest["filename"] as? String,
                           hosts: hosts, script: script, rawManifest: manifest)
    }
}

// MARK: - 市场 API 客户端（plugin.336318.xyz【观察】）

public struct DjmodMarketInfo: Decodable, Equatable {
    public let ok: Bool
    public let code: String
    public let filename: String?
    public let name: String?
}

public final class DjmodMarketClient {

    public var baseURL: URL
    private let session: URLSession

    public init(baseURL: URL = URL(string: "https://plugin.336318.xyz")!, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    /// 全量源目录（{ok,total,items:[{code,name}]}）。
    public func catalog() async throws -> [(code: String, name: String)] {
        let (data, _) = try await session.data(from: baseURL.appendingPathComponent("api/plugin/catalog"))
        struct Resp: Decodable { let ok: Bool; let total: Int; let items: [Item] }
        struct Item: Decodable { let code: String; let name: String }
        let resp = try JSONDecoder().decode(Resp.self, from: data)
        return resp.items.map { ($0.code, $0.name) }
    }

    public func info(code: String) async throws -> DjmodMarketInfo {
        let (data, _) = try await session.data(from: baseURL.appendingPathComponent("api/plugin/info/\(code)"))
        return try JSONDecoder().decode(DjmodMarketInfo.self, from: data)
    }

    public func codeData(code: String) async throws -> Data {
        let (data, _) = try await session.data(from: baseURL.appendingPathComponent("api/plugin/code/\(code)"))
        return data
    }

    /// 一步：拉取并解密某个源。
    public func fetchAndDecode(code: String, using decoder: DjmodDecoder) async throws -> DjmodPlugin {
        let data = try await codeData(code: code)
        return try decoder.decode(data, fallbackName: code)
    }
}

private extension Data {
    init?(hexString: String) {
        let chars = Array(hexString.lowercased())
        guard chars.count % 2 == 0, !chars.isEmpty else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let hi = chars[i].hexValue, let lo = chars[i + 1].hexValue else { return nil }
            bytes.append(hi << 4 | lo)
            i += 2
        }
        self.init(bytes)
    }
}

private extension Character {
    var hexValue: UInt8? {
        guard let v = unicodeScalars.first?.value else { return nil }
        switch v {
        case 0x30...0x39: return UInt8(v - 0x30)
        case 0x61...0x66: return UInt8(v - 0x61 + 10)
        default: return nil
        }
    }
}
