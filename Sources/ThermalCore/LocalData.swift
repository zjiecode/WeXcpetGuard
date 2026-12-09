import Foundation
import SQLite3

public struct LocalFiles {
    public let folder: URL
    public var database: URL { folder.appendingPathComponent("history.sqlite3") }
    private var settings: URL { folder.appendingPathComponent("push.json") }

    public init(folder: URL) throws {
        self.folder = folder
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    }

    public static func standard() throws -> Self {
        let support = try FileManager.default.url(for: .applicationSupportDirectory,
                                                  in: .userDomainMask, appropriateFor: nil, create: true)
        // Keep the original data location when updating from ThermalWatch.
        return try Self(folder: support.appendingPathComponent("ThermalWatch", isDirectory: true))
    }

    public func loadSPT() throws -> String {
        if !FileManager.default.fileExists(atPath: settings.path) { return "" }
        return try JSONDecoder().decode(PushSettings.self, from: Data(contentsOf: settings)).spt
    }

    public func saveSPT(_ spt: String) throws {
        let data = try JSONEncoder().encode(PushSettings(spt: spt))
        try data.write(to: settings, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settings.path)
    }

    private struct PushSettings: Codable {
        let spt: String
    }
}

public final class HistoryStore {
    private enum Value {
        case number(Double), text(String), blob(Data), null
    }

    private let connection: OpaquePointer
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(url: URL) throws {
        var database: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard result == SQLITE_OK, let database else {
            if let database { sqlite3_close(database) }
            throw DatabaseError(code: result)
        }
        connection = database
        sqlite3_busy_timeout(connection, 500)
        try run("""
            CREATE TABLE IF NOT EXISTS samples (
                time REAL PRIMARY KEY,
                payload BLOB NOT NULL
            )
            """)
        try run("""
            CREATE TABLE IF NOT EXISTS incidents (
                id TEXT PRIMARY KEY,
                started REAL NOT NULL,
                ended REAL,
                payload BLOB NOT NULL
            )
            """)
        try run("CREATE INDEX IF NOT EXISTS incident_times ON incidents (started DESC)")
    }

    deinit { sqlite3_close(connection) }

    public func record(samples: [Sample] = [], incidents: [Incident]) throws {
        try run("BEGIN IMMEDIATE")
        do {
            for sample in samples {
                try run("INSERT OR REPLACE INTO samples VALUES (?, ?)",
                        [.number(sample.date.timeIntervalSince1970), .blob(try encoder.encode(sample))])
            }
            for incident in incidents {
                try run("""
                    INSERT INTO incidents VALUES (?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET ended = excluded.ended, payload = excluded.payload
                    """, [
                        .text(incident.id.uuidString),
                        .number(incident.startedAt.timeIntervalSince1970),
                        incident.endedAt.map { .number($0.timeIntervalSince1970) } ?? .null,
                        .blob(try encoder.encode(incident)),
                    ])
            }
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    public func samples(since date: Date) throws -> [Sample] {
        try read("SELECT payload FROM samples WHERE time >= ? ORDER BY time", [.number(date.timeIntervalSince1970)])
    }

    public func incidents() throws -> [Incident] {
        try read("SELECT payload FROM incidents ORDER BY started DESC")
    }

    public func incident(_ id: UUID) throws -> Incident? {
        let incidents: [Incident] = try read("SELECT payload FROM incidents WHERE id = ?", [.text(id.uuidString)])
        return incidents.first
    }

    public func closePreviousSession() throws {
        var events = try incidents()
        var changes: [Incident] = []
        for index in events.indices {
            let inFlight = events[index].notices.filter { $0.status == .sending }
            if events[index].endedAt == nil {
                events[index].close(at: events[index].latest.date, interrupted: true)
            } else if inFlight.isEmpty {
                continue
            }
            for notice in inFlight {
                events[index].updateNotice(notice.id, status: .uncertain, detail: "应用在发送期间退出")
            }
            changes.append(events[index])
        }
        if !changes.isEmpty { try record(incidents: changes) }
    }

    public func prune(now: Date = Date()) throws {
        let cutoff = Value.number(now.addingTimeInterval(-30 * 86_400).timeIntervalSince1970)
        try run("DELETE FROM samples WHERE time < ?", [cutoff])
        try run("DELETE FROM incidents WHERE ended < ?", [cutoff])
    }

    private func run(_ sql: String, _ values: [Value] = []) throws {
        try withStatement(sql, values) { statement in
            let code = sqlite3_step(statement)
            guard code == SQLITE_DONE else { throw DatabaseError(code: code) }
        }
    }

    private func read<Row: Decodable>(_ sql: String, _ values: [Value] = []) throws -> [Row] {
        try withStatement(sql, values) { statement in
            var rows: [Row] = []
            while true {
                let code = sqlite3_step(statement)
                if code == SQLITE_DONE { return rows }
                guard code == SQLITE_ROW, let bytes = sqlite3_column_blob(statement, 0) else {
                    throw DatabaseError(code: code)
                }
                let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
                rows.append(try decoder.decode(Row.self, from: data))
            }
        }
    }

    private func withStatement<T>(_ sql: String, _ values: [Value], action: (OpaquePointer) throws -> T) throws -> T {
        var statement: OpaquePointer?
        let preparation = sqlite3_prepare_v2(connection, sql, -1, &statement, nil)
        guard preparation == SQLITE_OK, let statement else { throw DatabaseError(code: preparation) }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let code: Int32
            switch value {
            case .number(let number): code = sqlite3_bind_double(statement, index, number)
            case .text(let text): code = sqlite3_bind_text(statement, index, text, -1, transient)
            case .blob(let data):
                code = data.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), transient) }
            case .null: code = sqlite3_bind_null(statement, index)
            }
            guard code == SQLITE_OK else { throw DatabaseError(code: code) }
        }
        return try action(statement)
    }

    private struct DatabaseError: Error {
        let code: Int32
    }
}
