//
//  DandanClient.swift
//  dandanplay 兼容弹幕服务客户端。
//
//  还原自 B（短剧之家）：B 允许配置自定义弹幕服务地址
//  （键名 danmaku_api_base_url / danmaku_api_enabled【观察】），
//  默认 https://danmu.336318.xyz，协议为 dandanplay 开放 API。
//
//  A 侧接法（宿主自行实现）：match/search → 选 episodeId → comments →
//  转换为 STV 现有 DanmakuFile 模型，渲染复用 A 已有弹幕管线。
//

import Foundation

public final class DandanClient {

    /// 服务基地址，默认 B 同款；可换成任意 dandanplay 兼容服务。
    public var baseURL: URL

    /// dandanplay 官方 API 需要 AppId/Secret 头；自建兼容服务通常留空即可。
    public var appId: String?
    public var appSecret: String?

    private let session: URLSession

    public init(baseURL: URL = URL(string: "https://danmu.336318.xyz")!,
                session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    // MARK: - 请求

    private func request(path: String, query: [URLQueryItem] = []) throws -> URLRequest {
        var comps = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        if !query.isEmpty { comps?.queryItems = query }
        guard let url = comps?.url else { throw DandanError.badURL }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        // 自定义 UA：标识来源宿主与影子模块，与 A 本体网络栈完全隔离。
        req.setValue("STV-BShadow/1.0 (dandanplay-compat)", forHTTPHeaderField: "User-Agent")
        if let appId, let appSecret {
            req.setValue(appId, forHTTPHeaderField: "X-AppId")
            req.setValue(appSecret, forHTTPHeaderField: "X-Secret")
        }
        return req
    }

    private func send<T: Decodable>(_ req: URLRequest) async throws -> T {
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw DandanError.http(http.statusCode)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw DandanError.decoding(String(describing: error))
        }
    }

    private func sendJSON<Body: Encodable, T: Decodable>(_ req: URLRequest, body: Body) async throws -> T {
        var req = req
        req.httpMethod = "POST"
        req.httpBody = try JSONEncoder().encode(body)
        return try await send(req)
    }

    // MARK: - API

    /// 文件名匹配弹幕集。
    public func match(_ request: DandanMatchRequest) async throws -> DandanMatchResponse {
        let req = try request(path: "api/v2/match")
        return try await sendJSON(req, body: request)
    }

    /// 按番剧名 + 集名搜索（B 实际使用的路径）。
    public func searchEpisodes(_ request: DandanSearchRequest) async throws -> DandanSearchResponse {
        let req = try request(path: "api/v2/search/episodes")
        return try await sendJSON(req, body: request)
    }

    /// 拉取弹幕（withRelated=true 会合并同内容的关联集）。
    public func comments(episodeId: Int, withRelated: Bool = true, chConvert: Int? = nil) async throws -> DandanCommentsResponse {
        var query = [URLQueryItem(name: "withRelated", value: withRelated ? "true" : "false")]
        if let chConvert { query.append(URLQueryItem(name: "chConvert", value: String(chConvert))) }
        let req = try request(path: "api/v2/comment/\(episodeId)", query: query)
        return try await send(req)
    }

    /// 一步到位：由剧名 + 集名 → 最佳弹幕集 → 弹幕列表。
    /// 匹配失败时返回空数组而非抛错（保持宿主播放流程零干扰）。
    public func fetchBestComments(anime: String, episode: String?) async throws -> [DandanComment] {
        let search = try await searchEpisodes(DandanSearchRequest(anime: anime, episode: episode))
        guard let anime0 = search.animes.first else { return [] }
        let ep: DandanSearchResponse.SearchResult.Episode?
        if let episode, let hit = anime0.episodes.first(where: {
            $0.episodeTitle.contains(episode) || episode.contains($0.episodeTitle)
        }) {
            ep = hit
        } else {
            ep = anime0.episodes.first
        }
        guard let target = ep else { return [] }
        let comments = try await comments(episodeId: target.episodeId)
        return comments.comments
    }
}

// MARK: - 转换辅助

/// 弹幕规范化：排序、去重、时间归一。
public enum DandanNormalizer {
    public static func normalized(_ comments: [DandanComment]) -> [DandanComment] {
        var seen = Set<String>()
        var out: [DandanComment] = []
        for c in comments.sorted(by: { $0.timeSeconds < $1.timeSeconds }) {
            let key = "\(Int(c.timeSeconds * 10))|\(c.m)"
            if seen.insert(key).inserted { out.append(c) }
        }
        return out
    }
}
