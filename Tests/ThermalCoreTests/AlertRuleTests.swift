import Foundation
import XCTest
@testable import ThermalCore

final class AlertRuleTests: XCTestCase {
    func testBriefHeatSpikeDoesNotAlertAndLowerStateResetsTimer() {
        var rules = AlertRules()
        for (minute, heat) in [
            (0, HeatState.nominal), (1, .serious), (2, .serious), (3, .fair),
            (4, .serious), (5, .serious), (6, .serious),
        ] {
            XCTAssertTrue(rules.record(reading(minute, heat: heat)).isEmpty)
        }
        let alert = rules.record(reading(7, heat: .serious)).first
        XCTAssertEqual(alert?.level, .heat)
        XCTAssertEqual(alert?.startedAt, time(4))
        XCTAssertEqual(alert?.duration, 180)
    }

    func testCriticalImmediatelyEscalatesOnceAndPersistsUntilRecovery() throws {
        var rules = AlertRules()
        for minute in 0...3 { _ = rules.record(reading(minute, heat: .serious)) }
        let serious = try XCTUnwrap(rules.active)
        let alert = try XCTUnwrap(rules.thermalChanged(sample(3.25, heat: .critical)))
        XCTAssertEqual(serious.id, alert.id)
        XCTAssertEqual(alert.notices.map(\.level), [.heat, .critical])
        XCTAssertEqual(alert.notices.map(\.status), [.superseded, .queued])

        _ = rules.thermalChanged(sample(3.35, heat: .serious))
        _ = rules.thermalChanged(sample(3.45, heat: .critical))
        XCTAssertEqual(rules.active?.notices.count, 2)
        let ended = rules.thermalChanged(sample(3.6, heat: .fair))
        XCTAssertEqual(ended?.endedAt, time(3.6))
        XCTAssertNil(rules.active)
    }

    func testFirstThermalNotificationCanStartCriticalWithoutSample() {
        var rules = AlertRules()
        let alert = rules.thermalChanged(sample(0, heat: .critical, degrees: 99))
        XCTAssertEqual(alert?.notices.map(\.level), [.critical])
        XCTAssertEqual(alert?.peakTemperature?.celsius, 99)
        XCTAssertEqual(alert?.startedAt, time(0))
    }

    func testOneCoreWithSameProcessForTenMinutesRaisesAlert() throws {
        var rules = AlertRules()
        let worker = processLoad(percent: 99)
        _ = rules.record(reading(0, interval: nil))
        for minute in 1..<10 {
            XCTAssertTrue(rules.record(reading(minute, total: 7, loads: [worker])).isEmpty)
        }
        let alert = try XCTUnwrap(rules.record(reading(10, total: 7, loads: [worker])).first)
        XCTAssertEqual(alert.level, .cpu)
        XCTAssertEqual(alert.startedAt, time(0))
        XCTAssertEqual(alert.evidence.first?.id, worker.id)
        XCTAssertTrue(alert.cause.contains("Encoder"))
        XCTAssertTrue(alert.evidence.first?.sustained ?? false)
    }

    func testPIDReuseDoesNotContinuePreviousHighCPUStreak() {
        var rules = AlertRules()
        _ = rules.record(reading(0, interval: nil))
        for minute in 1...13 {
            let worker = processLoad(start: minute < 6 ? 101 : 102, percent: 100)
            XCTAssertTrue(rules.record(reading(minute, total: 8, loads: [worker])).isEmpty)
        }
    }

    func testWholeMachineCPUWithoutDominantProcessAndConcurrentHeatMerge() throws {
        var rules = AlertRules()
        _ = rules.record(reading(0, interval: nil))
        for minute in 1...10 { _ = rules.record(reading(minute, total: 86)) }
        let alert = try XCTUnwrap(rules.active)
        for minute in 11...14 { _ = rules.record(reading(minute, heat: .serious, total: 88)) }
        let merged = try XCTUnwrap(rules.active)
        XCTAssertEqual(merged.id, alert.id)
        XCTAssertTrue(merged.includesCPU && merged.includesHeat)
        XCTAssertEqual(merged.notices.map(\.level), [.cpu])
        XCTAssertTrue(merged.cause.contains("暂未发现"))
        let critical = try XCTUnwrap(rules.thermalChanged(sample(14.2, heat: .critical)))
        XCTAssertEqual(critical.notices.map(\.level), [.cpu, .critical])
    }

    func testPausedMonitoringDoesNotCarryCPUOrHeatStreakAcrossGap() {
        var rules = AlertRules()
        _ = rules.record(reading(0, interval: nil))
        for minute in 1...9 {
            _ = rules.record(reading(minute, heat: minute >= 7 ? .serious : .nominal, total: 98))
        }
        XCTAssertTrue(rules.record(reading(20, heat: .serious, total: 98)).isEmpty)
        XCTAssertTrue(rules.record(reading(21, heat: .serious, total: 98)).isEmpty)
        XCTAssertTrue(rules.record(reading(22, heat: .serious, total: 98)).isEmpty)
        XCTAssertEqual(rules.record(reading(23, heat: .serious, total: 98)).first?.level, .heat)
    }

    func testOfflineAlertExpiresOnRecovery() throws {
        var rules = AlertRules()
        let incident = try XCTUnwrap(rules.thermalChanged(sample(0, heat: .critical)))
        let notice = incident.notices[0]
        _ = rules.updateNotice(in: incident.id, noticeID: notice.id, status: .offline)
        let ended = rules.thermalChanged(sample(0.5, heat: .nominal))
        XCTAssertEqual(ended?.notices.first?.status, .expired)
        XCTAssertNil(rules.active)
    }

    func testSleepClosesActiveIncidentAndChartDoesNotBridgeShortSleepOrMissingReadings() throws {
        var rules = AlertRules()
        _ = rules.record(reading(0, heat: .critical))
        let closed = try XCTUnwrap(rules.interrupt(at: time(0.25)))
        XCTAssertTrue(closed.interrupted)
        XCTAssertEqual(closed.endedAt, time(0.25))

        var woke = sample(1, degrees: 41)
        woke.startsNewSegment = true
        let values = [sample(0, degrees: 33), woke, sample(2), sample(3, degrees: 42), sample(10, degrees: 44)]
        let points = Timeline.points(samples: values, bucketSeconds: 900)
        XCTAssertEqual(Set(points.map(\.segment)).count, 4)
        XCTAssertEqual(points.map(\.temperature.celsius), [33, 41, 42, 44])
    }
}

func time(_ minutes: Double) -> Date {
    Date(timeIntervalSince1970: 1_800_000_000 + minutes * 60)
}

func processLoad(start: UInt64 = 100, percent: Double) -> ProcessLoad {
    ProcessLoad(id: ProcessIdentity(pid: 1001, startedAtSeconds: start, startedAtMicroseconds: 7),
                name: "Encoder", percentage: percent)
}

func sample(_ minute: Double, heat: HeatState = .nominal, degrees: Double? = nil,
            total: Double? = nil, loads: [ProcessLoad] = []) -> Sample {
    Sample(date: time(minute), heat: heat,
           temperature: degrees.map { Temperature(celsius: $0, sensorKey: "Te05") },
           totalCPU: total, topProcesses: Array(loads.prefix(3)))
}

func reading(_ minute: Int, heat: HeatState = .nominal, total: Double? = nil,
             loads: [ProcessLoad] = [], interval: TimeInterval? = 60) -> SystemMeasurement {
    SystemMeasurement(sample: sample(Double(minute), heat: heat, degrees: heat == .nominal ? 40 : 74,
                               total: total, loads: loads),
                hotProcesses: loads.filter { $0.percentage >= 90 }, cpuInterval: interval)
}
