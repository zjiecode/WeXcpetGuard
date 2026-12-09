import Foundation

public struct AlertRules {
    public static let sampleInterval: TimeInterval = 60
    public static let maxSampleGap: TimeInterval = 90
    static let processThreshold = 90.0
    static let totalThreshold = 85.0
    static let heatDuration: TimeInterval = 180
    static let cpuDuration: TimeInterval = 600

    public private(set) var active: Incident?
    private var seriousSince: Date?
    private var totalSince: Date?
    private var processesSince: [ProcessIdentity: Date] = [:]
    private var lastSampleAt: Date?
    private var cpuActiveSince: Date?
    private var recent: [Sample] = []

    public init() {}

    public mutating func record(_ measurement: SystemMeasurement, startsNewSegment: Bool = false) -> [Incident] {
        var sample = measurement.sample
        sample.startsNewSegment = startsNewSegment ? true : nil
        var changes: [Incident] = []
        let previousDate = lastSampleAt
        let hasDiscontinuity = previousDate.map {
            let gap = sample.date.timeIntervalSince($0)
            return gap <= 0 || gap > Self.maxSampleGap
        } ?? false
        if hasDiscontinuity, let closed = interrupt() { changes.append(closed) }
        lastSampleAt = sample.date

        recent.append(sample)
        recent.removeAll { sample.date.timeIntervalSince($0.date) > Self.cpuDuration + Self.maxSampleGap }
        updateHeat(sample)

        let measuredFrom = sample.date.addingTimeInterval(-(measurement.cpuInterval ?? 0))
        if hasDiscontinuity || measurement.cpuInterval == nil {
            totalSince = nil
            processesSince = [:]
        } else {
            if let total = sample.totalCPU, total >= Self.totalThreshold {
                totalSince = totalSince ?? measuredFrom
            } else {
                totalSince = nil
            }
            processesSince = Dictionary(uniqueKeysWithValues: measurement.hotProcesses.map {
                ($0.id, processesSince[$0.id] ?? measuredFrom)
            })
        }

        let sustained = measurement.hotProcesses.filter {
            hasElapsed(since: processesSince[$0.id], at: sample.date, duration: Self.cpuDuration)
        }
        let cpuStarts = sustained.compactMap { processesSince[$0.id] }
            + [totalSince].compactMap { $0 }.filter {
                hasElapsed(since: $0, at: sample.date, duration: Self.cpuDuration)
            }
        cpuActiveSince = cpuStarts.min()
        let highHeat = heatRule(sample)


        if let incident = evaluate(sample, highHeat: highHeat, cpuStart: cpuActiveSince,
                                   sustained: sustained, periodic: true) {
            changes.append(incident)
        }
        return changes
    }

    public mutating func thermalChanged(_ sample: Sample) -> Incident? {
        updateHeat(sample)
        let hasReliableSample = lastSampleAt.map {
            let gap = sample.date.timeIntervalSince($0)
            return gap >= 0 && gap <= Self.maxSampleGap
        } ?? false
        let heatAlert = sample.heat == .critical || (hasReliableSample && heatRule(sample))
        // Between minute readings, only reevaluate heat. The last CPU rule
        // remains in effect until the next CPU measurement.
        let cpuStart = hasReliableSample ? cpuActiveSince : nil
        return evaluate(sample, highHeat: heatAlert, cpuStart: cpuStart, sustained: [], periodic: false)
    }

    public mutating func interrupt(at time: Date? = nil) -> Incident? {
        seriousSince = nil
        totalSince = nil
        processesSince = [:]
        lastSampleAt = nil
        cpuActiveSince = nil
        recent = []
        guard var incident = active else { return nil }
        let lastDate = incident.latest.date
        let end = time.map { $0.timeIntervalSince(lastDate) <= Self.maxSampleGap ? max(lastDate, $0) : lastDate } ?? lastDate
        incident.close(at: end, interrupted: true)
        active = nil
        return incident
    }

    public mutating func updateNotice(in incidentID: UUID, noticeID: UUID, status: PushStatus,
                                      detail: String? = nil) -> Incident? {
        guard var incident = active, incident.id == incidentID else { return nil }
        incident.updateNotice(noticeID, status: status, detail: detail)
        active = incident
        return incident
    }

    private mutating func updateHeat(_ sample: Sample) {
        if sample.heat >= .serious {
            seriousSince = seriousSince ?? sample.date
        } else {
            seriousSince = nil
        }
    }

    private func heatRule(_ sample: Sample) -> Bool {
        sample.heat == .critical
            || (sample.heat == .serious && active?.includesHeat == true)
            || hasElapsed(since: seriousSince, at: sample.date, duration: Self.heatDuration)
    }

    private func hasElapsed(since start: Date?, at date: Date, duration: TimeInterval) -> Bool {
        guard let start else { return false }
        // CPU intervals are measured by a monotonic clock and mapped onto the
        // sample date. Allow a small margin for the two clocks' read ordering.
        return date.timeIntervalSince(start) >= duration - 0.25
    }

    private mutating func evaluate(_ sample: Sample, highHeat: Bool, cpuStart: Date?,
                                   sustained: [ProcessLoad], periodic: Bool) -> Incident? {
        let cpu = cpuStart != nil
        if !highHeat && !cpu {
            guard var incident = active else { return nil }
            incident.close(at: sample.date, interrupted: false)
            active = nil
            return incident
        }

        let firstHeat = highHeat ? seriousSince : nil
        let startedAt = [firstHeat, cpuStart].compactMap { $0 }.min() ?? sample.date
        let wasActive = active != nil
        var incident = active ?? Incident(startedAt: startedAt, sample: sample, heat: highHeat, cpu: cpu)
        var reading = sample
        var includePreviousEvidence = false
        if !periodic, let previous = recent.last,
           (0...Self.maxSampleGap).contains(sample.date.timeIntervalSince(previous.date)) {
            reading = Sample(date: sample.date, heat: sample.heat, temperature: sample.temperature,
                             totalCPU: previous.totalCPU, topProcesses: previous.topProcesses)
            includePreviousEvidence = !wasActive && (previous.date < startedAt || previous.date == sample.date)
        }
        if !wasActive {
            for earlier in recent where earlier.date >= startedAt && earlier.date < sample.date {
                incident.record(earlier, heat: false, cpu: false, sustained: [], countProcesses: true)
            }
        }
        incident.record(reading, heat: highHeat, cpu: cpu, sustained: sustained,
                        countProcesses: periodic || includePreviousEvidence)
        if !wasActive || (sample.heat == .critical && !incident.notices.contains { $0.level == .critical }) {
            incident.queueNotice(incident.level, at: sample.date)
        }
        active = incident
        return incident
    }
}
