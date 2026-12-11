//
//  EmbyModels.swift
//  Emby 服务器数据模型（标准 Emby REST API，无自研协议）。
//
//  能力集对齐 B 的 embyProvider【观察】：
//  Search / Categories / CatalogPage / Detail / ResolveMedia /
//  ReportProgress / Subtitles / ServerHistory / Enrichment。
//

import Foundation

// MARK: - 服务器配置

public struct EmbyServer: Codable, Identifiable, Equatable {
    public var id: String              // 稳定 uuid
    public var name: String            // 展示名
    public var baseURL: String         // 如 https://emby.example.com
    public var username: String
    /// 仅保存在本机 UserDefaults 的 bshadow 命名空间，绝不离开影子模块。
    public var password: String
    public var token: String?
    public var userId: String?
    public var addedAt: Date

    public init(id: String = UUID().uuidString, name: String, baseURL: String,
                username: String, password: String,
                token: String? = nil, userId: String? = nil, addedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.username = username
        self.password = password
        self.token = token
        self.userId = userId
        self.addedAt = addedAt
    }
}

// MARK: - 认证

public struct EmbyAuthRequest: Encodable {
    public let Username: String
    public let Pw: String
    public init(username: String, password: String) {
        self.Username = username
        self.Pw = password
    }
}

public struct EmbyAuthResponse: Decodable {
    public let AccessToken: String
    public let User: EmbyUser
}

public struct EmbyUser: Decodable {
    public let Id: String
    public let Name: String
}

// MARK: - Items

public struct EmbyItemsResponse: Decodable {
    public let TotalRecordCount: Int
    public let Items: [EmbyItem]
}

public struct EmbyItem: Decodable, Identifiable {
    public let Id: String
    public let Name: String
    /// Emby 返回字段名 "Type"（Series/Season/Episode/Movie/Folder/CollectionFolder）。
    public let itemType: String
    public let ServerId: String?
    public let SeriesName: String?
    public let ProductionYear: Int?
    public let Overview: String?
    public let ChildCount: Int?
    public let UserData: EmbyUserData?
    public let ImageTags: [String: String]?
    public let MediaSources: [EmbyMediaSource]?

    public var id: String { Id }

    enum CodingKeys: String, CodingKey {
        case Id, Name, ServerId, SeriesName, ProductionYear, Overview, ChildCount, UserData, ImageTags, MediaSources
        case itemType = "Type"
    }

    public var posterURLPath: String? {
        guard let tag = ImageTags?["Primary"] else { return nil }
        return "/Items/\(Id)/Images/Primary?tag=\(tag)&maxWidth=400"
    }
}

public struct EmbyUserData: Decodable {
    public let PlaybackPositionTicks: Int64?
    public let PlayedPercentage: Double?
    public let Played: Bool?
}

public struct EmbyMediaSource: Decodable {
    public let Id: String
    public let Path: String?
    public let Container: String?
    public let MediaStreams: [EmbyMediaStream]?
}

public struct EmbyMediaStream: Decodable {
    public let Index: Int
    /// Emby 返回字段名 "Type"（Video/Audio/Subtitle）。
    public let streamType: String
    public let Language: String?
    public let DisplayTitle: String?
    public let IsExternal: Bool?
    public let Codec: String?

    enum CodingKeys: String, CodingKey {
        case Index, Language, DisplayTitle, IsExternal, Codec
        case streamType = "Type"
    }
}

// MARK: - 播放

public struct EmbyPlaybackInfoResponse: Decodable {
    public let MediaSources: [EmbyMediaSource]?
}

/// 进度上报体。Emby tick = 100ns，即 1 秒 = 10,000,000 ticks。
public struct EmbyProgressRequest: Codable {
    public let ItemId: String
    public let PositionTicks: Int64
    public let IsPaused: Bool
    public init(itemId: String, positionSeconds: Double, isPaused: Bool) {
        self.ItemId = itemId
        self.PositionTicks = Int64(positionSeconds * 10_000_000)
        self.IsPaused = isPaused
    }
}

// MARK: - 错误

public enum EmbyError: LocalizedError {
    case badURL
    case notAuthenticated
    case http(Int)
    case decoding(String)

    public var errorDescription: String? {
        switch self {
        case .badURL: return "Emby 服务器地址无效"
        case .notAuthenticated: return "Emby 未登录或会话过期"
        case .http(let code): return "Emby 服务器返回 HTTP \(code)"
        case .decoding(let d): return "Emby 数据解析失败: \(d)"
        }
    }
}
