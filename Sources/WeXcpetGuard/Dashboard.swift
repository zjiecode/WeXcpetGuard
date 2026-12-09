import AppKit
import Charts
import SwiftUI
import ThermalCore

private let ink = Color(red: 0.14, green: 0.15, blue: 0.28)
private let secondaryInk = Color(red: 0.33, green: 0.36, blue: 0.51)
private let accent = Color(red: 0.32, green: 0.29, blue: 0.72)
private let line = Color(red: 0.36, green: 0.33, blue: 0.82)

private enum Section: String, CaseIterable {
    case overview = "概览"
    case history = "异常历史"
    case settings = "设置"
}

private enum Range: String, CaseIterable {
    case hour = "1 小时"
    case day = "24 小时"
    case week = "7 天"

    var seconds: TimeInterval {
        switch self {
        case .hour: return 3_600
        case .day: return 86_400
        case .week: return 604_800
        }
    }

    var chartBucket: TimeInterval {
        switch self {
        case .hour, .day: return 0
        case .week: return 900
        }
    }
}

struct Dashboard: View {
    @ObservedObject var monitor: Monitor
    let quit: () -> Void
    @State private var section = Section.overview

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(AppIdentity.displayName)
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Picker("页面", selection: $section) {
                    ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 258)
            }
            if let error = monitor.storageError {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.brown)
                    .font(.callout)
            }

            switch section {
            case .overview: Overview(monitor: monitor)
            case .history: EventHistory(monitor: monitor)
            case .settings: Preferences(monitor: monitor, quit: quit)
            }
        }
        .padding(26)
        .padding(.top, 17)
        .frame(minWidth: 590, minHeight: 470, maxHeight: .infinity, alignment: .topLeading)
        .background {
            LinearGradient(colors: [Color(red: 0.94, green: 0.91, blue: 1),
                                    Color(red: 0.89, green: 0.91, blue: 1),
                                    Color(red: 0.87, green: 0.94, blue: 1)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
        }
        .preferredColorScheme(.light)
        .tint(accent)
    }
}

private struct Overview: View {
    @ObservedObject var monitor: Monitor
    @State private var range = Range.hour
    @State private var data: [TimelinePoint] = []
    @State private var incidents: [Incident] = []
    @State private var end = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("CPU 温度")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(secondaryInk)
                    Text(monitor.latest?.temperature?.roundedLabel ?? "—")
                        .font(.system(size: 48, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(ink)
                        .accessibilityIdentifier("currentTemperature")
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 9) {
                    HeatBadge(heat: monitor.heat)
                    if monitor.sleeping {
                        Text("系统休眠")
                    } else if let latest = monitor.latest {
                        Text("更新于 \(latest.date.formatted(.dateTime.hour().minute().second()))")
                    } else {
                        Text("正在读取")
                    }
                }
                .font(.caption)
                .foregroundStyle(secondaryInk)
            }
            .padding(18)
            .panel()

            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("温度趋势")
                        .font(.headline)
                        .foregroundStyle(ink)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Picker("温度趋势时间范围", selection: $range) {
                        ForEach(Range.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 206)
                }

                if data.isEmpty {
                    VStack(spacing: 7) {
                        Image(systemName: "thermometer.medium").font(.title2)
                        Text(monitor.latest == nil ? "正在等待第一次采样" : "该时段没有可用的温度读数")
                            .font(.callout)
                    }
                    .foregroundStyle(secondaryInk)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    temperatureChart
                }

                HStack {
                    if let key = monitor.latest?.temperature?.sensorKey {
                        Text("CPU 测点最高值 · SMC \(key)")
                    } else {
                        Text("每分钟采样")
                    }
                    Spacer()
                    if !incidentMarkers.isEmpty {
                        Label("异常开始", systemImage: "diamond.fill").foregroundStyle(.brown)
                    }
                }
                .font(.caption)
                .foregroundStyle(secondaryInk)
            }
            .padding(18)
            .frame(maxHeight: .infinity)
            .panel()
        }
        .onAppear(perform: reload)
        .onChange(of: range) { _ in reload() }
        .onChange(of: monitor.revision) { _ in reload() }
    }

    private var start: Date { end.addingTimeInterval(-range.seconds) }
    private var incidentMarkers: [Incident] { incidents.filter { (start...end).contains($0.startedAt) } }

    private var temperatureChart: some View {
        Chart {
            ForEach(incidentMarkers) { incident in
                RuleMark(x: .value("异常开始", incident.startedAt))
                    .foregroundStyle(Color.orange.opacity(0.55))
                    .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
                    .accessibilityLabel(incident.level.title)
            }
            ForEach(data) { point in
                LineMark(x: .value("时间", point.date), y: .value("摄氏度", point.temperature.celsius),
                         series: .value("连续采样", point.segment))
                    .foregroundStyle(line)
                    .lineStyle(StrokeStyle(lineWidth: 2.15, lineCap: .round))
                    .interpolationMethod(.linear)
            }
            ForEach(singlePoints) { point in
                PointMark(x: .value("时间", point.date), y: .value("摄氏度", point.temperature.celsius))
                    .foregroundStyle(line)
                    .symbolSize(25)
            }
        }
        .chartXScale(domain: start...end)
        .chartYScale(domain: temperatureDomain)
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) { value in
                AxisGridLine().foregroundStyle(ink.opacity(0.10))
                AxisValueLabel {
                    if let degrees = value.as(Double.self) { Text("\(Int(degrees.rounded()))°") }
                }
            }
        }
        .accessibilityLabel("CPU 摄氏温度曲线")
        .frame(minHeight: 150)
    }

    private var singlePoints: [TimelinePoint] {
        let counts = Dictionary(grouping: data, by: \.segment)
        return data.filter { counts[$0.segment]?.count == 1 }
    }

    private var temperatureDomain: ClosedRange<Double> {
        let values = data.map(\.temperature.celsius)
        let lower = floor(((values.min() ?? 30) - 5) / 5) * 5
        let upper = ceil(((values.max() ?? 65) + 5) / 5) * 5
        return lower...upper
    }

    private func reload() {
        end = Date()
        data = Timeline.points(samples: monitor.samples(since: start), bucketSeconds: range.chartBucket)
        incidents = monitor.incidents()
    }
}

private struct HeatBadge: View {
    let heat: HeatState

    var body: some View {
        Label("热状态 · \(heat.label)", systemImage: "circle.fill")
            .font(.callout.weight(.semibold))
            .foregroundStyle(tone)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(tone.opacity(0.09), in: Capsule())
            .accessibilityIdentifier("heatState")
    }

    private var tone: Color {
        switch heat {
        case .critical: return Color(red: 0.68, green: 0.17, blue: 0.22)
        case .serious: return Color(red: 0.62, green: 0.31, blue: 0.10)
        case .fair: return Color(red: 0.45, green: 0.36, blue: 0.17)
        case .nominal, .unknown: return accent
        }
    }
}

private struct EventHistory: View {
    @ObservedObject var monitor: Monitor
    @State private var incidents: [Incident] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("最近 30 天").font(.headline).foregroundStyle(ink)
                Spacer()
                Button(action: monitor.openActivityMonitor) {
                    Label("打开活动监视器", systemImage: "waveform.path")
                }
            }
            if incidents.isEmpty {
                VStack(spacing: 9) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 28))
                    Text("暂无异常记录").font(.headline)
                }
                .foregroundStyle(secondaryInk)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .panel()
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(incidents) { IncidentRow(incident: $0) }
                    }
                    .padding(.trailing, 3)
                }
            }
        }
        .onAppear { incidents = monitor.incidents() }
        .onChange(of: monitor.revision) { _ in incidents = monitor.incidents() }
    }
}

private struct IncidentRow: View {
    let incident: Incident

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 9) {
                Text(incident.cause).foregroundStyle(ink)
                Text(completeRange).foregroundStyle(secondaryInk)
                if let peak = incident.peakTemperature {
                    Text("最高温度 \(peak.roundedLabel) · SMC \(peak.sensorKey)")
                }
                if let cpu = incident.peakCPU { Text("整机 CPU 峰值 \(Int(cpu.rounded()))%") }
                Text("最高热状态 \(incident.peakHeat.label)")
                if incident.includesHeat && incident.includesCPU {
                    Text("同时发现发热和 CPU 持续高负载")
                }
                ForEach(Array(incident.evidence.prefix(3))) { evidence in
                    HStack {
                        Text(evidence.process.name)
                        Spacer()
                        Text("PID \(evidence.process.id.pid) · 单核峰值 \(Int(evidence.process.percentage.rounded()))%")
                            .monospacedDigit()
                    }
                }
                ForEach(incident.notices) { notice in
                    let status = [notice.status.label, notice.detail].compactMap { $0 }.joined(separator: " · ")
                    Text("\(notice.level.title) · \(status)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(secondaryInk)
            .font(.callout)
            .padding(.top, 10)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(incident.level.title).font(.headline).foregroundStyle(ink)
                Text("\(incident.startedAt.formatted(date: .abbreviated, time: .shortened)) · \(durationLabel)")
                    .foregroundStyle(secondaryInk)
                    .font(.caption)
            }
        }
        .padding(14)
        .panel()
    }

    private var durationLabel: String {
        let minutes = Int(incident.duration / 60)
        return minutes > 0 ? "\(minutes) 分钟" : "不足 1 分钟"
    }

    private var completeRange: String {
        guard let endedAt = incident.endedAt else { return "正在持续" }
        let label = incident.interrupted ? "监控中断" : "恢复于"
        return "\(label) \(endedAt.formatted(date: .abbreviated, time: .shortened))"
    }
}

private struct Preferences: View {
    @ObservedObject var monitor: Monitor
    let quit: () -> Void
    @State private var draftSPT = ""
    @State private var settingsFeedback: String?
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 13) {
                Text("WxPusher").font(.headline).foregroundStyle(ink)
                SecureField("输入 SPT", text: $draftSPT)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("sptField")
                    .onSubmit(save)
                HStack {
                    Button("保存", action: save)
                        .buttonStyle(.borderedProminent)
                        .disabled(cleaned == monitor.spt)
                    Button("发送测试消息") {
                        if cleaned != monitor.spt { save() }
                        if cleaned == monitor.spt {
                            settingsFeedback = nil
                            monitor.testPush()
                        }
                    }
                    .disabled(cleaned.isEmpty || monitor.isTestingPush)
                    Spacer()
                }
                if let feedback = settingsFeedback ?? monitor.pushTest {
                    Text(feedback)
                        .font(.callout)
                        .foregroundStyle(secondaryInk)
                        .accessibilityIdentifier("pushFeedback")
                }
            }
            .padding(18)
            .panel()
            VStack(alignment: .leading, spacing: 10) {
                Toggle("登录时启动", isOn: Binding(
                    get: { monitor.loginStatus == .enabled || monitor.loginStatus == .requiresApproval },
                    set: monitor.setLaunchAtLogin
                ))
                .toggleStyle(.switch)
                .foregroundStyle(ink)
                if monitor.loginStatus == .requiresApproval || monitor.loginError != nil {
                    Text(monitor.loginError ?? "请在系统设置的「登录项」中允许\(AppIdentity.displayName)。")
                        .font(.callout)
                        .foregroundStyle(secondaryInk)
                    Button("打开登录项设置") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                            openURL(url)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .panel()
            Spacer()
            Button("退出\(AppIdentity.displayName)", role: .destructive, action: quit)
        }
        .onAppear { draftSPT = monitor.spt }
        .onChange(of: draftSPT) { _ in settingsFeedback = nil }
    }

    private var cleaned: String { draftSPT.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() {
        settingsFeedback = monitor.saveSPT(draftSPT) ?? (cleaned.isEmpty ? "已移除 SPT。" : "SPT 已保存在本机。")
    }
}

private extension View {
    func panel() -> some View {
        background(.white.opacity(0.72), in: RoundedRectangle(cornerRadius: 15))
            .overlay {
                RoundedRectangle(cornerRadius: 15)
                    .strokeBorder(.white.opacity(0.8), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}
