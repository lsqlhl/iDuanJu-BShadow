//
//  BShadowTests.swift
//  影子模块单测：开关隔离性、注册幂等、弹幕模型解码、着色器清单。
//

import XCTest
import CryptoKit
@testable import BShadow

final class BShadowTests: XCTestCase {

    /// host 必须由测试持有（Gate 持 weak 引用，临时实例会被释放）。
    private let host = TestHost()

    private func freshDefaults() -> UserDefaults {
        let name = "BShadowTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    func testMasterOffInstallsNothing() {
        let defaults = freshDefaults()
        let gate = BShadowGate(defaults: defaults)
        let danmaku = DanmakuSourceFeature()
        let enhance = EnhancementFeature()
        gate.register([danmaku, enhance], host: host)
        XCTAssertFalse(gate.isMasterEnabled)
        XCTAssertFalse(danmaku.isInstalled)
        XCTAssertFalse(enhance.isInstalled)
        XCTAssertNil(danmaku.handle)
    }

    func testSubToggleInstallUninstall() {
        let defaults = freshDefaults()
        let gate = BShadowGate(defaults: defaults)
        let danmaku = DanmakuSourceFeature()
        gate.register([danmaku], host: host)
        gate.isMasterEnabled = true
        gate.setEnabled(true, for: "danmakuSource")
        XCTAssertTrue(danmaku.isInstalled)
        XCTAssertNotNil(danmaku.handle)
        gate.setEnabled(false, for: "danmakuSource")
        XCTAssertFalse(danmaku.isInstalled)
        XCTAssertNil(danmaku.handle)
    }

    func testMasterOffKillsInstalledFeatures() {
        let defaults = freshDefaults()
        let gate = BShadowGate(defaults: defaults)
        let danmaku = DanmakuSourceFeature()
        gate.register([danmaku], host: host)
        gate.isMasterEnabled = true
        gate.setEnabled(true, for: "danmakuSource")
        XCTAssertTrue(danmaku.isInstalled)
        gate.isMasterEnabled = false
        XCTAssertFalse(danmaku.isInstalled, "总开关关闭必须整体卸载")
    }

    func testRegisterIsIdempotent() {
        let defaults = freshDefaults()
        let gate = BShadowGate(defaults: defaults)
        gate.register([DanmakuSourceFeature()], host: host)
        gate.register([DanmakuSourceFeature()], host: host)
        XCTAssertEqual(gate.features.count, 1)
    }

    func testDandanModelsDecoding() throws {
        let matchJSON = """
        {"isMatched":true,"matchStrategy":"FileNamePHash","matches":[{"episodeId":12345,"animeTitle":"测试短剧","episodeTitle":"第1集","type":"tvseries","typeDescription":"连载"}]}
        """
        let match = try JSONDecoder().decode(DandanMatchResponse.self, from: Data(matchJSON.utf8))
        XCTAssertTrue(match.isMatched)
        XCTAssertEqual(match.matches?.first?.episodeId, 12345)

        let commentsJSON = """
        {"count":2,"comments":[{"cid":1,"p":"12.5,0,16777215,abc","m":"你好"},{"cid":2,"p":"30.0,1,65280,def","m":"世界"}]}
        """
        let comments = try JSONDecoder().decode(DandanCommentsResponse.self, from: Data(commentsJSON.utf8))
        XCTAssertEqual(comments.comments.count, 2)
        XCTAssertEqual(comments.comments[0].timeSeconds, 12.5, accuracy: 0.01)
        XCTAssertEqual(comments.comments[0].mode, 0)
        XCTAssertEqual(comments.comments[1].color, 65280)
    }

    func testNormalizerDedupsAndSorts() {
        let raw = [
            DandanComment(cid: 1, p: "5.0,0,1,x", m: "b"),
            DandanComment(cid: 2, p: "1.0,0,1,x", m: "a"),
            DandanComment(cid: 3, p: "5.0,0,1,y", m: "b")
        ]
        let out = DandanNormalizer.normalized(raw)
        XCTAssertEqual(out.count, 2)
        XCTAssertEqual(out.first?.m, "a")
    }

    func testShaderCatalogLoadsBundledAssets() {
        let shaders = ShaderCatalog.allShaders()
        XCTAssertFalse(shaders.isEmpty, "内置着色器清单不得为空")
        let verified = ShaderCatalog.verifyAll()
        XCTAssertEqual(verified.filter { $0.ok }.count, verified.count, "全部内置着色器必须通过 SHA-256 校验")
    }

    func testEnhancementHandleSelection() {
        let defaults = freshDefaults()
        defaults.removeObject(forKey: "bshadow.enhancement.selected")
        let handle = EnhancementHandle(shaders: ShaderCatalog.allShaders())
        XCTAssertEqual(handle.selectedIDs.count, ShaderCatalog.allShaders().count, "默认全选")
        if let first = ShaderCatalog.allShaders().first {
            handle.selectedIDs = [first.id]
            XCTAssertEqual(handle.selectedIDs, [first.id])
            let value = handle.mpvShaderOptionValue()
            XCTAssertNotNil(value)
            XCTAssertTrue(value?.contains(first.id) ?? false)
        }
        handle.selectedIDs = ["不存在的着色器"]
        XCTAssertEqual(handle.selectedIDs.count, 0, "无效 id 必须被过滤")
        XCTAssertNil(handle.mpvShaderOptionValue())
    }

    // MARK: - Emby

    func testEmbyAuthDecoding() throws {
        let json = """
        {"AccessToken":"tok123","User":{"Id":"u1","Name":"jack"}}
        """
        let resp = try JSONDecoder().decode(EmbyAuthResponse.self, from: Data(json.utf8))
        XCTAssertEqual(resp.AccessToken, "tok123")
        XCTAssertEqual(resp.User.Id, "u1")
    }

    func testEmbyItemsDecoding() throws {
        let json = """
        {"TotalRecordCount":1,"Items":[{"Id":"i1","Name":"测试剧","Type":"Series","UserData":{"PlaybackPositionTicks":1230000000},"ImageTags":{"Primary":"tag1"}}]}
        """
        let resp = try JSONDecoder().decode(EmbyItemsResponse.self, from: Data(json.utf8))
        let item = try XCTUnwrap(resp.Items.first)
        XCTAssertEqual(item.itemType, "Series")
        XCTAssertEqual(item.posterURLPath, "/Items/i1/Images/Primary?tag=tag1&maxWidth=400")
    }

    func testEmbyProgressTicks() {
        let req = EmbyProgressRequest(itemId: "i1", positionSeconds: 61.5, isPaused: false)
        XCTAssertEqual(req.PositionTicks, 615_000_000)
    }

    // MARK: - 观看统计

    func testWatchStatsRecordAndAggregate() {
        let defaults = freshDefaults()
        let handle = WatchStatsHandle(defaults: defaults)
        let today = Date()
        handle.record(drama: "剧A", episode: "第1集", startedAt: today, seconds: 300)
        handle.record(drama: "剧B", episode: "第2集", startedAt: today, seconds: 900)
        let totals = handle.totals()
        XCTAssertEqual(totals.episodes, 2)
        XCTAssertEqual(totals.hours, 1200.0 / 3600.0, accuracy: 0.001)
        let daily = handle.dailySummaries()
        XCTAssertEqual(daily.count, 1)
        XCTAssertEqual(daily.first?.sessions, 2)
        handle.clear()
        XCTAssertTrue(handle.sessions().isEmpty)
    }

    // MARK: - 成人门

    func testAdultGatePinLifecycle() {
        let defaults = freshDefaults()
        let gate = AdultGateHandle(defaults: defaults)
        XCTAssertFalse(gate.isConfigured)
        try? gate.setPin("1234")
        XCTAssertTrue(gate.isConfigured)
        XCTAssertTrue(gate.verify("1234"))
        XCTAssertFalse(gate.verify("9999"))
        try? gate.setPin("5678")
        XCTAssertFalse(gate.verify("1234"), "修改 PIN 后旧 PIN 必须失效")
        XCTAssertTrue(gate.verify("5678"))
    }

    func testAdultGateRejectsWeakPin() {
        let gate = AdultGateHandle(defaults: freshDefaults())
        XCTAssertThrowsError(try gate.setPin("12"))
        XCTAssertThrowsError(try gate.setPin("abcd"))
    }

    // MARK: - 预约追更

    func testReservationStoreAndCheck() async {
        let defaults = freshDefaults()
        let handle = ReservationHandle(defaults: defaults)
        handle.add(ReservationItem(id: "d1", title: "剧A", sourceId: "hongguo", lastSeenEpisode: 3))
        handle.add(ReservationItem(id: "d2", title: "剧B", sourceId: "tvbox", lastSeenEpisode: 10))
        XCTAssertEqual(handle.items.count, 2)

        final class MockProvider: ReservationEpisodeProvider {
            func latestEpisode(for item: ReservationItem) async -> Int? {
                item.id == "d1" ? 5 : (item.id == "d2" ? 10 : nil)
            }
            func notifyNewEpisode(_ item: ReservationItem, newEpisode: Int) {
                notified.append((item.id, newEpisode))
            }
            var notified: [(String, Int)] = []
        }
        let mock = MockProvider()
        handle.provider = mock
        let updated = await handle.checkNow()
        XCTAssertEqual(updated.count, 1, "只有 d1 有新集")
        XCTAssertEqual(mock.notified.first?.1, 5)
        XCTAssertEqual(handle.items.first { $0.id == "d1" }?.lastSeenEpisode, 5)
        XCTAssertEqual(handle.items.first { $0.id == "d2" }?.lastSeenEpisode, 10, "无新集不更新")
        handle.remove(id: "d1")
        XCTAssertEqual(handle.items.count, 1)
    }

    // MARK: - djmod 兼容层

    func testGzipRoundtrip() throws {
        let original = Data("{\"manifest\":{\"hosts\":[\"a.com\"]},\"script\":\"function search(){return []}\"}".utf8)
        let packed = Gzip.compress(original)
        let unpacked = try Gzip.decompress(packed)
        XCTAssertEqual(unpacked, original)
    }

    func testDjmodDecryptRoundtrip() throws {
        // 按已破译格式构造 DJM1 样例：密钥链 SHA256(masterKey ‖ "djmod:v1")。
        let masterKey = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        let key = Data(SHA256.hash(data: masterKey + Data("djmod:v1".utf8)))
        let manifest: [String: Any] = ["hosts": ["api.example.com"], "name": "回环测试"]
        let script = "function categories(){return []}\nfunction search(){return []}"
        let obj: [String: Any] = ["manifest": manifest, "script": script]
        let json = try JSONSerialization.data(withJSONObject: obj)
        let plain = Gzip.compress(json)

        let magic = Data("DJM1".utf8)
        let nonce = Data((0..<12).map { _ in UInt8.random(in: 0...255) })
        let box = try AES.GCM.seal(plain, using: SymmetricKey(data: key), authenticating: magic)
        let payload = magic + nonce + box.ciphertext + box.tag

        let decoder = DjmodDecoder()
        XCTAssertThrowsError(try decoder.decode(payload)) { err in
            XCTAssertEqual((err as? DjmodError)?.errorDescription, DjmodError.noMasterKey.errorDescription)
        }
        decoder.setMasterKey(masterKey)
        let plugin = try decoder.decode(payload, fallbackName: "T001")
        XCTAssertEqual(plugin.id, "T001")
        XCTAssertEqual(plugin.name, "回环测试")
        XCTAssertEqual(plugin.hosts, ["api.example.com"])
        XCTAssertTrue(plugin.script.contains("function search"))
    }

    func testDjmodRejectsBadMagic() {
        let decoder = DjmodDecoder()
        decoder.setMasterKey(Data(repeating: 1, count: 32))
        XCTAssertThrowsError(try decoder.decode(Data("NOPE-xxxxxx-xxxxxxxxxxxxxxxx".utf8))) { err in
            XCTAssertEqual((err as? DjmodError)?.errorDescription, DjmodError.badMagic.errorDescription)
        }
    }
}

/// 测试宿主。
final class TestHost: BShadowHost {
    func currentPlaybackTitle() -> String? { "测试剧" }
    func currentEpisodeTitle() -> String? { "第1集" }
    func log(_ message: String) { print("[TestHost]", message) }
}
