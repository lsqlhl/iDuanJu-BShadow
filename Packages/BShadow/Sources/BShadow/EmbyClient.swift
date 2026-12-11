//
//  EmbyClient.swift
//  标准 Emby REST 客户端（还原 B 的 embyProvider 能力集【观察】）。
//
//  端点全部为 Emby 公开 API：
//    POST /Users/AuthenticateByName
//    GET  /Users/{uid}/Items?searchTerm=...
//    GET  /Users/{uid}/Items?ParentId=...（分类浏览）
//    GET  /Users/{uid}/Items/Latest
//    GET  /Users/{uid}/Items/{itemId}
//    POST /Items/{itemId}/PlaybackInfo
//    POST /Sessions/Playing（Started / Stopped）
//    POST /Sessions/Playing/Progress
//    GET  /Videos/{itemId}/{sourceId}/Subtitles/{index}/Stream.{srt|vtt}
//    GET  /Videos/{itemId}/stream?static=true（直链）
//

import Foundation

public final class EmbyClient {

    public private(set) var server: EmbyServer
    private let session: URLSession

    public init(server: EmbyServer, session: URLSession = .shared) {
        self.server = server
        self.session = session
    }

    // MARK: - 基础

    private func url(_ path: String, query: [URLQueryItem] = []) throws -> URL {
        guard var comps = URLComponents(string: server.baseURL) else { throw EmbyError.badURL }
        comps.path = (comps.path as NSString).appendingPathComponent(path)
        if !query.isEmpty {
            var q = comps.queryItems ?? []
            q.append(contentsOf: query)
            comps.queryItems = q
        }
        guard let url = comps.url else { throw EmbyError.badURL }
        return url
    }

    private func request(_ path: String, query: [URLQueryItem] = [], method: String = "GET") throws -> URLRequest {
        var req = URLRequest(url: try url(path, query: query), timeoutInterval: 25)
        req.httpMethod = method
        req.setValue("STV-BShadow/1.0", forHTTPHeaderField: "User-Agent")
        if let token = server.token {
            req.setValue(token, forHTTPHeaderField: "X-Emby-Token")
        }
        return req
    }

    private func send<T: Decodable>(_ req: URLRequest) async throws -> T {
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw EmbyError.http(http.statusCode)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw EmbyError.decoding(String(describing: error))
        }
    }

    private func authorized() throws {
        guard server.token != nil, server.userId != nil else { throw EmbyError.notAuthenticated }
    }

    // MARK: - 认证

    /// 用户名密码登录；成功后回写 token/userId 到传入的 server 存储（宿主保存）。
    @discardableResult
    public func authenticate() async throws -> EmbyAuthResponse {
        var req = try request("Users/AuthenticateByName", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(EmbyAuthRequest(username: server.username, password: server.password))
        let resp: EmbyAuthResponse = try await send(req)
        server.token = resp.AccessToken
        server.userId = resp.User.Id
        return resp
    }

    // MARK: - 浏览 / 搜索（embyProvider: Search / Categories / CatalogPage）

    /// 关键词搜索。
    public func search(_ term: String, limit: Int = 30) async throws -> [EmbyItem] {
        try authorized()
        let uid = server.userId!
        let q = [URLQueryItem(name: "searchTerm", value: term),
                 URLQueryItem(name: "Recursive", value: "true"),
                 URLQueryItem(name: "IncludeItemTypes", value: "Series,Movie"),
                 URLQueryItem(name: "Limit", value: String(limit))]
        let resp: EmbyItemsResponse = try await send(try request("Users/\(uid)/Items", query: q))
        return resp.Items
    }

    /// 分类浏览（ParentId 为服务器返回的分类夹 Id）。
    public func browse(parentId: String, startIndex: Int = 0, limit: Int = 50, sortBy: String = "SortName") async throws -> [EmbyItem] {
        try authorized()
        let uid = server.userId!
        let q = [URLQueryItem(name: "ParentId", value: parentId),
                 URLQueryItem(name: "SortBy", value: sortBy),
                 URLQueryItem(name: "SortOrder", value: "Ascending"),
                 URLQueryItem(name: "StartIndex", value: String(startIndex)),
                 URLQueryItem(name: "Limit", value: String(limit))]
        let resp: EmbyItemsResponse = try await send(try request("Users/\(uid)/Items", query: q))
        return resp.Items
    }

    /// 服务器顶层分类夹（embyProvider: Categories）。
    public func categories() async throws -> [EmbyItem] {
        try authorized()
        let uid = server.userId!
        let q = [URLQueryItem(name: "IncludeItemTypes", value: "CollectionFolder,Folder")]
        let resp: EmbyItemsResponse = try await send(try request("Users/\(uid)/Views", query: q))
        return resp.Items
    }

    /// 继续观看（embyProvider: ResumeInfo 对应能力）。
    public func resumeItems(limit: Int = 12) async throws -> [EmbyItem] {
        try authorized()
        let uid = server.userId!
        let q = [URLQueryItem(name: "Recursive", value: "true"),
                 URLQueryItem(name: "SortBy", value: "DatePlayed"),
                 URLQueryItem(name: "Limit", value: String(limit))]
        let resp: EmbyItemsResponse = try await send(try request("Users/\(uid)/Items/Resume", query: q))
        return resp.Items
    }

    /// 条目详情（embyProvider: Detail / fetchItemDetail）。
    public func item(_ itemId: String) async throws -> EmbyItem {
        try authorized()
        let uid = server.userId!
        let resp: EmbyItemsResponse = try await send(try request("Users/\(uid)/Items/\(itemId)"))
        guard let it = resp.Items.first else { throw EmbyError.decoding("item not found") }
        return it
    }

    // MARK: - 播放解析（embyProvider: ResolveMedia / buildStreamURL）

    /// 播放会话信息（拿到可播的 MediaSource）。
    public func playbackInfo(itemId: String) async throws -> EmbyPlaybackInfoResponse {
        try authorized()
        let uid = server.userId!
        var req = try request("Items/\(itemId)/PlaybackInfo",
                              query: [URLQueryItem(name: "UserId", value: uid)],
                              method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("{}".utf8)
        return try await send(req)
    }

    /// 直链（直连播放；字幕/进度能力不受影响）。
    public func streamURL(itemId: String) throws -> URL {
        try authorized()
        return try url("Videos/\(itemId)/stream", query: [
            URLQueryItem(name: "static", value: "true"),
            URLQueryItem(name: "DeviceId", value: "STV-BShadow")
        ])
    }

    // MARK: - 进度上报（embyProvider: ReportProgress）

    public func reportStart(itemId: String) async throws {
        try authorized()
        var req = try request("Sessions/Playing", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(["ItemId": itemId])
        _ = try? await session.data(for: req)
    }

    public func reportProgress(itemId: String, positionSeconds: Double, isPaused: Bool) async throws {
        try authorized()
        var req = try request("Sessions/Playing/Progress", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(EmbyProgressRequest(itemId: itemId, positionSeconds: positionSeconds, isPaused: isPaused))
        _ = try? await session.data(for: req)
    }

    public func reportStop(itemId: String, positionSeconds: Double) async throws {
        try authorized()
        var req = try request("Sessions/Playing/Stopped", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(EmbyProgressRequest(itemId: itemId, positionSeconds: positionSeconds, isPaused: false))
        _ = try? await session.data(for: req)
    }

    // MARK: - 字幕（embyProvider: Subtitles）

    /// 外部字幕直链（宿主下载后按 A 现有 ExternalSubtitles 流程挂载）。
    public func subtitleURL(itemId: String, mediaSourceId: String, streamIndex: Int, format: String = "vtt") throws -> URL {
        try authorized()
        return try url("Videos/\(itemId)/\(mediaSourceId)/Subtitles/\(streamIndex)/Stream.\(format)")
    }

    // MARK: - 海报

    public func imageURL(for item: EmbyItem) -> URL? {
        guard let path = item.posterURLPath else { return nil }
        var comps = URLComponents(string: server.baseURL)
        comps?.path = path
        return comps?.url
    }
}
