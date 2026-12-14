//
//  DjmodVideoProvider.swift
//  djmod 插件 → SiteProvider 适配：让 B 生态片源与 idj1 插件/CMS 站点平级接入
//  A 的聚合搜索、分类浏览、详情、播放全链路。
//
//  映射策略：djmod 五标准函数（categories/catalogPage/search/detail/resolveMedia）
//  → SiteProvider（list/search/detail/resolve）。字段解析宽容（title/name、
//  cover/poster、remarks/subtitle 双命名兼容），结构不符时降级为空而不是崩溃。
//  安全：流地址沿用 JSVideoProvider 同款公网 HTTPS 校验（NetGuard/非 IP/443 端口）。
//

import Foundation

struct DjmodVideoProvider: SiteProvider {
    let source: DramaSource
    var code: String { source.djmodCode ?? "" }

    private func instance() throws -> DjmodInstance {
        try DjmodRuntime.shared.instance(for: code)
    }

    private func call(_ fn: String, _ arg: [String: Any], timeout: Double = 15) async throws -> Any {
        try await instance().call(fn, arg, timeout: timeout)
    }

    // MARK: - categories

    static let homeID = "__home"

    var categories: [SiteCategory] {
        let cached = DjmodRuntime.cachedCategories(code)
        if cached.isEmpty {
            return [SiteCategory(id: Self.homeID, title: "推荐", path: Self.homeID)]
        }
        return [SiteCategory(id: Self.homeID, title: "推荐", path: Self.homeID)] +
            cached.map { SiteCategory(id: $0.id, title: $0.name, path: $0.id) }
    }

    // MARK: - 条目映射（宽容字段解析）

    private func series(_ o: [String: Any]) -> HGSeries? {
        let id = PluginOut.s(o["id"] ?? o["seriesId"] ?? o["bookId"], max: 500)
        let title = PluginOut.s(o["title"] ?? o["name"], max: 200)
        guard !id.isEmpty, !title.isEmpty else { return nil }
        let tags = PluginOut.strings(o["tags"]) + PluginOut.strings(o["badges"])
        guard !ContentFilter.isBlocked([title] + tags) else { return nil }
        let cover = PluginOut.s(o["cover"] ?? o["poster"] ?? o["pic"], max: 2000)
        let epCount = (o["episodeCount"] ?? o["totalEpisode"]) as? NSNumber
        return HGSeries(source: source, seriesId: id, title: title, cover: cover, rank: (o["rank"] as? NSNumber)?.intValue,
                        subtitle: PluginOut.s(o["remarks"] ?? o["subtitle"], max: 40).nilIfEmpty,
                        author: PluginOut.s(o["author"], max: 80).nilIfEmpty,
                        actors: PluginOut.strings(o["actors"]),
                        episodeCount: epCount?.intValue ?? 0,
                        playCount: (o["playCount"] as? NSNumber)?.intValue ?? 0,
                        followCount: (o["followCount"] as? NSNumber)?.intValue ?? 0,
                        orientation: nil, isNew: (o["isNew"] as? Bool) ?? false, tags: tags)
    }

    private func page(_ v: Any, _ p: Int) -> HGPage {
        let o = v as? [String: Any] ?? [:]
        let rawItems = (o["items"] ?? o["list"] ?? o["data"]) as? [[String: Any]] ?? []
        let items = PluginOut.unique(rawItems.prefix(500).compactMap(series)) { $0.id }
        return HGPage(items: items,
                      hasMore: (o["hasMore"] as? Bool ?? (!items.isEmpty && rawItems.count >= 20)),
                      nextOffset: (o["nextOffset"] as? NSNumber)?.intValue ?? (p + 1),
                      nextCursor: nil, sessionId: nil)
    }

    // MARK: - SiteProvider

    func list(_ c: SiteCategory, page p: Int) async throws -> HGPage {
        if c.id == Self.homeID || c.id.isEmpty {
            if p > 1 { return HGPage(items: [], hasMore: false) }
            // 首次进入：拉分类缓存，然后落到第一个分类
            let r = try await call("categories", [:])
            let cats: [(id: String, name: String)] = ((r as? [[String: Any]]) ?? []).compactMap { row in
                let id = PluginOut.s(row["id"], max: 200)
                let name = PluginOut.s(row["name"] ?? row["title"], max: 40)
                guard !id.isEmpty, !name.isEmpty else { return nil }
                return (id, name)
            }
            await MainActor.run { DjmodRuntime.cacheCategories(code, cats) }
            guard let first = cats.first else { return HGPage(items: [], hasMore: false) }
            return try await list(SiteCategory(id: first.id, title: first.name, path: first.id), page: 1)
        }
        return page(try await call("catalogPage", ["categoryId": c.id, "page": p]), p)
    }

    func search(_ q: String, page p: Int) async throws -> HGPage {
        page(try await call("search", ["keyword": q, "page": p]), p)
    }

    func detail(_ s: HGSeries) async throws -> HGSeriesDetail {
        let o = try await call("detail", ["id": s.seriesId]) as? [String: Any] ?? [:]
        let title = PluginOut.s(o["title"] ?? o["name"], max: 200).nonEmptyOr(s.title)
        let cover = PluginOut.s(o["cover"] ?? o["poster"] ?? o["pic"], max: 2000).nonEmptyOr(s.cover)
        // 剧集列表：多形态兼容（lines[].episodes / episodes / chapters / list）
        var eps: [HGEpisode] = []
        if let lines = o["lines"] as? [[String: Any]], let firstLine = lines.first,
           let list = firstLine["episodes"] as? [[String: Any]] {
            eps = Self.episodes(list, page: "线路1")
        } else if let list = (o["episodes"] ?? o["chapters"] ?? o["list"]) as? [[String: Any]] {
            eps = Self.episodes(list, page: "")
        } else if let total = (o["totalEpisode"] ?? o["episodeCount"]) as? NSNumber, total.intValue > 0 {
            // 只有集数：生成 1..N 的编号集
            eps = (1...min(total.intValue, 3000)).map { HGEpisode(ep: $0, vid: "\($0)", duration: 0, title: "第\($0)集", page: "") }
        }
        return HGSeriesDetail(
            source: source, seriesId: s.seriesId, title: title, cover: cover,
            desc: PluginOut.s(o["desc"] ?? o["description"] ?? o["intro"], max: 4000),
            author: PluginOut.s(o["author"] ?? o["director"], max: 80).nilIfEmpty,
            actors: PluginOut.strings(o["actors"]),
            onlineTime: 0,
            totalEps: max(eps.count, 0),
            episodes: eps,
            relatedSeries: [],
            cast: [],
            tags: PluginOut.strings(o["tags"]),
            favoriteCount: 0,
            episodeLabel: eps.count > 1 ? "共\(eps.count)集" : "短剧",
            lines: []
        )
    }

    private static func episodes(_ list: [[String: Any]], page: String) -> [HGEpisode] {
        list.prefix(3000).enumerated().compactMap { i, e in
            let vid = PluginOut.s(e["id"] ?? e["episodeId"], max: 2000)
            guard !vid.isEmpty else { return nil }
            return HGEpisode(ep: i + 1, vid: vid, duration: (e["duration"] as? NSNumber)?.intValue ?? 0,
                             title: PluginOut.s(e["name"] ?? e["title"], max: 80).nilIfEmpty ?? "第\(i + 1)集", page: page)
        }
    }

    func resolve(_ s: HGSeries, _ ep: HGEpisode) async throws -> HGResolvedVideo {
        let o = try await call("resolveMedia", ["id": s.seriesId, "episode": ep.vid, "episodeId": ep.vid]) as? [String: Any] ?? [:]
        var streams: [HGStream] = []
        let rawStreams: [[String: Any]] = (o["streams"] as? [[String: Any]]) ?? (o["urls"] as? [[String: Any]]) ?? []
        let candidates: [(url: String, name: String, headers: [String: String])] = rawStreams.compactMap { st in
            let u = PluginOut.s(st["url"], max: 4000)
            guard !u.isEmpty else { return nil }
            return (u, PluginOut.s(st["name"] ?? st["quality"], max: 40), PluginOut.headers(st["headers"]))
        }
        if candidates.isEmpty, let u = PluginOut.s(o["url"] ?? o["playUrl"], max: 4000).nilIfEmpty {
            candidates.append((u, "默认", PluginOut.headers(o["headers"])))
        }
        for (i, c) in candidates.prefix(12).enumerated() {
            guard let url = URL(string: c.url), let host = url.host, url.scheme == "https",
                  url.user == nil, url.password == nil, (url.port == nil || url.port == 443),
                  !NetGuard.isIPLiteral(host) else { continue }
            let blocked = await Task.detached { NetGuard.resolvesToBlocked(host) }.value
            if blocked { continue }
            let fmt = c.url.lowercased().contains(".m3u8") ? "hls" : "mp4"
            var h = c.headers
            if h["User-Agent"] == nil { h["User-Agent"] = PluginHostContext.defaultUA }
            streams.append(HGStream(streamId: "s\(i)", quality: c.name.nonEmptyOr(host), url: c.url, key: nil,
                                    kind: fmt == "hls" ? .hls : .mp4Clear, headers: h,
                                    format: fmt == "hls" ? "application/x-mpegURL" : "video/mp4", hlsManifest: nil))
        }
        guard let first = streams.first else {
            throw ProviderError.upstream("djmod 源没有返回可播放的公网 HTTPS 地址（\(code)）")
        }
        return HGResolvedVideo(vid: ep.vid, url: first.url, key: nil, duration: nil, expiresAt: nil, err: nil, streams: streams, danmaku: nil)
    }
}
