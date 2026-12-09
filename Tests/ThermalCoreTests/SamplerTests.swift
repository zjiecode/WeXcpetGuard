import Foundation
import XCTest
@testable import ThermalCore

final class SamplerTests: XCTestCase {
    func testNativeCPUCountersIdentifyShortLivedTestWorkerAndResetOnWake() async throws {
        let worker = Process()
        worker.executableURL = URL(fileURLWithPath: "/usr/bin/yes")
        worker.standardOutput = FileHandle.nullDevice
        worker.standardError = FileHandle.nullDevice
        try worker.run()
        defer {
            if worker.isRunning { worker.terminate() }
            worker.waitUntilExit()
        }

        let sampler = SystemSampler()
        let baseline = await sampler.measure()
        XCTAssertNil(baseline.sample.totalCPU)
        try await Task.sleep(nanoseconds: 1_400_000_000)
        let measured = await sampler.measure()
        let total = try XCTUnwrap(measured.sample.totalCPU)
        XCTAssertTrue((0...100).contains(total))
        let captured = measured.sample.topProcesses.first { $0.id.pid == worker.processIdentifier }
        let process = try XCTUnwrap(captured)
        XCTAssertGreaterThan(process.percentage, 75)
        XCTAssertLessThan(process.percentage, 120)

        await sampler.reset()
        let woke = await sampler.measure()
        XCTAssertNil(woke.sample.totalCPU)
        XCTAssertTrue(woke.sample.topProcesses.isEmpty)
    }
}
