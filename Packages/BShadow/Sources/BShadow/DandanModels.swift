//
//  DandanModels.swift
//  dandanplay（弹弹play）开放 API 数据模型。
//
//  协议来源：
//  - 从 B（短剧之家）二进制还原的端点【观察】：
//      POST /api/v2/match
//      POST /api/v2/search/episodes
//      GET  /api/v2/comment/{episodeId}?withRelated=true
//      GET  /api/v2/bangumi/{animeId}
//  - 字段语义以 dandanplay 开放 API 社区约定为准。
//

import Foundation

// MARK: - Match

/// POST /api/v2/match 请求体
public struct DandanMatchRequest: Encodable {
    /// 文件名（含扩展名效果更好），如 "某某短剧.EP01.2024.1080p.mp4"
    public var fileName: String
    /// 文件哈希（可选，dandanplay 支持 16MB 头部哈希）
    public var fileHash: String?
    /// 文件大小（字节，可选）
    public var fileSize: Int64?
    /// 匹配模式："0" 全部候选 / "1" 只返回最匹配【观察：B 有 buildMatchFileName 与 matchMode 痕迹】
    public var matchMode: String?

    public init(fileName: String, fileHash: String? = nil, fileSize: Int64? = nil, matchMode: String? = nil) {
        self.fileName = fileName
        self.fileHash = fileHash
        self.fileSize = fileSize
        self.matchMode = matchMode
    }
}

public struct DandanMatchResponse: Decodable {
    public struct MatchedEpisode: Decodable {
        public let episodeId: Int
        public let animeTitle: String
        public let episodeTitle: String?
        public let type: String?
        public let typeDescription: String?
    }
    public let isMatched: Bool
    public let matchStrategy: String?
    public let matches: [MatchedEpisode]?
}

// MARK: - Search episodes

/// POST /api/v2/search/episodes 请求体
public struct DandanSearchRequest: Encodable {
    public let anime: String
    public let episode: String?
    /// 如 "2024-01-01"
    public let releaseDate: String?

    public init(anime: String, episode: String? = nil, releaseDate: String? = nil) {
        self.anime = anime
        self.episode = episode
        self.releaseDate = releaseDate
    }
}

public struct DandanSearchResponse: Decodable {
    public struct SearchResult: Decodable {
        public struct Episode: Decodable {
            public let episodeId: Int
            public let episodeTitle: String
        }
        public let animeId: Int
        public let animeTitle: String
        public let type: String?
        public let typeDescription: String?
        public let episodes: [Episode]
    }
    public let hasMore: Bool
    public let animes: [SearchResult]
}

// MARK: - Comments

public struct DandanCommentsResponse: Decodable {
    public let count: Int
    /// 弹幕原文，p 字段格式："time,mode,color,uid"
    /// time: 秒（浮点）；mode: 0=滚动 1=底部 2=顶部（dandanplay 约定）
    /// color: ARGB 十进制整数
    public let comments: [DandanComment]
}

/// 单条弹幕（保留 p 原文 + 解析视图，宿主按需取用）
public struct DandanComment: Decodable {
    public let cid: Int64
    public let p: String
    public let m: String

    public var timeSeconds: Double {
        Double(p.split(separator: ",").first ?? "0") ?? 0
    }
    public var mode: Int {
        Int(p.split(separator: ",").dropFirst().first ?? "0") ?? 0
    }
    public var color: Int {
        Int(p.split(separator: ",").dropFirst(2).first ?? "16777215") ?? 16777215
    }
}

// MARK: - 错误

public enum DandanError: LocalizedError {
    case badURL
    case http(Int)
    case decoding(String)

    public var errorDescription: String? {
        switch self {
        case .badURL: return "弹幕服务地址无效"
        case .http(let code): return "弹幕服务返回 HTTP \(code)"
        case .decoding(let detail): return "弹幕数据解析失败: \(detail)"
        }
    }
}
