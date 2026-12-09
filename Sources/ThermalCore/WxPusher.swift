import Foundation

public struct PushResult: Equatable, Sendable {
    public let status: PushStatus
    public let detail: String?
}

public struct PushMessage: Sendable {
    public let summary: String
    public let content: String

    public static func test(device: String) -> Self {
        Self(summary: "\(AppIdentity.displayName) · 测试", content: "\(device) 的 WxPusher 测试通知。")
    }

    public init(incident: Incident, notice: Notice, device: String) {
        let sample = incident.latest
        let minutes = max(0, Int(incident.duration / 60))
        var lines = [
            device,
            "异常开始 \(incident.startedAt.formatted(date: .abbreviated, time: .shortened))",
            minutes > 0 ? "已持续 \(minutes) 分钟" : "刚刚检测到",
            "系统热状态 \(sample.heat.label)",
        ]
        if let temperature = sample.temperature { lines.append("CPU 温度 \(temperature.roundedLabel)") }
        if let total = sample.totalCPU { lines.append("整机 CPU \(Int(total.rounded()))%") }
        if incident.includesCPU && incident.includesHeat { lines.append("同时发现 CPU 持续高负载") }
        lines.append(incident.cause)
        if let process = incident.likelyProcess {
            lines.append("PID \(process.id.pid) · 单核口径峰值 \(Int(process.process.percentage.rounded()))%")
        }
        lines.append("可在 Mac 的活动监视器里查看详细占用。")

        self.init(summary: "\(AppIdentity.displayName) · \(notice.level.title)", content: lines.joined(separator: "\n"))
    }

    private init(summary: String, content: String) {
        self.summary = summary
        self.content = content
    }
}

public struct WxPusher: Sendable {
    private static let endpoint = URL(string: "https://wxpusher.zjiecode.com/api/send/message/simple-push")!
    private let transport: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        self.init { try await session.data(for: $0) }
    }

    init(transport: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)) {
        self.transport = transport
    }

    public func send(_ message: PushMessage, spt: String) async -> PushResult {
        guard !spt.isEmpty else { return PushResult(status: .unconfigured, detail: nil) }
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload = Request(spt: spt, content: message.content, summary: message.summary)
        do {
            request.httpBody = try JSONEncoder().encode(payload)
            let (data, response) = try await transport(request)
            guard let http = response as? HTTPURLResponse else {
                return PushResult(status: .uncertain, detail: "接口响应无效")
            }
            guard (200..<300).contains(http.statusCode) else {
                let status: PushStatus = (400..<500).contains(http.statusCode) ? .rejected : .uncertain
                return PushResult(status: status, detail: "HTTP \(http.statusCode)")
            }

            guard let body = try? JSONDecoder().decode(Response.self, from: data) else {
                return PushResult(status: .uncertain, detail: "无法读取接口响应")
            }
            guard body.code == 1000, body.success != false else {
                return PushResult(status: .rejected, detail: "WxPusher 返回代码 \(body.code)，请检查 SPT 设置")
            }
            if let data = body.data, case .targets(let targets) = data {
                guard let target = targets.first else {
                    return PushResult(status: .rejected, detail: "WxPusher 未生成发送任务")
                }
                if let code = target.code, code != 1000 {
                    return PushResult(status: .rejected, detail: "WxPusher 收件人返回代码 \(code)")
                }
            }
            return PushResult(status: .accepted, detail: nil)
        } catch {
            if let urlError = error as? URLError {
                switch urlError.code {
                case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                    return PushResult(status: .offline, detail: "暂时无法连接 WxPusher")
                default:
                    return PushResult(status: .uncertain, detail: "连接中断或超时")
                }
            }
            return PushResult(status: .rejected, detail: "无法创建推送请求")
        }
    }

    private struct Request: Encodable {
        let spt: String
        let content: String
        let summary: String
        let contentType = 1
    }

    private struct Response: Decodable {
        struct Target: Decodable { let code: Int? }

        enum DataField: Decodable {
            case targets([Target]), other

            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                self = (try? container.decode([Target].self)).map(Self.targets) ?? .other
            }
        }

        let code: Int
        let success: Bool?
        let data: DataField?
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
