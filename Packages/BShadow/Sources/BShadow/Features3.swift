//
//  Features3.swift
//  小智语音 + 下载管线 —— 两个影子功能。
//

import Foundation

// MARK: - 小智语音

public final class XiaozhiFeature: BShadowFeature {

    public let id = "xiaozhi"
    public let displayName = "小智 AI 语音助手"
    public let subtitle: String? = "OTA + WebSocket 协议；Opus 编解码由宿主注入"

    public private(set) var isInstalled = false
    public private(set) var client: XiaozhiClient?

    /// OTA 端点（B 默认 tenclass 官方，可换自部署）。
    public var otaURL: URL

    public init(otaURL: URL = URL(string: "https://api.tenclass.net/xiaozhi/ota/")!) {
        self.otaURL = otaURL
    }

    public func setEnabled(_ enabled: Bool, host: BShadowHost) {
        if enabled {
            client = XiaozhiClient(otaURL: otaURL)
            isInstalled = true
            host.log("[BShadow] xiaozhi installed (protocol layer, codec pending host injection)")
        } else {
            client?.disconnect()
            client = nil
            isInstalled = false
            host.log("[BShadow] xiaozhi uninstalled")
        }
    }
}

// MARK: - 下载管线（还原 B 的 app_downloads 家族【观察】）

public enum DownloadItemState: String, Codable {
    case queued, downloading, paused, completed, failed, cancelled
}

public struct DownloadProgress: Codable, Equatable {
    public var bytesWritten: Int64
    public var totalBytes: Int64
    public var speedBps: Double

    public var fraction: Double {
        totalBytes > 0 ? min(1, Double(bytesWritten) / Double(totalBytes)) : 0
    }
}

/// 单个下载任务。
public final class DownloadItem: Identifiable {
    public let id: UUID = UUID()
    public let title: String
    public let url: URL
    /// 宿主提供的保存位置（影子模块不猜目录）。
    public let destinationURL: URL
    public private(set) var state: DownloadItemState = .queued
    public private(set) var progress = DownloadProgress(bytesWritten: 0, totalBytes: 0, speedBps: 0)

    var task: URLSessionDownloadTask?
    var resumeData: Data?
    var lastBytes: Int64 = 0
    var lastAt = Date()

    init(title: String, url: URL, destinationURL: URL) {
        self.title = title
        self.url = url
        self.destinationURL = destinationURL
    }

    func update(_ p: DownloadProgress) { progress = p }
    func setState(_ s: DownloadItemState) { state = s }
}

/// 下载管理句柄：后台 URLSession 下行下载，进度/暂停/恢复/取消。
/// HLS 合段下载与 bvc2 转码（B 的 app_download_bvc2/app_download_hls）属宿主
/// 媒体管线范畴，影子层先提供通用文件下载骨架。
public final class DownloadsHandle: NSObject {

    private let config: URLSessionConfiguration
    private var session: URLSession!
    public private(set) var items: [DownloadItem] = []

    public var onProgress: ((UUID, DownloadProgress) -> Void)?
    public var onStateChange: ((UUID, DownloadItemState) -> Void)?

    /// 影子模块专用下载目录（Application Support/BShadow/Downloads）。
    public let rootDirectory: URL

    private let queue = DispatchQueue(label: "bshadow.downloads")

    public init(rootDirectory: URL? = nil) {
        if let rootDirectory {
            self.rootDirectory = rootDirectory
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.rootDirectory = base.appendingPathComponent("BShadow/Downloads", isDirectory: true)
        }
        config = URLSessionConfiguration.background(withIdentifier: "bshadow.downloads.\(UUID().uuidString)")
        config.isDiscretionary = false
        config.waitsForConnectivity = true
        super.init()
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        try? FileManager.default.createDirectory(at: self.rootDirectory, withIntermediateDirectories: true)
    }

    // MARK: 任务管理

    @discardableResult
    public func enqueue(title: String, url: URL, filename: String? = nil) -> DownloadItem {
        let name = filename ?? url.lastPathComponent
        let item = DownloadItem(title: title, url: url, destinationURL: rootDirectory.appendingPathComponent(name))
        queue.async { self.items.append(item) }
        resume(item)
        return item
    }

    public func resume(_ item: DownloadItem) {
        item.setState(.downloading)
        let task: URLSessionDownloadTask
        if let rd = item.resumeData {
            task = session.downloadTask(withResumeData: rd)
            item.resumeData = nil
        } else {
            task = session.downloadTask(with: item.url)
        }
        item.task = task
        task.taskDescription = item.id.uuidString
        task.resume()
        notifyState(item)
    }

    public func pause(_ item: DownloadItem) {
        item.task?.cancel(byProducingResumeData: { [weak item] data in
            item?.resumeData = data
            item?.setState(.paused)
        })
    }

    public func cancel(_ item: DownloadItem) {
        item.task?.cancel()
        item.setState(.cancelled)
        notifyState(item)
    }

    public func item(_ id: UUID) -> DownloadItem? {
        queue.sync { items.first { $0.id == id } }
    }

    private func notifyState(_ item: DownloadItem) {
        let cb = onStateChange
        let id = item.id
        let st = item.state
        DispatchQueue.main.async { cb?(id, st) }
    }
}

extension DownloadsHandle: URLSessionDownloadDelegate {

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                           didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                           totalBytesExpectedToWrite: Int64) {
        guard let uuid = downloadTask.taskDescription.flatMap(UUID.init(uuidString:)),
              let item = item(uuid) else { return }
        let now = Date()
        let dt = max(0.2, now.timeIntervalSince(item.lastAt))
        let speed = Double(totalBytesWritten - item.lastBytes) / dt
        item.lastBytes = totalBytesWritten
        item.lastAt = now
        let p = DownloadProgress(bytesWritten: totalBytesWritten,
                                 totalBytes: totalBytesExpectedToWrite,
                                 speedBps: speed)
        item.update(p)
        let cb = onProgress
        DispatchQueue.main.async { cb?(uuid, p) }
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                           didFinishDownloadingTo location: URL) {
        guard let uuid = downloadTask.taskDescription.flatMap(UUID.init(uuidString:)),
              let item = item(uuid) else { return }
        do {
            if FileManager.default.fileExists(atPath: item.destinationURL.path) {
                try FileManager.default.removeItem(at: item.destinationURL)
            }
            try FileManager.default.moveItem(at: location, to: item.destinationURL)
            item.setState(.completed)
        } catch {
            item.setState(.failed)
        }
        notifyState(item)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let uuid = task.taskDescription.flatMap(UUID.init(uuidString:)),
              let item = item(uuid), error != nil else { return }
        // 暂停取消不视为失败（resumeData 已保存）。
        if item.state != .paused && item.state != .cancelled {
            item.setState(.failed)
            notifyState(item)
        }
    }
}

public final class DownloadsFeature: BShadowFeature {

    public let id = "downloads"
    public let displayName = "下载管理"
    public let subtitle: String? = "后台下载队列（暂停/恢复/进度）；HLS 合段与转码由宿主管线扩展"

    public private(set) var isInstalled = false
    public private(set) var handle: DownloadsHandle?

    public init() {}

    public func setEnabled(_ enabled: Bool, host: BShadowHost) {
        if enabled {
            handle = DownloadsHandle()
            isInstalled = true
            host.log("[BShadow] downloads installed → \(handle!.rootDirectory.path)")
        } else {
            // 卸载：停止全部活动任务，保留已下载文件。
            handle?.items.forEach { h in h.state == .downloading ? handle?.pause(h) : nil }
            handle = nil
            isInstalled = false
            host.log("[BShadow] downloads uninstalled")
        }
    }
}
