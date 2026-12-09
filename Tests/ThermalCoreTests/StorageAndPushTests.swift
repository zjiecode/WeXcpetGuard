import Foundation
import XCTest
@testable import ThermalCore

final class StorageAndPushTests: XCTestCase {
    func testHistoryAndSPTSurviveReopenWithPrivatePermissions() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try LocalFiles(folder: folder)
        let token = "SPT_local_file_test"
        XCTAssertEqual(try files.loadSPT(), "")
        try files.saveSPT(token)

        var rules = AlertRules()
        let measurement = reading(1, heat: .critical)
        let events = rules.record(measurement)
        try HistoryStore(url: files.database).record(samples: [measurement.sample], incidents: events)

        let restarted = try LocalFiles(folder: folder)
        XCTAssertEqual(try restarted.loadSPT(), token)
        let store = try HistoryStore(url: restarted.database)
        XCTAssertEqual(try store.samples(since: time(0)), [measurement.sample])
        XCTAssertEqual(try store.incidents().first?.id, events.first?.id)
        let settings = folder.appendingPathComponent("push.json")
        let permissions = try FileManager.default.attributesOfItem(atPath: settings.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)
        let directoryPermissions = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int
        XCTAssertEqual(directoryPermissions, 0o700)
        XCTAssertFalse(try Data(contentsOf: restarted.database).contains(Data(token.utf8)))
    }

    func testInterruptedSessionMarksInFlightUncertainAndPrunesOldData() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try LocalFiles(folder: folder)
        let store = try HistoryStore(url: files.database)
        var rules = AlertRules()
        var event = try XCTUnwrap(rules.thermalChanged(sample(0, heat: .critical)))
        event.updateNotice(event.notices[0].id, status: .sending)
        try store.record(samples: [sample(0)], incidents: [event])
        try store.closePreviousSession()

        let closed = try XCTUnwrap(store.incident(event.id))
        XCTAssertTrue(closed.interrupted)
        XCTAssertEqual(closed.notices.first?.status, .uncertain)
        try store.prune(now: time(31 * 24 * 60))
        XCTAssertTrue(try store.samples(since: time(0)).isEmpty)
        XCTAssertTrue(try store.incidents().isEmpty)
    }

    func testAlertGoesFromRulesThroughHTTPContractIntoHistory() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try LocalFiles(folder: folder)
        let store = try HistoryStore(url: files.database)
        var rules = AlertRules()
        let measurement = reading(1, heat: .critical, total: 87, loads: [processLoad(percent: 106)])
        let events = rules.record(measurement)
        try store.record(samples: [measurement.sample], incidents: events)
        let incident = try XCTUnwrap(events.first)
        let notice = incident.notices[0]

        let connector = WxPusher { request in
            XCTAssertEqual(request.url?.absoluteString, "https://wxpusher.zjiecode.com/api/send/message/simple-push")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            let bodyData = try XCTUnwrap(request.httpBody)
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            XCTAssertEqual(payload["spt"] as? String, "SPT_mock")
            XCTAssertEqual(payload["contentType"] as? Int, 1)
            XCTAssertEqual(payload["summary"] as? String, "唯许电脑守护 · 温度告警 · 危急")
            let content = try XCTUnwrap(payload["content"] as? String)
            XCTAssertTrue(content.contains("CPU 温度 74°C"))
            XCTAssertTrue(content.contains("验收 Mac"))
            XCTAssertFalse(content.contains("SPT_mock"))
            let data = Data(#"{"code":1000,"success":true,"data":[{"code":1000}]}"#.utf8)
            return (data, try Self.response(request))
        }

        let result = await connector.send(.init(incident: incident, notice: notice, device: "验收 Mac"), spt: "SPT_mock")
        XCTAssertEqual(result.status, .accepted)
        let updated = try XCTUnwrap(rules.updateNotice(in: incident.id, noticeID: notice.id, status: result.status))
        try store.record(incidents: [updated])
        XCTAssertEqual(try store.incident(incident.id)?.notices.first?.status, .accepted)
    }

    func testPushBusinessErrorAndRecipientFailureReturnSanitizedResult() async {
        for body in [
            #"{"code":1001,"success":false,"msg":"SPT_private_again"}"#,
            #"{"code":1000,"success":true,"data":[{"code":1001,"status":"SPT_private_again"}]}"#,
        ] {
            let connector = WxPusher { request in (Data(body.utf8), try Self.response(request)) }
            let result = await connector.send(.test(device: "Mac"), spt: "SPT_private_again")
            XCTAssertEqual(result.status, .rejected)
            XCTAssertFalse(result.detail?.contains("SPT_private_again") ?? false)
        }
    }

    func testOfflineIsRetryableAndTimeoutHasUncertainStatus() async {
        let offline = WxPusher { _ in throw URLError(.notConnectedToInternet) }
        let timeout = WxPusher { _ in throw URLError(.timedOut) }
        let results = await [
            offline.send(.test(device: "Mac"), spt: "SPT_mock"),
            timeout.send(.test(device: "Mac"), spt: "SPT_mock"),
            offline.send(.test(device: "Mac"), spt: ""),
        ]
        XCTAssertEqual(results.map(\.status), [.offline, .uncertain, .unconfigured])
    }

    private static func response(_ request: URLRequest) throws -> HTTPURLResponse {
        let url = try XCTUnwrap(request.url)
        return try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    }

    private func temporaryFolder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("thermalwatch-test-\(UUID().uuidString)")
    }
}
