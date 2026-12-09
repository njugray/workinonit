import Foundation

// MARK: - Block Goose SQLite Reader (~/.local/share/goose/sessions/sessions.db)

public enum GooseSQLiteReader {
    public static func readObservations(
        dbURL: URL,
        since cutoff: Date,
        now: Date
    ) -> [SQLiteSessionObservation] {
        guard let db = ReadOnlySQLiteDatabase(path: dbURL.path),
              db.tableExists("sessions")
        else { return [] }

        let cols = db.columnNames(of: "sessions")
        guard let idCol = cols.contains("id") ? "id" : (cols.contains("session_id") ? "session_id" : nil) else {
            return []
        }

        let updatedCol = cols.contains("updated_at") ? "updated_at" : (cols.contains("created_at") ? "created_at" : nil)
        var selectCols = [idCol]
        if let updatedCol { selectCols.append(updatedCol) }
        for opt in [
            "working_dir", "cwd", "accumulated_input_tokens", "accumulated_output_tokens",
            "total_tokens", "input_tokens", "output_tokens", "cache_read_tokens", "cache_write_tokens",
        ] {
            if cols.contains(opt) { selectCols.append(opt) }
        }

        let orderClause = updatedCol.map { "ORDER BY \($0) DESC" } ?? "ORDER BY rowid DESC"
        let rows = db.query("SELECT \(selectCols.joined(separator: ", ")) FROM sessions \(orderClause) LIMIT 24;")
        guard !rows.isEmpty else { return [] }

        let ledgerTotals = queryUsageLedgerTotals(db: db)
        let hasMessages = db.tableExists("messages")
        let msgCols = hasMessages ? db.columnNames(of: "messages") : []
        let fallbackMod = ReadOnlySQLiteDatabase.latestModificationDate(forSQLiteFile: dbURL) ?? now

        var observations: [SQLiteSessionObservation] = []
        for row in rows {
            guard let sid = row.string(idCol), !sid.isEmpty else { continue }
            let updatedAt = updatedCol.flatMap { parseValueTimestamp(row.values[$0]) } ?? fallbackMod
            if updatedAt < cutoff { continue }

            let cwd = row.string("working_dir") ?? row.string("cwd")
            var kind: RawEventKind = .sessionStarted
            var sig = "goose:session:\(Int64(updatedAt.timeIntervalSince1970 * 1000))"

            if hasMessages, msgCols.contains("session_id") {
                let contentCol = msgCols.contains("content_json") ? "content_json" : (msgCols.contains("content") ? "content" : nil)
                let roleCol = msgCols.contains("role") ? "role" : nil
                if let contentCol {
                    let order = msgCols.contains("created_timestamp") ? "created_timestamp DESC, rowid DESC" : "rowid DESC"
                    var mSelect = ["rowid AS rid", contentCol]
                    if let roleCol { mSelect.append(roleCol) }
                    let mRows = db.query(
                        "SELECT \(mSelect.joined(separator: ", ")) FROM messages WHERE session_id = ? ORDER BY \(order) LIMIT 1;",
                        bindings: [.text(sid)]
                    )
                    if let latest = mRows.first {
                        let rid = latest.int64("rid") ?? 0
                        let role = (roleCol.flatMap { latest.string($0) } ?? "").lowercased()
                        let rawContent = latest.string(contentCol) ?? ""
                        let parsed = classifyGooseMessage(role: role, contentJSON: rawContent)
                        kind = parsed.kind
                        sig = "goose:m:\(rid):\(parsed.tag)"
                    }
                }
            }

            let ledgerTotal = ledgerTotals[sid] ?? 0
            let sessionTotal = sumPositive(row, [
                "accumulated_input_tokens", "accumulated_output_tokens",
                "input_tokens", "output_tokens", "cache_read_tokens", "cache_write_tokens",
            ])
            let explicitTotal = row.int64("total_tokens").flatMap { $0 > 0 ? UInt64($0) : nil } ?? 0
            let totalTokens = max(ledgerTotal, max(sessionTotal, explicitTotal))
            let tokenUsage: TokenUsageSample? = totalTokens > 0
                ? TokenUsageSample(tool: .goose, scopeKey: "goose:db:\(sid)", observedTotalTokens: totalTokens, timestamp: updatedAt)
                : nil

            let event = RawAgentEvent(
                key: CanonicalSessionKey(tool: .goose, nativeSessionID: sid),
                surface: .cli,
                kind: kind,
                projectPath: cwd,
                timestamp: updatedAt,
                signalOrigin: .passive
            )
            observations.append(SQLiteSessionObservation(event: event, signature: sig, tokenUsage: tokenUsage))
        }

        return observations
    }

    private static func classifyGooseMessage(role: String, contentJSON: String) -> (kind: RawEventKind, tag: String) {
        if let data = contentJSON.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data) {
            let items: [[String: Any]]
            if let arr = parsed as? [[String: Any]] {
                items = arr
            } else if let obj = parsed as? [String: Any] {
                items = [obj]
            } else {
                items = []
            }
            for item in items.reversed() {
                let type = (item["type"] as? String ?? "").lowercased()
                if type == "actionrequired" || type == "action_required" {
                    let payload = item["data"] as? [String: Any] ?? item
                    let dataType = (payload["type"] as? String ?? "").lowercased()
                    if dataType.contains("elicitation") {
                        return (.waitingInput, "elicitation")
                    }
                    let tool = PassiveLogParsers.firstNonEmptyString([payload["toolName"], payload["tool_name"], payload["name"]])
                    return (.waitingApproval(tool.map(PassiveLogParsers.classifyToolName)), "actionRequired")
                }
                if type == "toolrequest" || type == "tool_request" {
                    let toolCall = item["toolCall"] as? [String: Any]
                    let val = toolCall?["value"] as? [String: Any]
                    let name = PassiveLogParsers.firstNonEmptyString([val?["name"], item["name"]]) ?? ""
                    return (.toolStarted(PassiveLogParsers.classifyToolName(name)), "toolReq:\(name)")
                }
                if type == "toolresponse" || type == "tool_response" {
                    return (.toolCompleted, "toolResp")
                }
            }
        }
        if role == "user" {
            return (.turnStarted, "user")
        }
        if role == "assistant" {
            return (.turnCompleted, "assistant")
        }
        return (.sessionStarted, "other")
    }

    private static func queryUsageLedgerTotals(db: ReadOnlySQLiteDatabase) -> [String: UInt64] {
        guard db.tableExists("usage_ledger") else { return [:] }
        let cols = db.columnNames(of: "usage_ledger")
        guard cols.contains("session_id") else { return [:] }
        let tokenCols = [
            "input_tokens", "output_tokens", "cache_read_tokens", "cache_write_tokens", "reasoning_tokens",
        ].filter { cols.contains($0) }
        guard !tokenCols.isEmpty else { return [:] }

        let sums = tokenCols.map { "COALESCE(SUM(CASE WHEN \($0) > 0 THEN \($0) ELSE 0 END), 0) AS \($0)" }
        let rows = db.query("SELECT session_id, \(sums.joined(separator: ", ")) FROM usage_ledger GROUP BY session_id;")
        var result: [String: UInt64] = [:]
        for row in rows {
            guard let sid = row.string("session_id"), !sid.isEmpty else { continue }
            let total = sumPositive(row, tokenCols)
            if total > 0 { result[sid] = total }
        }
        return result
    }
}

// MARK: - Nous Hermes Agent SQLite Reader (~/.hermes/state.db + runtime/active_sessions.json)

public enum HermesSQLiteReader {
    public static func parseActivePIDs(data: Data) -> [String: Int32] {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return [:] }
        var map: [String: Int32] = [:]
        if let arr = json as? [[String: Any]] {
            for item in arr {
                if let sid = PassiveLogParsers.firstNonEmptyString([item["session_id"], item["sessionId"], item["id"]]),
                   let pid = (item["pid"] as? NSNumber)?.int32Value, pid > 0 {
                    map[sid] = pid
                }
            }
        } else if let dict = json as? [String: Any] {
            for (k, v) in dict {
                if let sub = v as? [String: Any], let pid = (sub["pid"] as? NSNumber)?.int32Value, pid > 0 {
                    map[k] = pid
                } else if let pid = (v as? NSNumber)?.int32Value, pid > 0 {
                    map[k] = pid
                }
            }
        }
        return map
    }

    public static func readObservations(
        dbURL: URL,
        activePIDs: [String: Int32] = [:],
        since cutoff: Date,
        now: Date,
        pidAlive: (Int32) -> Bool = { _ in true }
    ) -> [SQLiteSessionObservation] {
        guard let db = ReadOnlySQLiteDatabase(path: dbURL.path),
              db.tableExists("sessions")
        else { return [] }

        let cols = db.columnNames(of: "sessions")
        guard let idCol = cols.contains("id") ? "id" : (cols.contains("session_id") ? "session_id" : nil) else {
            return []
        }

        let updatedCol = ["last_activity_at", "updated_at", "started_at"].first { cols.contains($0) }
        var selectCols = [idCol]
        if let updatedCol { selectCols.append(updatedCol) }
        for opt in ["status", "cwd", "workspace", "input_tokens", "output_tokens", "cache_read_tokens", "cache_write_tokens"] {
            if cols.contains(opt) { selectCols.append(opt) }
        }

        let orderClause = updatedCol.map { "ORDER BY \($0) DESC" } ?? "ORDER BY rowid DESC"
        let rows = db.query("SELECT \(selectCols.joined(separator: ", ")) FROM sessions \(orderClause) LIMIT 24;")
        guard !rows.isEmpty else { return [] }

        let usageTotals = queryModelUsageTotals(db: db)
        let hasMessages = db.tableExists("messages")
        let msgCols = hasMessages ? db.columnNames(of: "messages") : []
        let fallbackMod = ReadOnlySQLiteDatabase.latestModificationDate(forSQLiteFile: dbURL) ?? now

        var observations: [SQLiteSessionObservation] = []
        for row in rows {
            guard let sid = row.string(idCol), !sid.isEmpty else { continue }
            let updatedAt = updatedCol.flatMap { parseValueTimestamp(row.values[$0]) } ?? fallbackMod
            if updatedAt < cutoff { continue }

            let pid = activePIDs[sid]
            let live = pid.map { pidAlive($0) }
            let rawStatus = (row.string("status") ?? "").lowercased()

            var kind: RawEventKind = .sessionStarted
            var sig = "hermes:\(rawStatus):\(Int64(updatedAt.timeIntervalSince1970 * 1000))"

            if rawStatus == "running" || rawStatus == "active" || rawStatus == "busy" {
                if live == false { continue }
                kind = .turnStarted
            } else if rawStatus == "error" || rawStatus == "failed" {
                kind = .turnFailed(.failed)
            } else if rawStatus == "completed" || rawStatus == "done" {
                kind = .turnCompleted
            } else if hasMessages, msgCols.contains("session_id"), msgCols.contains("role") {
                let mRows = db.query(
                    "SELECT rowid AS rid, role FROM messages WHERE session_id = ? ORDER BY rowid DESC LIMIT 1;",
                    bindings: [.text(sid)]
                )
                if let latest = mRows.first, let role = latest.string("role")?.lowercased() {
                    let rid = latest.int64("rid") ?? 0
                    if role == "user" || role == "tool" {
                        kind = .turnStarted
                        sig = "hermes:m:\(rid):\(role)"
                    } else if role == "assistant" {
                        kind = .turnCompleted
                        sig = "hermes:m:\(rid):done"
                    }
                }
            }

            let sessionSum = sumPositive(row, ["input_tokens", "output_tokens", "cache_read_tokens", "cache_write_tokens"])
            let totalTokens = max(usageTotals[sid] ?? 0, sessionSum)
            let tokenUsage: TokenUsageSample? = totalTokens > 0
                ? TokenUsageSample(tool: .hermes, scopeKey: "hermes:db:\(sid)", observedTotalTokens: totalTokens, timestamp: updatedAt)
                : nil

            let event = RawAgentEvent(
                key: CanonicalSessionKey(tool: .hermes, nativeSessionID: sid),
                surface: .cli,
                kind: kind,
                projectPath: row.string("cwd") ?? row.string("workspace"),
                timestamp: updatedAt,
                signalOrigin: .passive,
                hasLiveProcessHandle: live
            )
            observations.append(SQLiteSessionObservation(
                event: event,
                signature: "\(sig):live:\(live.map(String.init) ?? "nil")",
                ownerPID: live == true ? pid : nil,
                tokenUsage: tokenUsage
            ))
        }
        return observations
    }

    private static func queryModelUsageTotals(db: ReadOnlySQLiteDatabase) -> [String: UInt64] {
        guard db.tableExists("session_model_usage") else { return [:] }
        let cols = db.columnNames(of: "session_model_usage")
        guard cols.contains("session_id") else { return [:] }
        let tokenCols = [
            "input_tokens", "output_tokens", "cache_read_tokens", "cache_write_tokens", "reasoning_tokens",
        ].filter { cols.contains($0) }
        guard !tokenCols.isEmpty else { return [:] }

        let sums = tokenCols.map { "COALESCE(SUM(CASE WHEN \($0) > 0 THEN \($0) ELSE 0 END), 0) AS \($0)" }
        let rows = db.query("SELECT session_id, \(sums.joined(separator: ", ")) FROM session_model_usage GROUP BY session_id;")
        var result: [String: UInt64] = [:]
        for row in rows {
            guard let sid = row.string("session_id"), !sid.isEmpty else { continue }
            let total = sumPositive(row, tokenCols)
            if total > 0 { result[sid] = total }
        }
        return result
    }
}

// MARK: - Cognition Devin CLI SQLite Reader (~/.local/share/devin/cli/sessions.db)

public enum DevinSQLiteReader {
    public static func readObservations(
        dbURL: URL,
        since cutoff: Date,
        now: Date
    ) -> [SQLiteSessionObservation] {
        guard let db = ReadOnlySQLiteDatabase(path: dbURL.path),
              db.tableExists("sessions")
        else { return [] }

        let cols = db.columnNames(of: "sessions")
        guard let idCol = cols.contains("id") ? "id" : (cols.contains("session_id") ? "session_id" : nil) else {
            return []
        }

        let updatedCol = ["updated_at", "last_updated_at", "created_at"].first { cols.contains($0) }
        var selectCols = [idCol]
        if let updatedCol { selectCols.append(updatedCol) }
        for opt in ["status", "state", "cwd", "workspace", "input_tokens", "output_tokens", "cache_read_tokens", "cache_creation_tokens"] {
            if cols.contains(opt) { selectCols.append(opt) }
        }

        let orderClause = updatedCol.map { "ORDER BY \($0) DESC" } ?? "ORDER BY rowid DESC"
        let rows = db.query("SELECT \(selectCols.joined(separator: ", ")) FROM sessions \(orderClause) LIMIT 24;")
        let fallbackMod = ReadOnlySQLiteDatabase.latestModificationDate(forSQLiteFile: dbURL) ?? now

        var observations: [SQLiteSessionObservation] = []
        for row in rows {
            guard let sid = row.string(idCol), !sid.isEmpty else { continue }
            let updatedAt = updatedCol.flatMap { parseValueTimestamp(row.values[$0]) } ?? fallbackMod
            if updatedAt < cutoff { continue }

            let status = (row.string("status") ?? row.string("state") ?? "").lowercased()
            let kind: RawEventKind
            switch status {
            case "waiting", "waiting_approval", "needs_approval":
                kind = .waitingApproval(nil)
            case "waiting_input":
                kind = .waitingInput
            case "running", "active", "working", "in_progress":
                kind = .turnStarted
            case "completed", "finished", "done":
                kind = .turnCompleted
            case "failed", "error":
                kind = .turnFailed(.failed)
            case "cancelled", "canceled", "aborted":
                kind = .turnFailed(.interrupted)
            default:
                kind = .sessionStarted
            }

            let totalTokens = sumPositive(row, ["input_tokens", "output_tokens", "cache_read_tokens", "cache_creation_tokens"])
            let tokenUsage: TokenUsageSample? = totalTokens > 0
                ? TokenUsageSample(tool: .devin, scopeKey: "devin:db:\(sid)", observedTotalTokens: totalTokens, timestamp: updatedAt)
                : nil

            let event = RawAgentEvent(
                key: CanonicalSessionKey(tool: .devin, nativeSessionID: sid),
                surface: .cli,
                kind: kind,
                projectPath: row.string("cwd") ?? row.string("workspace"),
                timestamp: updatedAt,
                signalOrigin: .passive
            )
            observations.append(SQLiteSessionObservation(
                event: event,
                signature: "devin:\(status):\(Int64(updatedAt.timeIntervalSince1970 * 1000))",
                tokenUsage: tokenUsage
            ))
        }
        return observations
    }
}

// MARK: - OpenClaw Read-Only SQLite Reader (~/.openclaw/state/openclaw.sqlite & agents/*/agent/openclaw-agent.sqlite)

public enum OpenClawSQLiteReader {
    public static func readApprovalObservations(
        stateDBURL: URL,
        since cutoff: Date,
        now: Date
    ) -> [SQLiteSessionObservation] {
        guard let db = ReadOnlySQLiteDatabase(path: stateDBURL.path),
              db.tableExists("operator_approvals")
        else { return [] }

        let cols = db.columnNames(of: "operator_approvals")
        guard let idCol = cols.contains("id") ? "id" : (cols.contains("approval_id") ? "approval_id" : nil),
              cols.contains("status")
        else { return [] }

        let sidCol = ["session_id", "session_key", "agent_id"].first { cols.contains($0) }
        let toolCol = ["tool_name", "tool", "action"].first { cols.contains($0) }
        let tsCol = ["updated_at", "created_at"].first { cols.contains($0) }

        var selectCols = [idCol, "status"]
        if let sidCol { selectCols.append(sidCol) }
        if let toolCol { selectCols.append(toolCol) }
        if let tsCol { selectCols.append(tsCol) }

        let rows = db.query("""
        SELECT \(selectCols.joined(separator: ", "))
        FROM operator_approvals
        WHERE LOWER(status) IN ('pending', 'open', 'requested')
        ORDER BY rowid DESC
        LIMIT 24;
        """)
        let fallbackMod = ReadOnlySQLiteDatabase.latestModificationDate(forSQLiteFile: stateDBURL) ?? now

        var observations: [SQLiteSessionObservation] = []
        for row in rows {
            guard let approvalID = row.string(idCol), !approvalID.isEmpty else { continue }
            let ts = tsCol.flatMap { parseValueTimestamp(row.values[$0]) } ?? fallbackMod
            if ts < cutoff { continue }

            let sid = sidCol.flatMap { row.string($0) }.flatMap { $0.isEmpty ? nil : $0 } ?? "approval-\(approvalID)"
            let tool = toolCol.flatMap { row.string($0) }.map(PassiveLogParsers.classifyToolName)
            let event = RawAgentEvent(
                key: CanonicalSessionKey(tool: .openclaw, nativeSessionID: sid),
                surface: .cli,
                kind: .waitingApproval(tool),
                timestamp: ts,
                signalOrigin: .passive
            )
            observations.append(SQLiteSessionObservation(
                event: event,
                signature: "openclaw:approval:\(approvalID)"
            ))
        }
        return observations
    }

    public static func readAgentObservations(
        agentDBURL: URL,
        since cutoff: Date,
        now: Date
    ) -> [SQLiteSessionObservation] {
        guard let db = ReadOnlySQLiteDatabase(path: agentDBURL.path) else { return [] }
        let table = db.tableExists("session_nodes") ? "session_nodes" : (db.tableExists("sessions") ? "sessions" : nil)
        guard let table else { return [] }

        let cols = db.columnNames(of: table)
        guard let idCol = ["session_id", "id", "session_key"].first(where: { cols.contains($0) }) else {
            return []
        }

        let tsCol = ["updated_at", "updated_at_ms", "last_activity_at", "created_at"].first { cols.contains($0) }
        var selectCols = [idCol]
        if let tsCol { selectCols.append(tsCol) }
        for opt in [
            "status", "state", "cwd", "workspace",
            "input_tokens", "output_tokens", "cache_read_tokens", "cache_write_tokens", "total_tokens",
        ] {
            if cols.contains(opt) { selectCols.append(opt) }
        }

        let orderClause = tsCol.map { "ORDER BY \($0) DESC" } ?? "ORDER BY rowid DESC"
        let rows = db.query("SELECT \(selectCols.joined(separator: ", ")) FROM \(table) \(orderClause) LIMIT 24;")
        let fallbackMod = ReadOnlySQLiteDatabase.latestModificationDate(forSQLiteFile: agentDBURL) ?? now

        var observations: [SQLiteSessionObservation] = []
        for row in rows {
            guard let sid = row.string(idCol), !sid.isEmpty else { continue }
            let ts = tsCol.flatMap { parseValueTimestamp(row.values[$0]) } ?? fallbackMod
            if ts < cutoff { continue }

            let status = (row.string("status") ?? row.string("state") ?? "").lowercased()
            let kind: RawEventKind
            switch status {
            case "waiting_approval", "pending_approval":
                kind = .waitingApproval(nil)
            case "waiting", "waiting_input":
                kind = .waitingInput
            case "running", "active", "working", "streaming":
                kind = .turnStarted
            case "completed", "done", "idle":
                kind = .turnCompleted
            case "error", "failed":
                kind = .turnFailed(.failed)
            case "aborted", "cancelled", "canceled":
                kind = .turnFailed(.interrupted)
            default:
                kind = .sessionStarted
            }

            let sum = sumPositive(row, ["input_tokens", "output_tokens", "cache_read_tokens", "cache_write_tokens"])
            let explicit = row.int64("total_tokens").flatMap { $0 > 0 ? UInt64($0) : nil } ?? 0
            let total = max(sum, explicit)
            let tokenUsage: TokenUsageSample? = total > 0
                ? TokenUsageSample(tool: .openclaw, scopeKey: "openclaw:db:\(sid)", observedTotalTokens: total, timestamp: ts)
                : nil

            let event = RawAgentEvent(
                key: CanonicalSessionKey(tool: .openclaw, nativeSessionID: sid),
                surface: .cli,
                kind: kind,
                projectPath: row.string("cwd") ?? row.string("workspace"),
                timestamp: ts,
                signalOrigin: .passive
            )
            observations.append(SQLiteSessionObservation(
                event: event,
                signature: "openclaw:\(status):\(Int64(ts.timeIntervalSince1970 * 1000))",
                tokenUsage: tokenUsage
            ))
        }
        return observations
    }
}

// MARK: - Charm Crush Project Registry Discovery (~/.local/share/crush/projects.json)

public enum CrushProjectsDiscovery {
    public static func discoverDatabaseURLs(fromProjectsJSON url: URL) -> [URL] {
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data)
        else { return [] }

        var paths: [String] = []
        if let dict = json as? [String: Any] {
            if let list = dict["projects"] as? [[String: Any]] {
                for item in list {
                    if let p = PassiveLogParsers.firstNonEmptyString([item["path"], item["root"], item["dir"]]) {
                        paths.append(p)
                    }
                }
            } else if let list = dict["projects"] as? [String] {
                paths.append(contentsOf: list)
            } else {
                for (k, v) in dict {
                    if k.hasPrefix("/") { paths.append(k) }
                    if let sub = v as? [String: Any],
                       let p = PassiveLogParsers.firstNonEmptyString([sub["path"], sub["data_dir"]]) {
                        paths.append(p)
                    }
                }
            }
        } else if let arr = json as? [[String: Any]] {
            for item in arr {
                if let p = PassiveLogParsers.firstNonEmptyString([item["path"], item["root"], item["dir"]]) {
                    paths.append(p)
                }
            }
        } else if let arr = json as? [String] {
            paths.append(contentsOf: arr)
        }

        var dbs: [URL] = []
        var seen: Set<String> = []
        for raw in paths {
            let dbURL: URL
            if raw.hasSuffix(".db") {
                dbURL = URL(fileURLWithPath: raw)
            } else {
                dbURL = URL(fileURLWithPath: raw, isDirectory: true).appendingPathComponent(".crush/crush.db")
            }
            let std = dbURL.resolvingSymlinksInPath().standardizedFileURL
            if seen.insert(std.path).inserted {
                dbs.append(std)
            }
        }
        return dbs
    }
}

// MARK: - Internal SQLite Helpers

private func sumPositive(_ row: SQLiteRow, _ cols: [String]) -> UInt64 {
    var total: UInt64 = 0
    for col in cols {
        if let v = row.int64(col), v > 0 {
            total = total &+ UInt64(v)
        }
    }
    return total
}

private func parseValueTimestamp(_ val: SQLiteValue?) -> Date? {
    guard let val else { return nil }
    switch val {
    case .integer(let v):
        return PassiveLogParsers.parseEpochTimestamp(v)
    case .double(let d):
        return PassiveLogParsers.parseEpochTimestamp(d)
    case .text(let s):
        return PassiveLogParsers.parseEpochTimestamp(s)
    case .null:
        return nil
    }
}
