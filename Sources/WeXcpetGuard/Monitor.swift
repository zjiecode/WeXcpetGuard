import AppKit
import Combine
import Foundation
import ServiceManagement
import ThermalCore

@MainActor
final class Monitor: ObservableObject {
    @Published private(set) var heat = HeatState(ProcessInfo.processInfo.thermalState)
    @Published private(set) var latest: Sample?
    @Published private(set) var revision = 0
    @Published private(set) var sleeping = false
    @Published private(set) var storageError: String?
    @Published private(set) var spt = ""
    @Published private(set) var pushTest: String?
    @Published private(set) var isTestingPush = false
    @Published private(set) var loginStatus = SMAppService.Status.notRegistered
    @Published private(set) var loginError: String?

    private let sampler = SystemSampler()
    private let push = WxPusher()
    private var files: LocalFiles?
    private var history: HistoryStore?
    private var rules = AlertRules()
    private var timer: Timer?
    private var activity: NSObjectProtocol?
    private var samplingTask: Task<Void, Never>?
    private var nextOperation: Task<Void, Never>?
    private var generation = 0
    private var observing: [AnyCancellable] = []
    private var startsNewSegment = true
    private var nextPrune = Date.distantPast
    private var dirtySamples: [Sample] = []
    private var dirtyIncidents: [UUID: Incident] = [:]
    private var isSendingNotice = false

    func start() {
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                        reason: "Minute-by-minute thermal monitoring")
        connectStorage()
        refreshLoginStatus()
        let workspace = NSWorkspace.shared.notificationCenter

        let sleepObserver = workspace.addObserver(forName: NSWorkspace.willSleepNotification,
                                                  object: NSWorkspace.shared, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pauseForSleep() }
        }
        let wakeObserver = workspace.addObserver(forName: NSWorkspace.didWakeNotification,
                                                 object: NSWorkspace.shared, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.resumeFromSleep() }
        }
        observing.append(AnyCancellable { workspace.removeObserver(sleepObserver) })
        observing.append(AnyCancellable { workspace.removeObserver(wakeObserver) })
        observing.append(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification).sink { [weak self] _ in
            let state = HeatState(ProcessInfo.processInfo.thermalState)
            let date = Date()
            Task { @MainActor in self?.thermalChanged(state, at: date) }
        })
        startTimer()
        collect()
    }

    func stop() {
        timer?.invalidate()
        cancelOperations()
        observing.removeAll()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        if let incident = rules.interrupt(at: Date()) { _ = persist(incidents: [incident]) }
    }

    func samples(since date: Date) -> [Sample] {
        do { return try history?.samples(since: date) ?? [] }
        catch { return [] }
    }

    func incidents() -> [Incident] {
        do { return try history?.incidents() ?? [] }
        catch { return [] }
    }

    func saveSPT(_ value: String) -> String? {
        let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.isEmpty || (cleaned.hasPrefix("SPT_") && cleaned.count > 4
            && cleaned.rangeOfCharacter(from: .whitespacesAndNewlines) == nil) else {
            return "请输入以 SPT_ 开头的推送令牌。"
        }
        do {
            if files == nil { files = try LocalFiles.standard() }
            try files?.saveSPT(cleaned)
            spt = cleaned
            pushTest = nil
            return nil
        } catch {
            return "无法保存 SPT，请检查应用数据目录的权限。"
        }
    }

    func testPush() {
        guard !spt.isEmpty, !isTestingPush else { return }
        let token = spt
        isTestingPush = true
        pushTest = "正在发送测试消息…"
        Task {
            let result = await push.send(.test(device: deviceName), spt: token)
            isTestingPush = false
            guard token == spt else { return }
            pushTest = [result.status.label, result.detail].compactMap { $0 }.joined(separator: " · ")
        }
    }

    func refreshLoginStatus() { loginStatus = SMAppService.mainApp.status }

    func setLaunchAtLogin(_ enabled: Bool) {
        loginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            loginError = "无法更新登录启动，请在系统设置的「登录项」中检查。"
        }
        refreshLoginStatus()
    }

    func openActivityMonitor() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
    }

    private var deviceName: String { Host.current().localizedName ?? "这台 Mac" }

    private func connectStorage() {
        guard history == nil else { return }
        do {
            if files == nil { files = try LocalFiles.standard() }
            guard let files else { return }
            spt = (try? files.loadSPT()) ?? ""
            let store = try HistoryStore(url: files.database)
            try store.closePreviousSession()
            history = store
            storageError = nil
        } catch {
            storageError = "暂时无法写入本机历史，将在下一次采样时重试。"
        }
    }

    private func startTimer() {
        timer?.invalidate()
        let newTimer = Timer(timeInterval: AlertRules.sampleInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.collect() }
        }
        newTimer.tolerance = 1
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer
    }

    private func collect(reset: Bool = false) {
        guard !sleeping, samplingTask == nil else { return }
        samplingTask = enqueue { monitor, currentGeneration in
            if reset { await monitor.sampler.reset() }
            let measurement = await monitor.sampler.measure()
            guard currentGeneration == monitor.generation else { return }
            monitor.samplingTask = nil
            monitor.apply(measurement)
        }
    }

    private func apply(_ measurement: SystemMeasurement) {
        var sample = measurement.sample
        if startsNewSegment { sample.startsNewSegment = true }
        let changes = rules.record(measurement, startsNewSegment: startsNewSegment)
        startsNewSegment = false
        if latest.map({ sample.date >= $0.date }) ?? true {
            heat = sample.heat
            latest = sample
        }
        let persisted = persist(sample: sample, incidents: changes)
        if persisted && sample.date >= nextPrune {
            do {
                try history?.prune(now: sample.date)
                nextPrune = sample.date.addingTimeInterval(86_400)
            } catch {
                storageError = "暂时无法清理过期历史。"
            }
        }
        if persisted { attemptPendingNotice() }
    }

    private func thermalChanged(_ state: HeatState, at date: Date) {
        guard !sleeping, latest.map({ date >= $0.date }) ?? true else { return }
        heat = state
        enqueue { monitor, currentGeneration in
            let snapshot = await monitor.sampler.thermalSnapshot(heat: state, at: date)
            guard currentGeneration == monitor.generation else { return }
            if let incident = monitor.rules.thermalChanged(snapshot), monitor.persist(incidents: [incident]) {
                monitor.attemptPendingNotice()
            }
        }
    }

    @discardableResult
    private func enqueue(_ action: @escaping @MainActor (Monitor, Int) async -> Void) -> Task<Void, Never> {
        let previous = nextOperation
        let currentGeneration = generation
        let operation = Task { [weak self] in
            await previous?.value
            guard let self, currentGeneration == generation else { return }
            await action(self, currentGeneration)
        }
        nextOperation = operation
        return operation
    }

    private func cancelOperations() {
        generation += 1
        nextOperation = nil
        samplingTask = nil
    }

    private func pauseForSleep() {
        sleeping = true
        timer?.invalidate()
        cancelOperations()
        if let incident = rules.interrupt(at: Date()) { _ = persist(incidents: [incident]) }
    }

    private func resumeFromSleep() {
        guard sleeping else { return }
        sleeping = false
        startsNewSegment = true
        startTimer()
        collect(reset: true)
    }

    @discardableResult
    private func persist(sample: Sample? = nil, incidents: [Incident]) -> Bool {
        if let sample { dirtySamples.append(sample) }
        for incident in incidents { dirtyIncidents[incident.id] = incident }
        connectStorage()
        guard let history else { return false }
        guard !dirtySamples.isEmpty || !dirtyIncidents.isEmpty else { return true }
        do {
            try history.record(samples: dirtySamples, incidents: Array(dirtyIncidents.values))
            dirtySamples.removeAll(keepingCapacity: true)
            dirtyIncidents.removeAll(keepingCapacity: true)
            storageError = nil
            revision += 1
            return true
        } catch {
            storageError = "暂时无法写入本机历史，将在下一次采样时重试。"
            return false
        }
    }

    private func attemptPendingNotice() {
        guard !sleeping, !isSendingNotice, let incident = rules.active,
              let notice = incident.notices.last(where: { [.queued, .offline, .unconfigured].contains($0.status) })
        else { return }

        guard !spt.isEmpty else {
            if notice.status != .unconfigured { _ = updateNotice(incident.id, notice.id, status: .unconfigured) }
            return
        }

        guard updateNotice(incident.id, notice.id, status: .sending) else {
            _ = updateNotice(incident.id, notice.id, status: notice.status, detail: notice.detail)
            return
        }

        isSendingNotice = true
        let token = spt
        let message = PushMessage(incident: incident, notice: notice, device: deviceName)
        Task {
            let result = await push.send(message, spt: token)
            let isStillActive = rules.active?.id == incident.id
            let hasUpgrade = isStillActive && rules.active?.notices.last?.id != notice.id
            var status = result.status
            if status == .offline && (!isStillActive || hasUpgrade) {
                status = hasUpgrade ? .superseded : .expired
            }
            _ = updateNotice(incident.id, notice.id, status: status, detail: result.detail)
            isSendingNotice = false
            if hasUpgrade { attemptPendingNotice() }
        }
    }

    private func updateNotice(_ incident: UUID, _ notice: UUID, status: PushStatus, detail: String? = nil) -> Bool {
        if let active = rules.updateNotice(in: incident, noticeID: notice, status: status, detail: detail) {
            return persist(incidents: [active])
        }
        if var stored = dirtyIncidents[incident] ?? (try? history?.incident(incident)) {
            stored.updateNotice(notice, status: status, detail: detail)
            return persist(incidents: [stored])
        }
        return false
    }
}
