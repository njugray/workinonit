import Foundation

public struct SQLiteSessionObservation: Sendable, Equatable {
    public let event: RawAgentEvent
    public let signature: String
    public let ownerPID: Int32?
    public let tokenUsage: TokenUsageSample?

    public init(
        event: RawAgentEvent,
        signature: String,
        ownerPID: Int32? = nil,
        tokenUsage: TokenUsageSample? = nil
    ) {
        self.event = event
        self.signature = signature
        self.ownerPID = ownerPID
        self.tokenUsage = tokenUsage
    }
}

// MARK: - Antigravity Conversation DB (~/.gemini/antigravity*/conversations/<uuid>.db)

public enum AntigravityConversationDBReader {
    public static func readObservation(
        dbURL: URL,
        conversationID: String,
        surface: AgentSurface,
        workspacePath: String?,
        now: Date
    ) -> SQLiteSessionObservation? {
        guard let db = ReadOnlySQLiteDatabase(path: dbURL.path) else { return nil }
        let rows = db.query("SELECT idx, step_type, status FROM steps ORDER BY idx DESC LIMIT 1;")
        guard let latest = rows.first,
              let idx = latest.int64("idx")
        else { return nil }

        let kind: RawEventKind?
        let sigStep: String
        let sigStatus: String

        if let stepType = latest.int64("step_type"),
           let status = latest.int64("status") {
            sigStep = "\(stepType)"
            sigStatus = "\(status)"
            switch status {
            case 9: // WAITING
                kind = .waitingApproval(nil)
            case 7: // ERROR
                kind = .turnFailed(.failed)
            case 6, 12: // CANCELED, INTERRUPTED
                kind = .turnFailed(.interrupted)
            case 2: // RUNNING
                switch stepType {
                case 23: // CHECKPOINT
                    kind = .compacting
                case 132: // GENERIC (tool execution step)
                    kind = .toolStarted(.other)
                default:
                    kind = .turnStarted
                }
            case 1: // PENDING
                kind = .turnStarted
            case 3: // DONE
                switch stepType {
                case 17: // ERROR_MESSAGE
                    kind = .turnFailed(.failed)
                case 15: // PLANNER_RESPONSE
                    kind = .turnCompleted
                case 132: // GENERIC tool finished
                    kind = .toolCompleted
                case 14: // USER_INPUT persisted
                    kind = .turnStarted
                default:
                    kind = nil
                }
            default:
                kind = stepType == 17 ? .turnFailed(.failed) : nil
            }
        } else if let rawStatus = latest.string("status")?.uppercased() {
            let rawStep = latest.string("step_type")?.uppercased() ?? ""
            sigStep = rawStep
            sigStatus = rawStatus
            if rawStatus.contains("WAITING") {
                kind = .waitingApproval(nil)
            } else if rawStatus.contains("ERROR") || rawStatus.contains("FAILED") {
                kind = .turnFailed(.failed)
            } else if rawStatus.contains("CANCEL") || rawStatus.contains("INTERRUPT") {
                kind = .turnFailed(.interrupted)
            } else if rawStatus.contains("RUNNING") {
                if rawStep.contains("CHECKPOINT") {
                    kind = .compacting
                } else if rawStep.contains("GENERIC") || rawStep.contains("TOOL") {
                    kind = .toolStarted(.other)
                } else {
                    kind = .turnStarted
                }
            } else if rawStatus.contains("PENDING") {
                kind = .turnStarted
            } else if rawStatus.contains("DONE") || rawStatus.contains("COMPLETE") {
                if rawStep.contains("ERROR") {
                    kind = .turnFailed(.failed)
                } else if rawStep.contains("PLANNER_RESPONSE") {
                    kind = .turnCompleted
                } else if rawStep.contains("GENERIC") || rawStep.contains("TOOL") {
                    kind = .toolCompleted
                } else if rawStep.contains("USER_INPUT") {
                    kind = .turnStarted
                } else {
                    kind = nil
                }
            } else {
                kind = rawStep.contains("ERROR") ? .turnFailed(.failed) : nil
            }
        } else {
            return nil
        }

        guard let resolvedKind = kind else { return nil }
        let timestamp = ReadOnlySQLiteDatabase.latestModificationDate(forSQLiteFile: dbURL) ?? now
        let key = CanonicalSessionKey(tool: .antigravity, nativeSessionID: conversationID)
        let event = RawAgentEvent(
            key: key,
            surface: surface,
            kind: resolvedKind,
            projectPath: workspacePath,
            timestamp: timestamp,
            signalOrigin: .passive
        )
        return SQLiteSessionObservation(
            event: event,
            signature: "agy:\(idx):\(sigStep):\(sigStatus)",
            ownerPID: nil
        )
    }
}

// MARK: - OpenCode SQLite Family (OpenCode v1/v2, Kilo Code, MiMo Code, ZCode)

public enum OpenCodeFamilySQLiteReader {
    public static func readObservations(
        dbURL: URL,
        tool: AgentToolKind,
        since cutoff: Date,
        now: Date,
        pidAlive: (Int32) -> Bool = { _ in true }
    ) -> [SQLiteSessionObservation] {
        guard let db = ReadOnlySQLiteDatabase(path: dbURL.path) else { return [] }
        if db.tableExists("session_v2") {
            return readV2Observations(db: db, dbURL: dbURL, tool: tool, since: cutoff, now: now)
        }
        if db.tableExists("session") {
            return readV1Observations(db: db, dbURL: dbURL, tool: tool, since: cutoff, now: now, pidAlive: pidAlive)
        }
        return []
    }

    private static func readV2Observations(
        db: ReadOnlySQLiteDatabase,
        dbURL: URL,
        tool: AgentToolKind,
        since cutoff: Date,
        now: Date
    ) -> [SQLiteSessionObservation] {
        let cols = db.columnNames(of: "session_v2")
        guard cols.contains("id"), cols.contains("time_updated") else { return [] }

        var selectCols = ["id", "time_updated"]
        for opt in [
            "directory", "time_busy", "time_idle", "idle_outcome", "time_compacting", "time_suspended",
            "tokens_input", "tokens_output", "tokens_reasoning", "tokens_cache_read", "tokens_cache_write",
        ] {
            if cols.contains(opt) { selectCols.append(opt) }
        }

        let cutoffMs = Int64(cutoff.timeIntervalSince1970 * 1000.0)
        let cutoffSec = Int64(cutoff.timeIntervalSince1970)
        let sql = """
        SELECT \(selectCols.joined(separator: ", "))
        FROM session_v2
        WHERE (time_updated >= ? OR (time_updated > 0 AND time_updated < 1000000000000 AND time_updated >= ?))
        ORDER BY time_updated DESC
        LIMIT 16;
        """
        let sessionRows = db.query(sql, bindings: [.integer(cutoffMs), .integer(cutoffSec)])
        guard !sessionRows.isEmpty else { return [] }

        let hasParts = db.tableExists("session_part")
        let fallbackMod = ReadOnlySQLiteDatabase.latestModificationDate(forSQLiteFile: dbURL) ?? now
        var observations: [SQLiteSessionObservation] = []

        for row in sessionRows {
            guard let sid = row.string("id"), !sid.isEmpty else { continue }
            let directory = row.string("directory")
            let timeBusy = row.int64("time_busy") ?? 0
            let timeIdle = row.int64("time_idle") ?? 0
            let timeCompacting = row.int64("time_compacting") ?? 0
            let timeSuspended = row.int64("time_suspended")
            let idleOutcome = row.string("idle_outcome")?.lowercased()
            let updatedAt = parseRowTimestamp(row.values["time_updated"]) ?? fallbackMod

            let resolvedKind: RawEventKind
            let sig: String

            if timeCompacting > 0 && timeCompacting >= timeIdle {
                resolvedKind = .compacting
                sig = "v2:compact:\(timeCompacting)"
            } else if timeSuspended != nil || timeBusy > timeIdle {
                if hasParts, let activePart = latestActiveV2Part(db: db, sessionID: sid) {
                    resolvedKind = activePart.kind
                    sig = "v2:part:\(activePart.signature)"
                } else {
                    resolvedKind = .turnStarted
                    sig = "v2:busy:\(timeBusy):\(timeSuspended ?? 0)"
                }
            } else {
                switch idleOutcome {
                case "failed":
                    resolvedKind = .turnFailed(.failed)
                case "interrupted":
                    resolvedKind = .turnFailed(.interrupted)
                case "succeeded":
                    resolvedKind = .turnCompleted
                default:
                    resolvedKind = timeIdle > 0 ? .turnCompleted : .sessionStarted
                }
                sig = "v2:idle:\(timeIdle):\(idleOutcome ?? "none")"
            }

            let totalTokens = sumSQLiteTokenColumns(row: row, columns: [
                "tokens_input", "tokens_output", "tokens_reasoning", "tokens_cache_read", "tokens_cache_write",
            ])
            let tokenUsage: TokenUsageSample? = totalTokens > 0
                ? TokenUsageSample(
                    tool: tool,
                    scopeKey: "\(tool.rawValue):db:\(sid)",
                    observedTotalTokens: totalTokens,
                    timestamp: updatedAt
                )
                : nil

            let event = RawAgentEvent(
                key: CanonicalSessionKey(tool: tool, nativeSessionID: sid),
                surface: .cli,
                kind: resolvedKind,
                projectPath: directory,
                timestamp: updatedAt,
                signalOrigin: .passive
            )
            observations.append(SQLiteSessionObservation(
                event: event,
                signature: sig,
                ownerPID: nil,
                tokenUsage: tokenUsage
            ))
        }

        return observations
    }

    private static func latestActiveV2Part(
        db: ReadOnlySQLiteDatabase,
        sessionID: String
    ) -> (kind: RawEventKind, signature: String)? {
        let partCols = db.columnNames(of: "session_part")
        guard partCols.contains("session_id"), partCols.contains("data") else { return nil }
        let idExpr = partCols.contains("id") ? "id" : "rowid AS id"
        let rows = db.query(
            "SELECT \(idExpr), data FROM session_part WHERE session_id = ? ORDER BY rowid DESC LIMIT 8;",
            bindings: [.text(sessionID)]
        )
        for row in rows {
            guard let rawData = row.string("data"),
                  let data = rawData.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            else { continue }
            let partID = row.string("id") ?? "0"
            let partType = (obj["type"] as? String ?? "").lowercased()
            if partType == "elicitation", obj["action"] == nil {
                return (.waitingInput, "elicitation:\(partID)")
            }
            if partType == "tool",
               let state = obj["state"] as? [String: Any],
               let status = (state["status"] as? String)?.lowercased(),
               status == "streaming" || status == "running" || status == "pending" {
                let toolName = (obj["tool"] as? String) ?? (state["tool"] as? String) ?? ""
                return (.toolStarted(PassiveLogParsers.classifyToolName(toolName)), "\(partID):\(status):\(toolName)")
            }
        }
        return nil
    }

    private static func readV1Observations(
        db: ReadOnlySQLiteDatabase,
        dbURL: URL,
        tool: AgentToolKind,
        since cutoff: Date,
        now: Date,
        pidAlive: (Int32) -> Bool
    ) -> [SQLiteSessionObservation] {
        let cols = db.columnNames(of: "session")
        guard cols.contains("id"), cols.contains("time_updated") else { return [] }

        var selectCols = ["id", "time_updated"]
        for opt in [
            "directory", "cwd", "workspace_root", "time_compacting", "last_outcome",
            "tokens_total", "tokens_input", "tokens_output", "tokens_reasoning", "tokens_cache_read", "tokens_cache_write",
        ] {
            if cols.contains(opt) { selectCols.append(opt) }
        }

        let hasSessionTokenCols = [
            "tokens_total", "tokens_input", "tokens_output", "tokens_reasoning", "tokens_cache_read", "tokens_cache_write",
        ].contains { cols.contains($0) }

        let cutoffMs = Int64(cutoff.timeIntervalSince1970 * 1000.0)
        let cutoffSec = Int64(cutoff.timeIntervalSince1970)
        let sql = """
        SELECT \(selectCols.joined(separator: ", "))
        FROM session
        WHERE (time_updated >= ? OR (time_updated > 0 AND time_updated < 1000000000000 AND time_updated >= ?))
        ORDER BY time_updated DESC
        LIMIT 16;
        """
        let sessionRows = db.query(sql, bindings: [.integer(cutoffMs), .integer(cutoffSec)])
        guard !sessionRows.isEmpty else { return [] }

        let turnUsageBySession: [String: UInt64] = (!hasSessionTokenCols && db.tableExists("turn_usage"))
            ? queryZCodeTurnUsageTotals(db: db)
            : [:]

        // ZCode ships `session_runtime_presence(session_id, process_id)` binding live PIDs.
        var presencePIDs: [String: [Int32]] = [:]
        if db.tableExists("session_runtime_presence") {
            let pCols = db.columnNames(of: "session_runtime_presence")
            if pCols.contains("session_id"), pCols.contains("process_id") {
                for pRow in db.query("SELECT session_id, process_id FROM session_runtime_presence;") {
                    if let sid = pRow.string("session_id"), let pid = pRow.int64("process_id"), pid > 0 {
                        presencePIDs[sid, default: []].append(Int32(pid))
                    }
                }
            }
        }

        let hasMessage = db.tableExists("message")
        let msgCols = hasMessage ? db.columnNames(of: "message") : []
        let hasPart = db.tableExists("part")
        let partCols = hasPart ? db.columnNames(of: "part") : []
        let fallbackMod = ReadOnlySQLiteDatabase.latestModificationDate(forSQLiteFile: dbURL) ?? now
        var observations: [SQLiteSessionObservation] = []

        for row in sessionRows {
            guard let sid = row.string("id"), !sid.isEmpty else { continue }
            let directory = row.string("directory") ?? row.string("cwd") ?? row.string("workspace_root")
            let timeCompacting = row.int64("time_compacting") ?? 0
            let lastOutcome = row.string("last_outcome")?.lowercased()
            let updatedRaw = row.int64("time_updated") ?? 0
            let updatedAt = parseRowTimestamp(row.values["time_updated"]) ?? fallbackMod

            let registeredPIDs = presencePIDs[sid] ?? []
            let livePIDs = registeredPIDs.filter { pidAlive($0) }
            let hasLiveHandle: Bool? = registeredPIDs.isEmpty ? nil : !livePIDs.isEmpty
            let ownerPID = livePIDs.first ?? registeredPIDs.first

            var kind: RawEventKind = .sessionStarted
            var sig = "v1:session:\(updatedRaw)"

            if hasMessage, msgCols.contains("session_id"), msgCols.contains("data") {
                let msgIDExpr = msgCols.contains("id") ? "id" : "rowid AS id"
                let orderCol = msgCols.contains("time_created") ? "time_created DESC, rowid DESC" : "rowid DESC"
                let msgRows = db.query(
                    "SELECT \(msgIDExpr), data FROM message WHERE session_id = ? ORDER BY \(orderCol) LIMIT 1;",
                    bindings: [.text(sid)]
                )
                if let latestMsg = msgRows.first,
                   let msgID = latestMsg.string("id"),
                   let msgRaw = latestMsg.string("data"),
                   let msgData = msgRaw.data(using: .utf8),
                   let msgObj = (try? JSONSerialization.jsonObject(with: msgData)) as? [String: Any] {
                    let role = (msgObj["role"] as? String ?? "").lowercased()
                    var partSummary = "none"
                    var activePartKind: RawEventKind?

                    if hasPart, partCols.contains("message_id"), partCols.contains("data") {
                        let pIDExpr = partCols.contains("id") ? "id" : "rowid AS id"
                        let pOrder = partCols.contains("time_created") ? "time_created DESC, rowid DESC" : "rowid DESC"
                        let partRows = db.query(
                            "SELECT \(pIDExpr), data FROM part WHERE message_id = ? ORDER BY \(pOrder) LIMIT 8;",
                            bindings: [.text(msgID)]
                        )
                        for pRow in partRows {
                            guard let pRaw = pRow.string("data"),
                                  let pData = pRaw.data(using: .utf8),
                                  let pObj = (try? JSONSerialization.jsonObject(with: pData)) as? [String: Any]
                            else { continue }
                            let pID = pRow.string("id") ?? "0"
                            let pType = (pObj["type"] as? String ?? "").lowercased()
                            if pType == "elicitation", pObj["action"] == nil {
                                activePartKind = .waitingInput
                                partSummary = "elicitation:\(pID)"
                                break
                            }
                            if pType == "tool",
                               let state = pObj["state"] as? [String: Any],
                               let status = (state["status"] as? String)?.lowercased(),
                               status == "pending" || status == "running" || status == "streaming" {
                                let toolName = (pObj["tool"] as? String) ?? (state["tool"] as? String) ?? ""
                                activePartKind = .toolStarted(PassiveLogParsers.classifyToolName(toolName))
                                partSummary = "tool:\(pID):\(status)"
                                break
                            }
                            if pType == "retry" {
                                activePartKind = .turnStarted
                                partSummary = "retry:\(pID)"
                                break
                            }
                        }
                    }

                    if let errorObj = msgObj["error"], !(errorObj is NSNull) {
                        let errDict = errorObj as? [String: Any]
                        let errName = (errDict?["name"] as? String ?? "").lowercased()
                        let phase: AgentActivityPhase = errName.contains("abort") ? .interrupted : .failed
                        kind = .turnFailed(phase)
                        sig = "v1:\(msgID):err:\(errName)"
                    } else if timeCompacting > 0 {
                        kind = .compacting
                        sig = "v1:\(msgID):compact:\(timeCompacting)"
                    } else if let activePartKind {
                        kind = activePartKind
                        sig = "v1:\(msgID):\(partSummary)"
                    } else if role == "user" {
                        kind = .turnStarted
                        sig = "v1:\(msgID):user:\(updatedRaw)"
                    } else if role == "assistant" {
                        let timeDict = msgObj["time"] as? [String: Any]
                        let completedVal = timeDict?["completed"]
                        let isCompleted = completedVal != nil && !(completedVal is NSNull)
                        if isCompleted {
                            if lastOutcome == "error" {
                                kind = .turnFailed(.failed)
                            } else if lastOutcome == "interrupted" {
                                kind = .turnFailed(.interrupted)
                            } else {
                                kind = .turnCompleted
                            }
                            sig = "v1:\(msgID):done:\(lastOutcome ?? "ok")"
                        } else {
                            kind = .turnStarted
                            sig = "v1:\(msgID):thinking:\(updatedRaw)"
                        }
                    }
                }
            }

            let sessionColTotal: UInt64
            if let explicitTotal = row.int64("tokens_total"), explicitTotal > 0 {
                sessionColTotal = UInt64(explicitTotal)
            } else {
                sessionColTotal = sumSQLiteTokenColumns(row: row, columns: [
                    "tokens_input", "tokens_output", "tokens_reasoning", "tokens_cache_read", "tokens_cache_write",
                ])
            }
            let totalTokens = sessionColTotal > 0 ? sessionColTotal : (turnUsageBySession[sid] ?? 0)
            let tokenUsage: TokenUsageSample? = totalTokens > 0
                ? TokenUsageSample(
                    tool: tool,
                    scopeKey: "\(tool.rawValue):db:\(sid)",
                    observedTotalTokens: totalTokens,
                    timestamp: updatedAt
                )
                : nil

            let event = RawAgentEvent(
                key: CanonicalSessionKey(tool: tool, nativeSessionID: sid),
                surface: .cli,
                kind: kind,
                projectPath: directory,
                timestamp: updatedAt,
                signalOrigin: .passive,
                hasLiveProcessHandle: hasLiveHandle
            )
            observations.append(SQLiteSessionObservation(
                event: event,
                signature: "\(sig):live:\(hasLiveHandle.map(String.init) ?? "nil")",
                ownerPID: ownerPID,
                tokenUsage: tokenUsage
            ))
        }

        return observations
    }

    private static func sumSQLiteTokenColumns(row: SQLiteRow, columns: [String]) -> UInt64 {
        var total: UInt64 = 0
        for col in columns {
            if let v = row.int64(col), v > 0 {
                total = total &+ UInt64(v)
            }
        }
        return total
    }

    private static func queryZCodeTurnUsageTotals(db: ReadOnlySQLiteDatabase) -> [String: UInt64] {
        let tCols = db.columnNames(of: "turn_usage")
        guard tCols.contains("session_id") else { return [:] }

        let candidateCols = [
            "total_tokens",
            "input_tokens", "tokens_input",
            "output_tokens", "tokens_output",
            "reasoning_tokens", "tokens_reasoning",
            "cache_read_tokens", "cached_input_tokens", "tokens_cache_read",
            "cache_write_tokens", "tokens_cache_write",
        ].filter { tCols.contains($0) }
        guard !candidateCols.isEmpty else { return [:] }

        let selectList = (["session_id"] + candidateCols).joined(separator: ", ")
        let rows = db.query("SELECT \(selectList) FROM turn_usage;")
        var totals: [String: UInt64] = [:]
        for row in rows {
            guard let sid = row.string("session_id"), !sid.isEmpty else { continue }
            let rowTotal: UInt64
            if let explicit = row.int64("total_tokens"), explicit > 0 {
                rowTotal = UInt64(explicit)
            } else {
                let input = firstPositiveUInt64(row, ["input_tokens", "tokens_input"])
                let output = firstPositiveUInt64(row, ["output_tokens", "tokens_output"])
                let reasoning = firstPositiveUInt64(row, ["reasoning_tokens", "tokens_reasoning"])
                let cacheRead = firstPositiveUInt64(row, ["cache_read_tokens", "cached_input_tokens", "tokens_cache_read"])
                let cacheWrite = firstPositiveUInt64(row, ["cache_write_tokens", "tokens_cache_write"])
                rowTotal = input &+ output &+ reasoning &+ cacheRead &+ cacheWrite
            }
            if rowTotal > 0 {
                totals[sid, default: 0] &+= rowTotal
            }
        }
        return totals
    }

    private static func firstPositiveUInt64(_ row: SQLiteRow, _ cols: [String]) -> UInt64 {
        for col in cols {
            if let v = row.int64(col), v > 0 {
                return UInt64(v)
            }
        }
        return 0
    }

    private static func parseRowTimestamp(_ val: SQLiteValue?) -> Date? {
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
}

// MARK: - Cline SQLite Reader (~/.cline/data/db/sessions.db)

public enum ClineSQLiteReader {
    public static func readObservations(
        dbURL: URL,
        since cutoff: Date,
        now: Date,
        pidAlive: (Int32) -> Bool = { _ in true }
    ) -> [SQLiteSessionObservation] {
        guard let db = ReadOnlySQLiteDatabase(path: dbURL.path),
              db.tableExists("sessions")
        else { return [] }

        let cols = db.columnNames(of: "sessions")
        guard let idCol = cols.contains("id") ? "id" : (cols.contains("session_id") ? "session_id" : nil),
              let statusCol = cols.contains("status") ? "status" : nil
        else { return [] }

        let updatedCol = cols.contains("updated_at") ? "updated_at" : (cols.contains("started_at") ? "started_at" : nil)
        var selectCols = [idCol, statusCol]
        if let updatedCol { selectCols.append(updatedCol) }
        for opt in ["pid", "source", "cwd", "workspace_root", "is_subagent", "metadata_json"] {
            if cols.contains(opt) { selectCols.append(opt) }
        }

        let orderClause = updatedCol.map { "ORDER BY \($0) DESC" } ?? "ORDER BY rowid DESC"
        let rows = db.query("SELECT \(selectCols.joined(separator: ", ")) FROM sessions \(orderClause) LIMIT 24;")
        guard !rows.isEmpty else { return [] }

        let fallbackMod = ReadOnlySQLiteDatabase.latestModificationDate(forSQLiteFile: dbURL) ?? now
        var observations: [SQLiteSessionObservation] = []

        for row in rows {
            if let isSub = row.int64("is_subagent"), isSub != 0 {
                continue
            }
            guard let sid = row.string(idCol), !sid.isEmpty,
                  let rawStatus = row.string(statusCol)
            else { continue }

            let updatedAt: Date
            if let updatedCol {
                updatedAt = parseSQLiteTimestamp(row.values[updatedCol]) ?? fallbackMod
            } else {
                updatedAt = fallbackMod
            }
            if updatedAt < cutoff {
                continue
            }

            let source = (row.string("source") ?? "").lowercased()
            let surface: AgentSurface = switch source {
            case "vscode", "jetbrains", "ide": .ide
            case "desktop": .desktop
            default: .cli
            }

            let pid = row.int64("pid").flatMap { $0 > 0 ? Int32($0) : nil }
            let hasLive = pid.map { pidAlive($0) }
            let status = rawStatus.lowercased()

            let kind: RawEventKind
            switch status {
            case "running", "pending":
                // Skip crashed rows where the owning process no longer exists.
                if hasLive == false {
                    continue
                }
                kind = .turnStarted
            case "completed":
                kind = .turnCompleted
            case "failed", "error":
                kind = .turnFailed(.failed)
            case "cancelled", "canceled", "interrupted":
                kind = .turnFailed(.interrupted)
            case "idle":
                kind = .sessionStarted
            default:
                continue
            }

            let cwd = row.string("cwd") ?? row.string("workspace_root")
            let key = CanonicalSessionKey(tool: .cline, nativeSessionID: sid)
            let event = RawAgentEvent(
                key: key,
                surface: surface,
                kind: kind,
                projectPath: cwd,
                timestamp: updatedAt,
                signalOrigin: .passive,
                hasLiveProcessHandle: hasLive
            )
            let tokenUsage = parseClineTokenUsage(
                metadataJSON: row.string("metadata_json"),
                sessionID: sid,
                timestamp: updatedAt
            )
            let stamp = Int64(updatedAt.timeIntervalSince1970 * 1000.0)
            observations.append(SQLiteSessionObservation(
                event: event,
                signature: "cline:\(status):\(stamp):\(pid ?? 0)",
                ownerPID: pid,
                tokenUsage: tokenUsage
            ))
        }

        return observations
    }

    private static func parseClineTokenUsage(
        metadataJSON: String?,
        sessionID: String,
        timestamp: Date
    ) -> TokenUsageSample? {
        guard let metadataJSON,
              let data = metadataJSON.data(using: .utf8),
              let meta = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let usage = (meta["aggregateUsage"] as? [String: Any]) ?? (meta["usage"] as? [String: Any])
        else { return nil }

        let input = PassiveLogParsers.uint64Value(usage["inputTokens"] ?? usage["input_tokens"])
        let output = PassiveLogParsers.uint64Value(usage["outputTokens"] ?? usage["output_tokens"])
        let cacheRead = PassiveLogParsers.uint64Value(usage["cacheReadTokens"] ?? usage["cache_read_tokens"])
        let cacheWrite = PassiveLogParsers.uint64Value(usage["cacheWriteTokens"] ?? usage["cache_write_tokens"])
        let total = input &+ output &+ cacheRead &+ cacheWrite
        guard total > 0 else { return nil }

        return TokenUsageSample(
            tool: .cline,
            scopeKey: "cline:db:\(sessionID)",
            observedTotalTokens: total,
            timestamp: timestamp
        )
    }

    private static func parseSQLiteTimestamp(_ val: SQLiteValue?) -> Date? {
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
}

// MARK: - MiniMax Code SQLite Reader (~/.minimax/v2/sqlite/runtime-state.sqlite)

public enum MiniMaxSQLiteReader {
    private struct SessionLockInfo {
        let ownerID: String
        let ownerKind: String
        let pid: Int32?
        let expiresAtMs: Int64
    }

    private struct TurnIngressInfo {
        let turnID: String
        let status: String
        let busyReason: String
        let acceptedAtMs: Int64
        let completedAtMs: Int64?
    }

    private struct PendingQuestionnaireInfo {
        let requestID: String
        let createdAtMs: Int64
    }

    private struct ActiveToolInfo {
        let toolName: String
        let status: String
        let createdAtMs: Int64
    }

    private static let deletionOwnerKinds: Set<String> = [
        "session-deletion",
        "turn-deleting",
        "compaction-deleting",
        "maintenance-deleting",
    ]

    public static func readObservations(
        dbURL: URL,
        since cutoff: Date,
        now: Date,
        pidAlive: (Int32) -> Bool = { _ in true }
    ) -> [SQLiteSessionObservation] {
        guard let db = ReadOnlySQLiteDatabase(path: dbURL.path),
              db.tableExists("local_runtime_sessions")
        else { return [] }

        let cols = db.columnNames(of: "local_runtime_sessions")
        guard cols.contains("session_id"), cols.contains("updated_at_ms") else { return [] }

        var selectCols = ["session_id", "updated_at_ms"]
        for opt in [
            "record_json", "status", "archived", "visibility", "session_kind",
            "workspace_dir", "project_workspace_dir", "error_message",
        ] {
            if cols.contains(opt) { selectCols.append(opt) }
        }

        let cutoffMs = Int64(cutoff.timeIntervalSince1970 * 1000.0)
        let nowMs = Int64(now.timeIntervalSince1970 * 1000.0)
        let sql = """
        SELECT \(selectCols.joined(separator: ", "))
        FROM local_runtime_sessions
        WHERE updated_at_ms >= ?
        ORDER BY updated_at_ms DESC
        LIMIT 24;
        """
        let sessionRows = db.query(sql, bindings: [.integer(cutoffMs)])
        guard !sessionRows.isEmpty else { return [] }

        let locksBySession = querySessionLocks(db: db)
        let latestIngressBySession = queryLatestTurnIngress(db: db)
        let pendingQuestionnaires = queryPendingQuestionnaires(db: db)
        let activeToolsBySession = queryActiveTools(db: db)
        let tokenTotalsBySession = queryTokenUsageTotals(db: db)

        let fallbackMod = ReadOnlySQLiteDatabase.latestModificationDate(forSQLiteFile: dbURL) ?? now
        var observations: [SQLiteSessionObservation] = []

        for row in sessionRows {
            guard let sid = row.string("session_id"), !sid.isEmpty else { continue }
            let recordObj = parseJSONObject(row.string("record_json"))

            let archived = (row.int64("archived") ?? 0) != 0
                || (recordObj?["archived"] as? Bool == true)
            if archived { continue }

            let visibility = (row.string("visibility") ?? (recordObj?["visibility"] as? String) ?? "visible").lowercased()
            if visibility == "hidden" { continue }

            let sessionKind = (row.string("session_kind") ?? (recordObj?["sessionKind"] as? String) ?? "conversation").lowercased()
            if sessionKind == "peek" || sessionKind == "cron" { continue }

            let rawStatus = (row.string("status") ?? (recordObj?["status"] as? String) ?? "idle").lowercased()
            let workspaceDir = nonEmptyString(row.string("workspace_dir"))
                ?? nonEmptyString(row.string("project_workspace_dir"))
                ?? nonEmptyString(recordObj?["workspaceDir"] as? String)

            let updatedMs = row.int64("updated_at_ms") ?? 0
            let sessionUpdatedAt = PassiveLogParsers.parseEpochTimestamp(updatedMs) ?? fallbackMod

            let lock = locksBySession[sid]
            let surface = resolveSurface(ownerKind: lock?.ownerKind)
            let ownerPID = lock?.pid
            let hasLiveHandle: Bool?
            if let lock {
                if let pid = lock.pid {
                    hasLiveHandle = pidAlive(pid)
                } else if lock.expiresAtMs > 0 {
                    hasLiveHandle = lock.expiresAtMs > nowMs
                } else {
                    hasLiveHandle = nil
                }
            } else {
                hasLiveHandle = nil
            }

            let ingress = latestIngressBySession[sid]
            let pendingQ = pendingQuestionnaires[sid]
            let activeTool = activeToolsBySession[sid]

            let resolvedKind: RawEventKind
            let sig: String
            var effectiveTimestamp = sessionUpdatedAt

            if let pendingQ {
                if hasLiveHandle == false {
                    continue
                }
                if let qTime = PassiveLogParsers.parseEpochTimestamp(pendingQ.createdAtMs), qTime > effectiveTimestamp {
                    effectiveTimestamp = qTime
                }
                resolvedKind = .waitingInput
                sig = "mcode:wait:\(pendingQ.requestID)"
            } else if let ingress, ingress.status == "accepted",
                      ingress.busyReason.contains("compact") {
                if hasLiveHandle == false {
                    continue
                }
                if let iTime = PassiveLogParsers.parseEpochTimestamp(ingress.acceptedAtMs), iTime > effectiveTimestamp {
                    effectiveTimestamp = iTime
                }
                resolvedKind = .compacting
                sig = "mcode:compact:\(ingress.turnID)"
            } else if rawStatus == "started" || ingress?.status == "accepted" {
                if hasLiveHandle == false {
                    continue
                }
                if let activeTool {
                    if let tTime = PassiveLogParsers.parseEpochTimestamp(activeTool.createdAtMs), tTime > effectiveTimestamp {
                        effectiveTimestamp = tTime
                    }
                    let category = PassiveLogParsers.classifyToolName(activeTool.toolName)
                    resolvedKind = .toolStarted(category)
                    sig = "mcode:tool:\(activeTool.toolName):\(activeTool.status):\(activeTool.createdAtMs)"
                } else {
                    if let iTime = ingress.flatMap({ PassiveLogParsers.parseEpochTimestamp($0.acceptedAtMs) }),
                       iTime > effectiveTimestamp {
                        effectiveTimestamp = iTime
                    }
                    resolvedKind = .turnStarted
                    sig = "mcode:run:\(ingress?.turnID ?? "none"):\(updatedMs)"
                }
            } else if rawStatus == "error" || ingress?.status == "failed" {
                resolvedKind = .turnFailed(.failed)
                sig = "mcode:err:\(ingress?.turnID ?? "none"):\(updatedMs)"
            } else if rawStatus == "aborted" || rawStatus == "interrupted" || ingress?.status == "aborted" {
                resolvedKind = .turnFailed(.interrupted)
                sig = "mcode:abort:\(ingress?.turnID ?? "none"):\(updatedMs)"
            } else if rawStatus == "finished" || ingress?.status == "completed" {
                resolvedKind = .turnCompleted
                sig = "mcode:done:\(ingress?.turnID ?? "none"):\(updatedMs)"
            } else {
                resolvedKind = .sessionStarted
                sig = "mcode:idle:\(rawStatus):\(updatedMs)"
            }

            let totalTokens = tokenTotalsBySession[sid] ?? 0
            let tokenUsage: TokenUsageSample? = totalTokens > 0
                ? TokenUsageSample(
                    tool: .minimax,
                    scopeKey: "minimax:db:\(sid)",
                    observedTotalTokens: totalTokens,
                    timestamp: effectiveTimestamp
                )
                : nil

            let event = RawAgentEvent(
                key: CanonicalSessionKey(tool: .minimax, nativeSessionID: sid),
                surface: surface,
                kind: resolvedKind,
                projectPath: workspaceDir,
                timestamp: effectiveTimestamp,
                signalOrigin: .passive,
                hasLiveProcessHandle: hasLiveHandle
            )
            observations.append(SQLiteSessionObservation(
                event: event,
                signature: "\(sig):live:\(hasLiveHandle.map(String.init) ?? "nil")",
                ownerPID: hasLiveHandle == true ? ownerPID : nil,
                tokenUsage: tokenUsage
            ))
        }

        return observations
    }

    /// Parses PID from MiniMax runtime owner IDs formatted as `<kind>:<pid>:<instanceId>.<opId>`.
    public static func parseOwnerPID(from ownerID: String) -> Int32? {
        let parts = ownerID.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count >= 2, let raw = Int32(parts[1]), raw > 0 else {
            return nil
        }
        return raw
    }

    private static func querySessionLocks(db: ReadOnlySQLiteDatabase) -> [String: SessionLockInfo] {
        guard db.tableExists("local_runtime_session_locks") else { return [:] }
        let cols = db.columnNames(of: "local_runtime_session_locks")
        guard cols.contains("session_id"), cols.contains("owner_id"), cols.contains("owner_kind") else { return [:] }
        let expCol = cols.contains("expires_at_ms") ? "expires_at_ms" : "0 AS expires_at_ms"
        let rows = db.query("SELECT session_id, owner_id, owner_kind, \(expCol) FROM local_runtime_session_locks;")
        var result: [String: SessionLockInfo] = [:]
        for row in rows {
            guard let sid = row.string("session_id"), !sid.isEmpty,
                  let ownerID = row.string("owner_id"),
                  let ownerKind = row.string("owner_kind")
            else { continue }
            if deletionOwnerKinds.contains(ownerKind.lowercased()) {
                continue
            }
            result[sid] = SessionLockInfo(
                ownerID: ownerID,
                ownerKind: ownerKind,
                pid: parseOwnerPID(from: ownerID),
                expiresAtMs: row.int64("expires_at_ms") ?? 0
            )
        }
        return result
    }

    private static func queryLatestTurnIngress(db: ReadOnlySQLiteDatabase) -> [String: TurnIngressInfo] {
        guard db.tableExists("local_runtime_turn_ingress") else { return [:] }
        let cols = db.columnNames(of: "local_runtime_turn_ingress")
        guard cols.contains("session_id"), cols.contains("turn_id"), cols.contains("status") else { return [:] }
        let sourceCol = cols.contains("source") ? "source" : "'' AS source"
        let acceptedCol = cols.contains("accepted_at_ms") ? "accepted_at_ms" : "0 AS accepted_at_ms"
        let completedCol = cols.contains("completed_at_ms") ? "completed_at_ms" : "NULL AS completed_at_ms"
        let orderCol = cols.contains("accepted_at_ms") ? "accepted_at_ms DESC, rowid DESC" : "rowid DESC"
        let rows = db.query("""
        SELECT session_id, turn_id, status, \(sourceCol), \(acceptedCol), \(completedCol)
        FROM local_runtime_turn_ingress
        ORDER BY \(orderCol)
        LIMIT 128;
        """)
        var result: [String: TurnIngressInfo] = [:]
        for row in rows {
            guard let sid = row.string("session_id"), !sid.isEmpty,
                  result[sid] == nil,
                  let turnID = row.string("turn_id"),
                  let status = row.string("status")
            else { continue }
            result[sid] = TurnIngressInfo(
                turnID: turnID,
                status: status.lowercased(),
                busyReason: (row.string("source") ?? "").lowercased(),
                acceptedAtMs: row.int64("accepted_at_ms") ?? 0,
                completedAtMs: row.int64("completed_at_ms")
            )
        }
        return result
    }

    private static func queryPendingQuestionnaires(db: ReadOnlySQLiteDatabase) -> [String: PendingQuestionnaireInfo] {
        guard db.tableExists("questionnaire_requests") else { return [:] }
        let cols = db.columnNames(of: "questionnaire_requests")
        guard cols.contains("session_id"), cols.contains("request_id"), cols.contains("status") else { return [:] }
        let createdCol = cols.contains("created_at") ? "created_at" : "0 AS created_at"
        let orderCol = cols.contains("created_at") ? "created_at DESC, rowid DESC" : "rowid DESC"
        let rows = db.query("""
        SELECT session_id, request_id, \(createdCol)
        FROM questionnaire_requests
        WHERE status = 'pending'
        ORDER BY \(orderCol)
        LIMIT 64;
        """)
        var result: [String: PendingQuestionnaireInfo] = [:]
        for row in rows {
            guard let sid = row.string("session_id"), !sid.isEmpty,
                  result[sid] == nil,
                  let reqID = row.string("request_id"), !reqID.isEmpty
            else { continue }
            result[sid] = PendingQuestionnaireInfo(
                requestID: reqID,
                createdAtMs: row.int64("created_at") ?? 0
            )
        }
        return result
    }

    private static func queryActiveTools(db: ReadOnlySQLiteDatabase) -> [String: ActiveToolInfo] {
        guard db.tableExists("local_runtime_turn_diff_journal") else { return [:] }
        let cols = db.columnNames(of: "local_runtime_turn_diff_journal")
        guard cols.contains("session_id"), cols.contains("tool_name") else { return [:] }
        let statusCol = cols.contains("tool_status") ? "tool_status" : "'' AS tool_status"
        let createdCol = cols.contains("created_at_ms") ? "created_at_ms" : "0 AS created_at_ms"
        let completedCol = cols.contains("completed_at_ms") ? "completed_at_ms" : "NULL AS completed_at_ms"
        let orderCol = cols.contains("created_at_ms") ? "created_at_ms DESC, rowid DESC" : "rowid DESC"
        let rows = db.query("""
        SELECT session_id, tool_name, \(statusCol), \(createdCol), \(completedCol)
        FROM local_runtime_turn_diff_journal
        WHERE tool_name IS NOT NULL AND tool_name <> ''
        ORDER BY \(orderCol)
        LIMIT 64;
        """)
        var seenSessions: Set<String> = []
        var result: [String: ActiveToolInfo] = [:]
        for row in rows {
            guard let sid = row.string("session_id"), !sid.isEmpty,
                  seenSessions.insert(sid).inserted,
                  let toolName = nonEmptyString(row.string("tool_name"))
            else { continue }
            let toolStatus = (row.string("tool_status") ?? "").lowercased()
            let completedAt = row.int64("completed_at_ms")
            let isRunning = toolStatus == "running"
                || toolStatus == "pending"
                || toolStatus == "started"
                || toolStatus == "in_progress"
                || (toolStatus.isEmpty && completedAt == nil)
            if isRunning {
                result[sid] = ActiveToolInfo(
                    toolName: toolName,
                    status: toolStatus.isEmpty ? "running" : toolStatus,
                    createdAtMs: row.int64("created_at_ms") ?? 0
                )
            }
        }
        return result
    }

    private static func queryTokenUsageTotals(db: ReadOnlySQLiteDatabase) -> [String: UInt64] {
        guard db.tableExists("local_runtime_token_usage") else { return [:] }
        let cols = db.columnNames(of: "local_runtime_token_usage")
        guard cols.contains("session_id") else { return [:] }

        let tokenCols = [
            "input_tokens",
            "output_tokens",
            "reasoning_tokens",
            "cache_read_tokens",
            "cache_write_tokens",
        ].filter { cols.contains($0) }
        guard !tokenCols.isEmpty else { return [:] }

        let sums = tokenCols.map { "COALESCE(SUM(CASE WHEN \($0) > 0 THEN \($0) ELSE 0 END), 0) AS \($0)" }
        let sql = """
        SELECT session_id, \(sums.joined(separator: ", "))
        FROM local_runtime_token_usage
        GROUP BY session_id;
        """
        let rows = db.query(sql)
        var totals: [String: UInt64] = [:]
        for row in rows {
            guard let sid = row.string("session_id"), !sid.isEmpty else { continue }
            var total: UInt64 = 0
            for col in tokenCols {
                if let val = row.int64(col), val > 0 {
                    total = total &+ UInt64(val)
                }
            }
            if total > 0 {
                totals[sid] = total
            }
        }
        return totals
    }

    private static func resolveSurface(ownerKind: String?) -> AgentSurface {
        let lower = (ownerKind ?? "").lowercased()
        if lower.contains("desktop") || lower.contains("electron") || lower.contains("app") {
            return .desktop
        }
        if lower.contains("ide") || lower.contains("vscode") || lower.contains("jetbrains") {
            return .ide
        }
        return .cli
    }

    private static func parseJSONObject(_ raw: String?) -> [String: Any]? {
        guard let raw, !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        return obj
    }

    private static func nonEmptyString(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

// MARK: - OpenCode 2 Local Loopback Service Parser (~/.local/state/opencode/service.json)

public struct OpenCodeServiceConfig: Sendable, Equatable {
    public let url: URL
    public let pid: Int32
    public let password: String

    public init(url: URL, pid: Int32, password: String) {
        self.url = url
        self.pid = pid
        self.password = password
    }
}

public enum OpenCodeServiceParser {
    private static let allowedLoopbackHosts: Set<String> = ["127.0.0.1", "localhost", "::1"]

    public static func parseServiceConfig(data: Data) -> OpenCodeServiceConfig? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let urlString = obj["url"] as? String,
              let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(), scheme == "http",
              let host = url.host?.lowercased(), allowedLoopbackHosts.contains(host),
              let pidNum = obj["pid"] as? NSNumber,
              let password = obj["password"] as? String,
              !password.isEmpty
        else { return nil }

        let pid = pidNum.int32Value
        guard pid > 0 else { return nil }
        return OpenCodeServiceConfig(url: url, pid: pid, password: password)
    }

    public static func parseActiveSessionIDs(data: Data) -> Set<String> {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let items: [Any]
        if let arr = json as? [Any] {
            items = arr
        } else if let dict = json as? [String: Any] {
            items = (dict["sessionIDs"] as? [Any])
                ?? (dict["sessions"] as? [Any])
                ?? (dict["data"] as? [Any])
                ?? []
        } else {
            return []
        }

        var result: Set<String> = []
        for item in items {
            if let sid = item as? String, !sid.isEmpty {
                result.insert(sid)
            } else if let obj = item as? [String: Any],
                      let sid = extractSessionID(from: obj) ?? (obj["id"] as? String),
                      !sid.isEmpty {
                result.insert(sid)
            }
        }
        return result
    }

    public static func parsePendingApprovalEvents(data: Data, now: Date) -> [RawAgentEvent] {
        let items = extractDictionaryArray(from: data, keys: ["requests", "permissions", "data"])
        var events: [RawAgentEvent] = []
        for item in items {
            guard let sid = extractSessionID(from: item) else { continue }
            let rawTool = (item["tool"] as? String)
                ?? (item["permission"] as? String)
                ?? ((item["metadata"] as? [String: Any])?["tool"] as? String)
            events.append(RawAgentEvent(
                key: CanonicalSessionKey(tool: .opencode, nativeSessionID: sid),
                surface: .cli,
                kind: .waitingApproval(rawTool.map(PassiveLogParsers.classifyToolName)),
                timestamp: now,
                signalOrigin: .passive,
                hasLiveProcessHandle: true
            ))
        }
        return events
    }

    public static func parsePendingFormEvents(data: Data, now: Date) -> [RawAgentEvent] {
        let items = extractDictionaryArray(from: data, keys: ["forms", "questions", "data"])
        var events: [RawAgentEvent] = []
        for item in items {
            guard let sid = extractSessionID(from: item) else { continue }
            events.append(RawAgentEvent(
                key: CanonicalSessionKey(tool: .opencode, nativeSessionID: sid),
                surface: .cli,
                kind: .waitingInput,
                timestamp: now,
                signalOrigin: .passive,
                hasLiveProcessHandle: true
            ))
        }
        return events
    }

    private static func extractDictionaryArray(from data: Data, keys: [String]) -> [[String: Any]] {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return [] }
        if let arr = json as? [[String: Any]] { return arr }
        if let dict = json as? [String: Any] {
            for key in keys {
                if let nested = dict[key] as? [[String: Any]] { return nested }
            }
        }
        return []
    }

    private static func extractSessionID(from dict: [String: Any]) -> String? {
        let sid = (dict["sessionID"] as? String)
            ?? (dict["sessionId"] as? String)
            ?? (dict["session_id"] as? String)
        if let sid, !sid.isEmpty { return sid }
        return nil
    }
}
