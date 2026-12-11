//
//  ShaderCatalog.swift
//  画质增强着色器目录（还原自 B 的 video_enhancement 资产体系【观察】）。
//
//  B 打包了 mpv 社区预缩放着色器（Anime4K / FSRCNNX / RAVU），manifest.json
//  记录上游来源、license 与 sha256。A 的 MPVKit 播放内核直接支持
//  glsl hook（--glsl-shaders / user-data 钩子），宿主把选中 shader 的
//  bundle URL 传给 MPVKit 即可启用。
//
//  资产随 BShadow 包内置（Bundle.module），关闭开关 = 无任何着色器注入。
//

import Foundation

public struct BShadowShader: Identifiable, Equatable {
    public let id: String        // 文件名，如 "Anime4K_Restore_CNN_S_scaled.glsl"
    public let source: String    // 上游 URL
    public let license: String
    public let bytes: Int
    public let sha256: String
    public let note: String?
}

public enum ShaderCatalog {

    /// manifest.json 模型（与 B 资产中的 manifest 结构一致【观察】）
    private struct Manifest: Decodable {
        struct Entry: Decodable {
            let sha256: String
            let bytes: Int
            let source: String
            let license: String
            let note: String?
        }
        let version: Int
        let shaders: [String: Entry]
    }

    /// 全部内置着色器（顺序即默认展示顺序：恢复 → 超分 → 预缩放）。
    public static func allShaders() -> [BShadowShader] {
        guard let manifest = loadManifest() else { return [] }
        let order = [
            "Anime4K_Restore_CNN_S_scaled.glsl",
            "Anime4K_Upscale_Denoise_CNN_x2_S.glsl",
            "FSRCNNX_x2_8-0-4-1.glsl",
            "ravu-lite-ar-r2.hook",
            "ravu-r2-rgb.hook"
        ]
        return order.compactMap { name in
            guard let e = manifest.shaders[name] else { return nil }
            return BShadowShader(id: name, source: e.source, license: e.license,
                                 bytes: e.bytes, sha256: e.sha256, note: e.note)
        }
    }

    /// 某着色器在包内 bundle 的实际文件 URL（宿主直接喂给 MPVKit）。
    public static func shaderURL(_ id: String) -> URL? {
        Bundle.module.url(forResource: id, withExtension: nil, subdirectory: nil)
            ?? Bundle.module.url(forResource: (id as NSString).deletingPathExtension,
                                 withExtension: (id as NSString).pathExtension)
    }

    /// 完整性校验：对着 manifest 的 sha256 验证资产未被改动。
    public static func verifyAll() -> [(id: String, ok: Bool)] {
        allShaders().map { shader in
            guard let url = shaderURL(shader.id), let data = try? Data(contentsOf: url) else {
                return (shader.id, false)
            }
            let digest = SHA256Hex.hash(data: data)
            return (shader.id, digest.lowercased() == shader.sha256.lowercased())
        }
    }

    private static func loadManifest() -> Manifest? {
        guard let url = shaderURL("manifest.json"), let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? JSONDecoder().decode(Manifest.self, from: data)
    }
}

/// 极简 SHA-256（CryptoKit）
import CryptoKit
enum SHA256Hex {
    static func hash(data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
