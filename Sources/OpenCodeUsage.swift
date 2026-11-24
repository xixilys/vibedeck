import Foundation
import SQLite3

/// opencode（v1.18+）把每个 assistant 回合的用量写进自己的 SQLite 库，国产模型（deepseek / glm / kimi …）
/// 也在这里，所以这是把它们算进统计的唯一来源。
///
/// 读法：只读打开、一次读全部 assistant 行、整表重建。不做增量游标 —— 实测 message 表的活数据只有
/// 十几 MB，全量重读比「游标 + 重叠窗口」更便宜；而且 message 行是流式写入的，`time_updated` 可以比
/// `time_created` 晚好几个小时才定稿，任何固定的重叠窗口都会漏掉最后的 token 值。
enum OpenCodeUsage {
    /// 一行 assistant 用量。字段名对齐 opencode 的 data JSON。
    struct Row: Equatable {
        var id: String
        var session: String?
        var provider: String
        var model: String
        /// time_created，毫秒 → 秒
        var createdAt: TimeInterval
        var input: Int64
        var output: Int64
        var reasoning: Int64
        var cacheRead: Int64
        var cacheWrite: Int64
        /// created → completed，秒；旧采集器/未完成消息缺失。
        var seconds: Double? = nil
    }

    /// 口径与 Claude / Codex 一致：ctx 是「全部输入」（新鲜 + 缓存读 + 缓存写），out 含思考。
    /// opencode 的 total = input + output + reasoning + cache.read + cache.write，
    /// 映射后 tokenTotal = ctx + out 正好等于它。
    static func totals(_ row: Row) -> UsageHistory.ModelTotals {
        UsageHistory.ModelTotals(
            ctx: row.input + row.cacheRead + row.cacheWrite,
            cacheRead: row.cacheRead,
            cacheWrite: row.cacheWrite,
            out: row.output + row.reasoning,
            think: row.reasoning)
    }

    /// 纯函数：把行映射成记录表，键 = 消息 id（重复读不会重复计数）。
    static func records(rows: [Row], source: String = "OpenCode") -> [String: UsageHistory.Record] {
        var out: [String: UsageHistory.Record] = [:]
        for row in rows where !row.id.isEmpty {
            out[row.id] = UsageHistory.Record(
                id: row.id,
                source: source,
                timestamp: row.createdAt,
                model: row.model.isEmpty ? "?" : row.model,
                usage: totals(row),
                session: row.session,
                timing: row.seconds.flatMap { seconds in
                    PerformanceTiming.estimated(output: totals(row).out, seconds: seconds) == nil ? nil : PerformanceTiming(seconds: seconds)
                })
        }
        return out
    }

    /// `$XDG_DATA_HOME/opencode/opencode.db`，否则 `~/.local/share/opencode/opencode.db`。
    static func databasePath(home: String) -> String {
        let xdg = (ProcessInfo.processInfo.environment["XDG_DATA_HOME"] ?? "").trimmingCharacters(in: .whitespaces)
        return xdg.isEmpty ? "\(home)/.local/share/opencode/opencode.db" : "\(xdg)/opencode/opencode.db"
    }

    /// 只读打开并整表读一遍。读失败返回 nil（调用方保留上次快照，绝不拿空表覆盖）；
    /// 库不存在或没有 assistant 行则返回空表。
    static func read(dbPath: String) -> [String: UsageHistory.Record]? {
        guard FileManager.default.fileExists(atPath: dbPath) else { return [:] }
        var handle: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db = handle else {
            if let handle { sqlite3_close(handle) }
            return nil
        }
        defer { sqlite3_close(db) }
        // WAL 模式下读不挡写、写不挡读；偶发的 SQLITE_BUSY 交给 busy_timeout 重试，仍失败就下轮再来。
        sqlite3_busy_timeout(db, 4000)
        // Older opencode keeps assistant rows in `message`; v1.2x moved them to `session_message`
        // (a migrated superset with the same ids). Read both and let the newer table win per id.
        let legacy = """
        SELECT id, time_created, session_id,
               json_extract(data,'$.modelID'), json_extract(data,'$.providerID'),
               json_extract(data,'$.tokens.input'), json_extract(data,'$.tokens.output'),
               json_extract(data,'$.tokens.reasoning'), json_extract(data,'$.tokens.cache.read'),
               json_extract(data,'$.tokens.cache.write'),
               (json_extract(data,'$.time.completed') - json_extract(data,'$.time.created')) / 1000.0
        FROM message
        WHERE json_extract(data,'$.role')='assistant' AND json_extract(data,'$.tokens') IS NOT NULL
        """
        let current = """
        SELECT id, time_created, session_id,
               json_extract(data,'$.model.id'), json_extract(data,'$.model.providerID'),
               json_extract(data,'$.tokens.input'), json_extract(data,'$.tokens.output'),
               json_extract(data,'$.tokens.reasoning'), json_extract(data,'$.tokens.cache.read'),
               json_extract(data,'$.tokens.cache.write'),
               (json_extract(data,'$.time.completed') - json_extract(data,'$.time.created')) / 1000.0
        FROM session_message
        WHERE type='assistant' AND json_extract(data,'$.tokens') IS NOT NULL
        """
        var byID: [String: Row] = [:]
        for (table, sql) in [("message", legacy), ("session_message", current)] where hasTable(db, table) {
            guard let rows = query(db, sql) else { return nil }
            for row in rows { byID[row.id] = row }
        }
        return records(rows: Array(byID.values))
    }

    private static func hasTable(_ db: OpaquePointer, _ name: String) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", -1, &stmt, nil) == SQLITE_OK, let prepared = stmt else { return false }
        defer { sqlite3_finalize(prepared) }
        sqlite3_bind_text(prepared, 1, name, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        return sqlite3_step(prepared) == SQLITE_ROW
    }

    /// nil = the query failed midway; never hand back half a table.
    private static func query(_ db: OpaquePointer, _ sql: String) -> [Row]? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let prepared = stmt else { return nil }
        defer { sqlite3_finalize(prepared) }
        var rows: [Row] = []
        var step = sqlite3_step(prepared)
        while step == SQLITE_ROW {
            autoreleasepool {
                guard let idText = sqlite3_column_text(prepared, 0) else { return }
                func text(_ index: Int32) -> String? {
                    guard let raw = sqlite3_column_text(prepared, index) else { return nil }
                    return String(cString: raw)
                }
                func count(_ index: Int32) -> Int64 { max(0, sqlite3_column_int64(prepared, index)) }
                rows.append(Row(
                    id: String(cString: idText),
                    session: text(2),
                    provider: text(4) ?? "",
                    model: text(3) ?? "",
                    createdAt: Double(sqlite3_column_int64(prepared, 1)) / 1000.0,
                    input: count(5), output: count(6), reasoning: count(7),
                    cacheRead: count(8), cacheWrite: count(9),
                    seconds: sqlite3_column_type(prepared, 10) == SQLITE_NULL ? nil : sqlite3_column_double(prepared, 10)))
            }
            step = sqlite3_step(prepared)
        }
        return step == SQLITE_DONE ? rows : nil
    }

    /// First streamed output of recent assistant replies (`time.streamed − time.created`), as turn samples.
    /// Only the v2 table records `streamed`; older databases simply yield none.
    static func latencies(dbPath: String, since: TimeInterval, source: String = "OpenCode") -> [TurnLatencySample] {
        var handle: OpaquePointer?
        guard FileManager.default.fileExists(atPath: dbPath),
              sqlite3_open_v2(dbPath, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db = handle else {
            if let handle { sqlite3_close(handle) }
            return []
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 4000)
        guard hasTable(db, "session_message") else { return [] }
        let sql = """
        SELECT id, json_extract(data,'$.time.created'), json_extract(data,'$.time.streamed'),
               json_extract(data,'$.model.id'), json_extract(data,'$.error') IS NOT NULL
        FROM session_message
        WHERE type='assistant' AND time_created >= ? AND json_extract(data,'$.time.streamed') IS NOT NULL
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let prepared = stmt else { return [] }
        defer { sqlite3_finalize(prepared) }
        sqlite3_bind_int64(prepared, 1, Int64(since * 1000))
        var samples: [TurnLatencySample] = []
        while sqlite3_step(prepared) == SQLITE_ROW {
            guard let id = sqlite3_column_text(prepared, 0) else { continue }
            let created = sqlite3_column_double(prepared, 1), streamed = sqlite3_column_double(prepared, 2)
            guard created > 0, streamed >= created else { continue }
            let model = sqlite3_column_text(prepared, 3).map { String(cString: $0) }
            samples.append(TurnLatencySample(turnID: String(cString: id), source: source, timestamp: streamed / 1000,
                                             milliseconds: streamed - created, startedAt: created / 1000, model: model,
                                             failed: sqlite3_column_int(prepared, 4) != 0))
        }
        return samples
    }
}

/// DeepSeek's DSH keeps per-session logs zstd-compressed, but its cost meter also writes a plain daily
/// ledger (`~/.dsh/storages/cost-meter/ledger.json`). That ledger is the readable source: one record per
/// day with fresh input, cache reads/writes, output and reasoning, plus the account balance it last saw.
enum DSHUsage {
    struct Balance: Equatable {
        var amount: Double
        var currency: String
        var asOf: TimeInterval
    }

    static func ledgerPath(home: String) -> String { "\(home)/.dsh/storages/cost-meter/ledger.json" }

    /// nil = unreadable (keep the previous snapshot); [:] = no ledger.
    static func read(path: String, model: String = "deepseek-flash", now: TimeInterval = Date().timeIntervalSince1970,
                     calendar: Calendar = .current) -> (records: [String: UsageHistory.Record], balance: Balance?)? {
        guard FileManager.default.fileExists(atPath: path) else { return ([:], nil) }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let modified = ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? now
        let formatter = DateFormatter()
        formatter.calendar = calendar; formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd"
        var records: [String: UsageHistory.Record] = [:]
        for (key, value) in root["days"] as? [String: Any] ?? [:] {
            guard let day = value as? [String: Any], let start = formatter.date(from: key)?.timeIntervalSince1970 else { continue }
            // A finished day sits at noon; today's running total sits at the ledger's last write.
            let end = start + 86_400
            let timestamp = now < end ? min(now, max(start, modified)) : start + 43_200
            // Newer ledgers split each day by "provider:model" with the cost DSH itself charged; older ones only
            // have day totals, which keep the fixed model and the price table.
            var parts: [(id: String, model: String, row: [String: Any], billed: UsageHistory.BilledCost?)] = []
            if let split = day["byProviderModel"] as? [String: Any], !split.isEmpty {
                for (name, raw) in split.sorted(by: { $0.key < $1.key }) {
                    guard let row = raw as? [String: Any] else { continue }
                    let bare = name.split(separator: ":", maxSplits: 1).last.map(String.init) ?? name
                    let cost: UsageHistory.BilledCost?
                    if let cny = (row["costCny"] as? NSNumber)?.doubleValue, cny.isFinite, cny >= 0 { cost = .init(value: cny, currency: "CNY") }
                    else if let usd = (row["cost"] as? NSNumber)?.doubleValue, usd.isFinite, usd >= 0 { cost = .init(value: usd, currency: "USD") }
                    else { cost = nil }
                    parts.append(("dsh:" + key + ":" + name, bare, row, cost))
                }
            } else {
                parts.append(("dsh:" + key, model, day, nil))
            }
            for part in parts {
                func count(_ name: String) -> Int64 { max(0, (part.row[name] as? NSNumber)?.int64Value ?? 0) }
                let input = count("input"), cacheRead = count("cacheRead"), cacheWrite = count("cacheWrite")
                let output = count("output"), reasoning = count("reasoning")
                guard input + cacheRead + cacheWrite + output + reasoning > 0 else { continue }
                var record = UsageHistory.Record(
                    id: part.id, source: "DSH", timestamp: timestamp, model: part.model,
                    usage: UsageHistory.ModelTotals(ctx: input + cacheRead + cacheWrite, cacheRead: cacheRead, cacheWrite: cacheWrite,
                                                    out: output + reasoning, think: reasoning),
                    session: "dsh:" + key)
                record.billed = part.billed
                records[part.id] = record
            }
        }
        var balance: Balance?
        if let ref = root["balanceRef"] as? [String: Any], let total = (ref["total"] as? NSNumber)?.doubleValue, total.isFinite {
            let at = ((ref["at"] as? NSNumber)?.doubleValue ?? 0) / 1000
            balance = Balance(amount: total, currency: (ref["currency"] as? String) ?? "CNY", asOf: at > 0 ? at : modified)
        }
        return (records, balance)
    }

    /// Reads recent local DSH session logs (`session.*.jsonl[.zstd]`) for days missing from `ledger.json`.
    static func sessionRecords(
        home: String,
        excludedDays: Set<String>,
        since: TimeInterval,
        calendar: Calendar = .current
    ) -> [String: UsageHistory.Record] {
        let root = "\(home)/.dsh/sessions"
        let fm = FileManager.default
        guard let projDirs = try? fm.contentsOfDirectory(atPath: root) else { return [:] }
        let zstdPath = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/usr/bin/zstd"].first { fm.isExecutableFile(atPath: $0) }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"

        func mtime(_ path: String) -> TimeInterval? {
            ((try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date)?.timeIntervalSince1970
        }
        func int64Val(_ raw: Any?) -> Int64 {
            max(0, (raw as? NSNumber)?.int64Value ?? 0)
        }
        func loadLines(_ path: String) -> [String] {
            if path.hasSuffix(".zstd") {
                guard let zstdPath else { return [] }
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: zstdPath)
                proc.arguments = ["-dcq", path]
                let pipe = Pipe()
                proc.standardOutput = pipe
                proc.standardError = FileHandle.nullDevice
                do { try proc.run() } catch { return [] }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                guard proc.terminationStatus == 0 else { return [] }
                return String(decoding: data, as: UTF8.self).components(separatedBy: .newlines)
            }
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return [] }
            return String(decoding: data, as: UTF8.self).components(separatedBy: .newlines)
        }

        var out: [String: UsageHistory.Record] = [:]
        for proj in projDirs {
            let projPath = "\(root)/\(proj)"
            guard let pMtime = mtime(projPath), pMtime > since,
                  let sessions = try? fm.contentsOfDirectory(atPath: projPath) else { continue }
            for session in sessions {
                let sessPath = "\(projPath)/\(session)"
                guard let sMtime = mtime(sessPath), sMtime > since,
                      let files = try? fm.contentsOfDirectory(atPath: sessPath) else { continue }
                for name in files where name.hasPrefix("session.") && (name.hasSuffix(".jsonl") || name.hasSuffix(".jsonl.zstd")) {
                    let fPath = "\(sessPath)/\(name)"
                    guard let fMtime = mtime(fPath), fMtime > since else { continue }
                    for line in loadLines(fPath) {
                        guard line.contains("\"assistant/message\""), line.contains("\"usage\""),
                              let data = line.data(using: .utf8),
                              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                              let dataObj = obj["data"] as? [String: Any],
                              let usage = dataObj["usage"] as? [String: Any],
                              let msg = dataObj["message"] as? [String: Any],
                              let rid = msg["id"] as? String, !rid.isEmpty,
                              let ms = (obj["time"] as? NSNumber)?.doubleValue, ms.isFinite else { continue }
                        let ts = ms / 1000.0
                        guard ts >= since else { continue }
                        let dayKey = formatter.string(from: Date(timeIntervalSince1970: ts))
                        if excludedDays.contains(dayKey) { continue }
                        let fresh = int64Val(usage["inputTokens"])
                        let cr = int64Val(usage["cacheReadTokens"])
                        let cw = int64Val(usage["cacheWriteTokens"])
                        let outp = int64Val(usage["outputTokens"])
                        let th = int64Val(usage["reasoningTokens"])
                        guard fresh + cr + cw + outp > 0 else { continue }
                        let srcObj = msg["source"] as? [String: Any]
                        let rawModel = (srcObj?["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
                        let model = rawModel.lowercased().hasPrefix("deepseek/") ? String(rawModel.dropFirst("deepseek/".count)) : rawModel
                        var rec = UsageHistory.Record(
                            id: "dsh:" + rid,
                            source: "DSH",
                            timestamp: ts,
                            model: model,
                            usage: UsageHistory.ModelTotals(ctx: fresh + cr + cw, cacheRead: cr, cacheWrite: cw, out: outp + th, think: th),
                            session: session
                        )
                        let lowerM = rawModel.lowercased()
                        if lowerM.hasSuffix("-free") || lowerM.contains(":free") || lowerM.contains("-free/") || lowerM.contains("zen-free") {
                            rec.billed = UsageHistory.BilledCost(value: 0, currency: "USD")
                        }
                        out[rec.id] = rec
                    }
                }
            }
        }
        return out
    }
}

/// Grok CLI (≥1.0.6x) writes per-turn usage, with xAI's own cost in USD ticks (1 USD = 1e10), to each
/// session's `usage.json`. One record per turn; ids are stable across rereads.
enum GrokUsage {
    static func records(path: String) -> [String: UsageHistory.Record] {
        guard let data = FileManager.default.contents(atPath: path),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
        let session = root["sessionId"] as? String ?? (path as NSString).deletingLastPathComponent
        var out: [String: UsageHistory.Record] = [:]
        for turn in root["turns"] as? [[String: Any]] ?? [] {
            guard let n = (turn["turnNumber"] as? NSNumber)?.intValue, let t = Fmt.parseISODate(turn["endedAt"] as? String) else { continue }
            func count(_ key: String) -> Int64 { max(0, (turn[key] as? NSNumber)?.int64Value ?? 0) }
            let input = count("inputTokens"), output = count("outputTokens")
            guard input + output > 0 else { continue }
            let id = "grok:\(session):\(n)"
            var record = UsageHistory.Record(
                id: id, source: "Grok", timestamp: t, model: turn["primaryModelId"] as? String ?? "?",
                usage: UsageHistory.ModelTotals(ctx: input, cacheRead: min(input, count("cachedReadTokens")),
                                                cacheWrite: count("cacheCreationTokens"), out: output,
                                                think: min(output, count("reasoningTokens"))),
                session: session)
            if let ticks = (turn["costUsdTicks"] as? NSNumber)?.doubleValue, ticks.isFinite, ticks >= 0 {
                record.billed = UsageHistory.BilledCost(value: ticks / 1e10, currency: "USD")
            }
            out[id] = record
        }
        return out
    }

    /// `~/.grok/sessions/<cwd>/<session>/usage.json`
    static func files(home: String) -> [String] {
        let root = "\(home)/.grok/sessions"
        let fm = FileManager.default
        var out: [String] = []
        for dir in (try? fm.contentsOfDirectory(atPath: root)) ?? [] {
            for sub in (try? fm.contentsOfDirectory(atPath: "\(root)/\(dir)")) ?? [] {
                let path = "\(root)/\(dir)/\(sub)/usage.json"
                if fm.fileExists(atPath: path) { out.append(path) }
            }
        }
        return out
    }
}

/// Antigravity (GUI + CLI) writes per-step telemetry to `<brain>/<convId>/.system_generated/logs/transcript.jsonl`.
/// Each model step carries `created_at`, `model`, `input_tokens`, `cache_read_tokens`, and `output_tokens`.
enum AgyUsage {
    private static let inputMarker = Data("\"input_tokens\"".utf8)
    private static let outputMarker = Data("\"output_tokens\"".utf8)

    static func files(home: String) -> [String] {
        let fm = FileManager.default
        var out: [String] = []
        for sub in [".gemini/antigravity/brain", ".gemini/antigravity-cli/brain"] {
            let root = "\(home)/\(sub)"
            guard let dirs = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for convId in dirs {
                let path = "\(root)/\(convId)/.system_generated/logs/transcript.jsonl"
                let url = URL(fileURLWithPath: path)
                guard fm.fileExists(atPath: path),
                      let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                out.append(path)
            }
        }
        return out.sorted()
    }

    static func records(path: String, source: String = "Antigravity") -> [String: UsageHistory.Record] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe), !data.isEmpty else { return [:] }
        let convId = URL(fileURLWithPath: path)
            .deletingLastPathComponent() // logs
            .deletingLastPathComponent() // .system_generated
            .deletingLastPathComponent() // <convId>
            .lastPathComponent
        var out: [String: UsageHistory.Record] = [:]
        for (lineIndex, rawLine) in data.split(separator: 0x0A, omittingEmptySubsequences: true).enumerated() {
            let line = Data(rawLine)
            guard line.range(of: inputMarker) != nil || line.range(of: outputMarker) != nil,
                  let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  let t = Fmt.parseISODate(o["created_at"] as? String) else { continue }
            func count(_ key: String) -> Int64 {
                guard let num = o[key] as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return 0 }
                return max(0, num.int64Value)
            }
            let input = count("input_tokens")
            let cacheRead = count("cache_read_tokens")
            let cacheWrite = count("cache_write_tokens")
            let output = count("output_tokens")
            let thinking = max(count("thinking_tokens"), count("reasoning_tokens"))
            guard input + cacheRead + cacheWrite + output + thinking > 0 else { continue }
            let stepIndex = (o["step_index"] as? NSNumber).flatMap {
                CFGetTypeID($0) != CFBooleanGetTypeID() ? $0.intValue : nil
            } ?? lineIndex
            let id = "agy:\(convId):\(stepIndex)"
            let rawModel = (o["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let model = rawModel.isEmpty ? "?" : rawModel
            let totals = UsageHistory.ModelTotals(
                ctx: input + cacheRead + cacheWrite,
                cacheRead: cacheRead,
                cacheWrite: cacheWrite,
                out: output + thinking,
                think: thinking
            )
            out[id] = UsageHistory.Record(
                id: id,
                source: source,
                timestamp: t,
                model: model,
                usage: totals,
                session: convId
            )
        }
        return out
    }
}
