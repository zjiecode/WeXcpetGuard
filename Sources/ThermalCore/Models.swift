import Foundation

public enum AppIdentity {
    public static let displayName =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "唯许电脑守护"
}

public enum HeatState: Int, Codable, Comparable, Sendable {
    case unknown = -1, nominal, fair, serious, critical

    public init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .unknown
        }
    }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    public var label: String {
        switch self {
        case .unknown: return "未知"
        case .nominal: return "正常"
        case .fair: return "偏热"
        case .serious: return "严重"
        case .critical: return "危急"
        }
    }
}

public struct Temperature: Codable, Equatable, Sendable {
    public let celsius: Double
    public let sensorKey: String

    public var roundedLabel: String { "\(Int(celsius.rounded()))°C" }
}

public struct ProcessIdentity: Codable, Hashable, Sendable {
    public let pid: Int32
    public let startedAtSeconds: UInt64
    public let startedAtMicroseconds: UInt64
}

public struct ProcessLoad: Codable, Equatable, Identifiable, Sendable {
    public let id: ProcessIdentity
    public let name: String
    public let percentage: Double
}

public struct Sample: Codable, Equatable, Identifiable, Sendable {
    public var id: Date { date }
    public let date: Date
    public let heat: HeatState
    public let temperature: Temperature?
    public let totalCPU: Double?
    public let topProcesses: [ProcessLoad]
    public var startsNewSegment: Bool? = nil
}

public struct SystemMeasurement: Sendable {
    public let sample: Sample
    let hotProcesses: [ProcessLoad]
    let cpuInterval: TimeInterval?
}

public struct ProcessEvidence: Codable, Identifiable, Sendable {
    public var id: ProcessIdentity { process.id }
    public private(set) var process: ProcessLoad
    public private(set) var observations: Int
    public private(set) var sustained: Bool

    init(process: ProcessLoad, sustained: Bool) {
        self.process = process
        self.sustained = sustained
        observations = 1
    }

    mutating func record(_ reading: ProcessLoad, sustained: Bool) {
        observations += 1
        self.sustained = self.sustained || sustained
        if reading.percentage >= process.percentage { process = reading }
    }
}

public enum AlertLevel: String, Codable, Sendable {
    case cpu, heat, critical

    public var title: String {
        switch self {
        case .cpu: return "CPU 持续高负载"
        case .heat: return "持续发热"
        case .critical: return "温度告警 · 危急"
        }
    }
}

public enum PushStatus: String, Codable, Equatable, Sendable {
    case queued, sending, offline, accepted, unconfigured, expired, superseded, rejected, uncertain

    public var label: String {
        switch self {
        case .queued: return "等待推送"
        case .sending: return "正在推送"
        case .offline: return "网络离线，等待重试"
        case .accepted: return "WxPusher 已受理"
        case .unconfigured: return "未设置 SPT"
        case .expired: return "事件已结束，未补发"
        case .superseded: return "已由危急提醒替代"
        case .rejected: return "推送失败"
        case .uncertain: return "推送结果未知"
        }
    }

    var isWaiting: Bool { self == .queued || self == .offline || self == .unconfigured }
}

public struct Notice: Codable, Identifiable, Sendable {
    public let id: UUID
    public let level: AlertLevel
    public let date: Date
    public var status: PushStatus
    public var detail: String?

    init(level: AlertLevel, date: Date) {
        id = UUID()
        self.level = level
        self.date = date
        status = .queued
    }
}

public struct Incident: Codable, Identifiable, Sendable {
    public let id: UUID
    public let startedAt: Date
    public private(set) var endedAt: Date?
    public private(set) var interrupted = false
    public private(set) var includesHeat: Bool
    public private(set) var includesCPU: Bool
    public private(set) var peakHeat: HeatState
    public private(set) var peakTemperature: Temperature?
    public private(set) var peakCPU: Double?
    public private(set) var latest: Sample
    public private(set) var evidence: [ProcessEvidence] = []
    public private(set) var notices: [Notice] = []

    init(startedAt: Date, sample: Sample, heat: Bool, cpu: Bool) {
        id = UUID()
        self.startedAt = startedAt
        includesHeat = heat
        includesCPU = cpu
        peakHeat = sample.heat
        latest = sample
    }

    public var level: AlertLevel {
        if peakHeat == .critical { return .critical }
        return includesHeat ? .heat : .cpu
    }

    public var duration: TimeInterval { max(0, (endedAt ?? latest.date).timeIntervalSince(startedAt)) }

    var likelyProcess: ProcessEvidence? {
        evidence.first(where: \.sustained)
            ?? evidence.first { $0.observations >= 2 && $0.process.percentage >= 45 }
            ?? evidence.first { $0.process.percentage >= 90 }
    }

    public var cause: String {
        guard let likely = likelyProcess else {
            return "采样暂未发现明显的 CPU 高负载进程。"
        }
        if likely.sustained {
            return "\(likely.process.name) 持续占用较多 CPU，可优先排查。"
        }
        if likely.observations >= 2 {
            return "\(likely.process.name) 在异常期间多次占用较多 CPU，可能与异常有关。"
        }
        return "采样发现 \(likely.process.name) 的 CPU 占用较高，可优先排查。"
    }

    mutating func record(_ sample: Sample, heat: Bool, cpu: Bool, sustained: [ProcessLoad], countProcesses: Bool) {
        latest = sample
        includesHeat = includesHeat || heat
        includesCPU = includesCPU || cpu
        peakHeat = max(peakHeat, sample.heat)
        if let temperature = sample.temperature, temperature.celsius > (peakTemperature?.celsius ?? -.infinity) {
            peakTemperature = temperature
        }
        if let total = sample.totalCPU, total > (peakCPU ?? -.infinity) { peakCPU = total }
        guard countProcesses else { return }
        let sustainedIDs = Set(sustained.map(\.id))
        let topIDs = Set(sample.topProcesses.map(\.id))
        for process in sample.topProcesses + sustained.filter({ !topIDs.contains($0.id) }) {
            let isSustained = sustainedIDs.contains(process.id)
            if let index = evidence.firstIndex(where: { $0.id == process.id }) {
                evidence[index].record(process, sustained: isSustained)
            } else {
                evidence.append(ProcessEvidence(process: process, sustained: isSustained))
            }
        }
        evidence.sort {
            if $0.sustained != $1.sustained { return $0.sustained }
            if $0.observations != $1.observations { return $0.observations > $1.observations }
            return $0.process.percentage > $1.process.percentage
        }
        evidence = Array(evidence.prefix(32))
    }

    mutating func queueNotice(_ level: AlertLevel, at date: Date) {
        if level == .critical {
            for index in notices.indices where notices[index].status.isWaiting {
                notices[index].status = .superseded
            }
        }
        notices.append(Notice(level: level, date: date))
    }

    mutating func close(at date: Date, interrupted: Bool) {
        endedAt = max(startedAt, date)
        self.interrupted = interrupted
        for index in notices.indices where [.queued, .offline].contains(notices[index].status) {
            notices[index].status = .expired
        }
    }

    public mutating func updateNotice(_ id: UUID, status: PushStatus, detail: String? = nil) {
        guard let index = notices.firstIndex(where: { $0.id == id }) else { return }
        notices[index].status = status
        notices[index].detail = detail
    }
}
