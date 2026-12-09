import Foundation
import MacSensors

public actor SystemSampler {
    private struct ProcessCounter {
        let name: String
        let ticks: UInt64
    }

    private let processTickSeconds = mac_process_tick_seconds()
    private var sensors: OpaquePointer?
    private var lastCPU: MacCPUTicks?
    private var lastProcesses: [ProcessIdentity: ProcessCounter] = [:]
    private var lastUptime: TimeInterval?

    public init() {}

    deinit {
        mac_close_temperature_sensors(sensors)
    }

    public func reset() {
        lastCPU = nil
        lastProcesses = [:]
        lastUptime = nil
        mac_close_temperature_sensors(sensors)
        sensors = nil
    }

    public func measure() -> SystemMeasurement {
        let date = Date()
        let uptime = ProcessInfo.processInfo.systemUptime
        let elapsed = lastUptime.map { uptime - $0 }
        let interval = elapsed.flatMap { $0 > 0 && $0 <= AlertRules.maxSampleGap ? $0 : nil }
        let heat = HeatState(ProcessInfo.processInfo.thermalState)
        let temperature = readTemperature()
        var ticks = MacCPUTicks()
        let cpuAvailable = mac_read_cpu_ticks(&ticks)
        let total = interval == nil || !cpuAvailable ? nil : lastCPU.flatMap { totalLoad(from: $0, to: ticks) }
        let processes = processCounters()
        let loads = interval.map { processLoads(processes, seconds: $0) } ?? []
        lastCPU = cpuAvailable ? ticks : nil
        lastProcesses = processes
        lastUptime = uptime

        let sample = Sample(date: date, heat: heat, temperature: temperature, totalCPU: total,
                            topProcesses: Array(loads.prefix(3)))
        return SystemMeasurement(sample: sample,
                           hotProcesses: loads.filter { $0.percentage >= AlertRules.processThreshold },
                           cpuInterval: interval)
    }

    public func thermalSnapshot(heat: HeatState, at date: Date) -> Sample {
        Sample(date: date, heat: heat,
               temperature: readTemperature(), totalCPU: nil, topProcesses: [])
    }

    private func readTemperature() -> Temperature? {
        if sensors == nil { sensors = mac_open_temperature_sensors() }
        var result = 0.0
        var key = [CChar](repeating: 0, count: 5)
        guard mac_read_cpu_temperature(sensors, &result, &key) else { return nil }
        return Temperature(celsius: result, sensorKey: String(cString: key))
    }

    private func totalLoad(from old: MacCPUTicks, to new: MacCPUTicks) -> Double? {
        let busy = UInt64(new.user &- old.user) + UInt64(new.system &- old.system) + UInt64(new.nice &- old.nice)
        let idle = UInt64(new.idle &- old.idle)
        guard busy + idle > 0 else { return nil }
        return 100 * Double(busy) / Double(busy + idle)
    }

    private func processCounters() -> [ProcessIdentity: ProcessCounter] {
        var count = 0
        guard let buffer = mac_copy_process_ticks(&count) else { return [:] }
        defer { mac_free_process_ticks(buffer) }
        var result: [ProcessIdentity: ProcessCounter] = [:]
        result.reserveCapacity(count)
        for entry in UnsafeBufferPointer(start: buffer, count: count) {
            let id = ProcessIdentity(pid: entry.pid, startedAtSeconds: entry.startSeconds,
                                     startedAtMicroseconds: entry.startMicroseconds)
            let name = withUnsafeBytes(of: entry.name) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
            result[id] = ProcessCounter(name: name.isEmpty ? "PID \(entry.pid)" : name,
                                        ticks: entry.cpuTicks)
        }
        return result
    }

    private func processLoads(_ processes: [ProcessIdentity: ProcessCounter], seconds: TimeInterval) -> [ProcessLoad] {
        guard processTickSeconds > 0 else { return [] }
        return processes.compactMap { id, current in
            guard let previous = lastProcesses[id], current.ticks > previous.ticks else { return nil }
            let cpuSeconds = Double(current.ticks - previous.ticks) * processTickSeconds
            let percentage = 100 * cpuSeconds / seconds
            return ProcessLoad(id: id, name: current.name, percentage: percentage)
        }.sorted {
            if $0.percentage != $1.percentage { return $0.percentage > $1.percentage }
            return $0.id.pid < $1.id.pid
        }
    }
}
