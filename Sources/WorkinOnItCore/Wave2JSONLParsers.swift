import Foundation

// MARK: - Pi Tree-JSONL v3 Family (Pi, OMP / Oh My Pi, Augment Auggie 1.x)

public enum PiFamilyJSONLParser {
    private static let interactiveWaitingTools: Set<String> = [
        "ask_user",
        "askuser",
        "ask_user_question",
        "askuserquestion",
        "request_user_input",
        "questionnaire",
    ]

    public static func sessionID(from fileURL: URL) -> String {
        let stem = fileURL.deletingPathExtension().lastPathComponent
        if !stem.isEmpty { return stem }
        return fileURL.deletingLastPathComponent().lastPathComponent
    }

    public static func parse(
        line: String,
        fileURL: URL,
        tool: AgentToolKind,
        fallbackTimestamp: Date
    ) -> RawAgentEvent? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let sid = PassiveLogParsers.firstNonEmptyString([obj["sessionId"], obj["session_id"]])
            ?? sessionID(from: fileURL)
        guard !sid.isEmpty else { return nil }

        let cwd = PassiveLogParsers.firstNonEmptyString([obj["cwd"], obj["workspaceDir"], obj["workspace"]])
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["timestamp"])
            ?? PassiveLogParsers.parseEpochTimestamp((obj["message"] as? [String: Any])?["timestamp"])
            ?? fallbackTimestamp
        let key = CanonicalSessionKey(tool: tool, nativeSessionID: sid)
        let entryType = (obj["type"] as? String ?? "").lowercased()

        switch entryType {
        case "session", "session_start":
            return RawAgentEvent(key: key, surface: .cli, kind: .sessionStarted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

        case "session_exit", "session_end":
            return RawAgentEvent(key: key, surface: .cli, kind: .sessionEnded, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

        case "compaction", "compacting", "branch_summary":
            return RawAgentEvent(key: key, surface: .cli, kind: .compacting, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

        case "tool_approval_requested", "permission_requested", "approval_requested":
            let toolName = PassiveLogParsers.firstNonEmptyString([obj["toolName"], obj["tool_name"], obj["tool"]])
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .waitingApproval(toolName.map(PassiveLogParsers.classifyToolName)),
                projectPath: cwd,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "tool_execution_start", "tool_start":
            let toolName = PassiveLogParsers.firstNonEmptyString([obj["toolName"], obj["tool_name"], obj["tool"]]) ?? ""
            if interactiveWaitingTools.contains(toolName.lowercased()) {
                return RawAgentEvent(key: key, surface: .cli, kind: .waitingInput, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
            }
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .toolStarted(PassiveLogParsers.classifyToolName(toolName)),
                projectPath: cwd,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "tool_execution_end", "tool_end":
            return RawAgentEvent(key: key, surface: .cli, kind: .toolCompleted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

        case "error":
            return RawAgentEvent(key: key, surface: .cli, kind: .turnFailed(.failed), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

        case "message", "":
            let msg = (obj["message"] as? [String: Any]) ?? obj
            let role = (msg["role"] as? String ?? "").lowercased()
            switch role {
            case "user":
                return RawAgentEvent(key: key, surface: .cli, kind: .turnStarted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

            case "toolresult", "tool_result", "tool":
                return RawAgentEvent(key: key, surface: .cli, kind: .toolCompleted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

            case "assistant":
                let stopReason = (msg["stopReason"] as? String ?? msg["stop_reason"] as? String ?? "").lowercased()
                if stopReason == "error" || msg["errorMessage"] != nil {
                    return RawAgentEvent(key: key, surface: .cli, kind: .turnFailed(.failed), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
                }
                if stopReason == "aborted" || stopReason == "cancelled" || stopReason == "canceled" {
                    return RawAgentEvent(key: key, surface: .cli, kind: .turnFailed(.interrupted), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
                }
                if let blocks = msg["content"] as? [[String: Any]] {
                    var toolNames: [String] = []
                    for block in blocks {
                        let bType = (block["type"] as? String ?? "").lowercased()
                        if bType == "toolcall" || bType == "tool_call" || bType == "tool_use" {
                            if let name = PassiveLogParsers.firstNonEmptyString([block["name"], block["toolName"]]) {
                                toolNames.append(name)
                            }
                        }
                    }
                    if toolNames.contains(where: { interactiveWaitingTools.contains($0.lowercased()) }) {
                        return RawAgentEvent(key: key, surface: .cli, kind: .waitingInput, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
                    }
                    if let lastTool = toolNames.last {
                        return RawAgentEvent(
                            key: key,
                            surface: .cli,
                            kind: .toolStarted(PassiveLogParsers.classifyToolName(lastTool)),
                            projectPath: cwd,
                            timestamp: timestamp,
                            signalOrigin: .passive
                        )
                    }
                }
                if stopReason == "stop" || stopReason == "end_turn" || stopReason == "length" || stopReason.isEmpty {
                    return RawAgentEvent(key: key, surface: .cli, kind: .turnCompleted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
                }
                return RawAgentEvent(key: key, surface: .cli, kind: .turnStarted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

            default:
                return nil
            }

        default:
            return nil
        }
    }

    public static func parseTokenUsage(
        line: String,
        fileURL: URL,
        tool: AgentToolKind,
        fallbackTimestamp: Date
    ) -> TokenUsageSample? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let msg = (obj["message"] as? [String: Any]) ?? obj
        guard let usage = msg["usage"] as? [String: Any] else { return nil }

        // Pi usage fields are exclusive (input, output, cacheRead, cacheWrite, reasoning).
        let input = PassiveLogParsers.uint64Value(usage["input"] ?? usage["input_tokens"])
        let output = PassiveLogParsers.uint64Value(usage["output"] ?? usage["output_tokens"])
        let cacheRead = PassiveLogParsers.uint64Value(usage["cacheRead"] ?? usage["cache_read"] ?? usage["cache_read_tokens"])
        let cacheWrite = PassiveLogParsers.uint64Value(usage["cacheWrite"] ?? usage["cache_write"] ?? usage["cache_write_tokens"])
        let reasoning = PassiveLogParsers.uint64Value(usage["reasoning"] ?? usage["reasoning_tokens"])
        let sum = input &+ output &+ cacheRead &+ cacheWrite &+ reasoning
        let explicitTotal = PassiveLogParsers.uint64Value(usage["totalTokens"] ?? usage["total_tokens"])
        let total = sum > 0 ? sum : explicitTotal
        guard total > 0 else { return nil }

        let sid = PassiveLogParsers.firstNonEmptyString([obj["sessionId"], obj["session_id"]])
            ?? sessionID(from: fileURL)
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["timestamp"])
            ?? PassiveLogParsers.parseEpochTimestamp(msg["timestamp"])
            ?? fallbackTimestamp
        let entryID = PassiveLogParsers.firstNonEmptyString([obj["id"], msg["id"]])
            ?? "\(Int64(timestamp.timeIntervalSince1970 * 1000))"

        return TokenUsageSample(
            tool: tool,
            scopeKey: "\(tool.rawValue):\(sid):\(entryID)",
            observedTotalTokens: total,
            timestamp: timestamp
        )
    }

    /// Parses `~/.omp/run/session-owners/<sid>` (plain PID or JSON containing `pid`).
    public static func parseOMPOwnerPID(data: Data) -> Int32? {
        if let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let num = obj["pid"] as? NSNumber, num.int32Value > 0 {
            return num.int32Value
        }
        if let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           let pid = Int32(text), pid > 0 {
            return pid
        }
        return nil
    }
}

// MARK: - xAI Grok Build (~/.grok/sessions/<enc-cwd>/<uuid>/{events,updates}.jsonl + active_sessions.json)

public enum GrokBuildParser {
    public struct ActiveSessionRecord: Sendable, Equatable {
        public let sessionID: String
        public let pid: Int32
        public let cwd: String?

        public init(sessionID: String, pid: Int32, cwd: String? = nil) {
            self.sessionID = sessionID
            self.pid = pid
            self.cwd = cwd
        }
    }

    public static func sessionID(from fileURL: URL) -> String {
        let parent = fileURL.deletingLastPathComponent().lastPathComponent
        return parent.isEmpty ? fileURL.deletingPathExtension().lastPathComponent : parent
    }

    public static func parseActiveSessions(data: Data) -> [ActiveSessionRecord] {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var records: [ActiveSessionRecord] = []

        func appendEntry(sid: String?, obj: [String: Any]) {
            let resolvedSID = sid ?? PassiveLogParsers.firstNonEmptyString([obj["session_id"], obj["sessionId"], obj["id"]])
            guard let resolvedSID, !resolvedSID.isEmpty,
                  let pidNum = obj["pid"] as? NSNumber, pidNum.int32Value > 0
            else { return }
            let cwd = PassiveLogParsers.firstNonEmptyString([obj["cwd"], obj["workspace"], obj["project_path"]])
            records.append(ActiveSessionRecord(sessionID: resolvedSID, pid: pidNum.int32Value, cwd: cwd))
        }

        if let arr = json as? [[String: Any]] {
            for item in arr { appendEntry(sid: nil, obj: item) }
        } else if let dict = json as? [String: Any] {
            if let arr = dict["sessions"] as? [[String: Any]] {
                for item in arr { appendEntry(sid: nil, obj: item) }
            } else {
                for (key, value) in dict {
                    if let sub = value as? [String: Any] {
                        appendEntry(sid: key, obj: sub)
                    } else if let pidNum = value as? NSNumber, pidNum.int32Value > 0 {
                        records.append(ActiveSessionRecord(sessionID: key, pid: pidNum.int32Value))
                    }
                }
            }
        }
        return records
    }

    public static func parseEventLine(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> RawAgentEvent? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let sid = PassiveLogParsers.firstNonEmptyString([obj["session_id"], obj["sessionId"]])
            ?? sessionID(from: fileURL)
        guard !sid.isEmpty else { return nil }
        let cwd = PassiveLogParsers.firstNonEmptyString([obj["cwd"], obj["workspace"]])
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["timestamp"] ?? obj["ts"]) ?? fallbackTimestamp
        let key = CanonicalSessionKey(tool: .grok, nativeSessionID: sid)
        let type = (PassiveLogParsers.firstNonEmptyString([obj["type"], obj["event"], obj["kind"]]) ?? "").lowercased()

        switch type {
        case "phase_changed", "phase":
            let phase = (PassiveLogParsers.firstNonEmptyString([obj["phase"], obj["to"], obj["state"]]) ?? "").lowercased()
            switch phase {
            case "permission_prompt", "awaiting_permission", "approval":
                let tool = PassiveLogParsers.firstNonEmptyString([obj["tool"], obj["tool_name"], obj["toolName"]])
                return RawAgentEvent(key: key, surface: .cli, kind: .waitingApproval(tool.map(PassiveLogParsers.classifyToolName)), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
            case "waiting_input", "user_input":
                return RawAgentEvent(key: key, surface: .cli, kind: .waitingInput, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
            case "tool_execution", "executing_tool":
                let tool = PassiveLogParsers.firstNonEmptyString([obj["tool"], obj["tool_name"], obj["toolName"]]) ?? ""
                return RawAgentEvent(key: key, surface: .cli, kind: .toolStarted(PassiveLogParsers.classifyToolName(tool)), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
            case "waiting_for_model", "streaming_reasoning", "streaming_text", "thinking":
                return RawAgentEvent(key: key, surface: .cli, kind: .turnStarted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
            case "compacting":
                return RawAgentEvent(key: key, surface: .cli, kind: .compacting, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
            case "idle", "completed":
                return RawAgentEvent(key: key, surface: .cli, kind: .turnCompleted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
            default:
                return nil
            }

        case "permission_requested", "approval_requested":
            let tool = PassiveLogParsers.firstNonEmptyString([obj["tool"], obj["tool_name"], obj["toolName"]])
            return RawAgentEvent(key: key, surface: .cli, kind: .waitingApproval(tool.map(PassiveLogParsers.classifyToolName)), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

        case "permission_resolved", "tool_completed", "tool_result":
            return RawAgentEvent(key: key, surface: .cli, kind: .toolCompleted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

        case "tool_started", "tool_call":
            let tool = PassiveLogParsers.firstNonEmptyString([obj["tool"], obj["tool_name"], obj["toolName"]]) ?? ""
            return RawAgentEvent(key: key, surface: .cli, kind: .toolStarted(PassiveLogParsers.classifyToolName(tool)), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

        case "turn_started", "user_message":
            return RawAgentEvent(key: key, surface: .cli, kind: .turnStarted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

        case "turn_completed", "turn_finished", "session_idle":
            return RawAgentEvent(key: key, surface: .cli, kind: .turnCompleted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

        case "cancelled", "canceled", "aborted", "turn_aborted":
            return RawAgentEvent(key: key, surface: .cli, kind: .turnFailed(.interrupted), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

        case "error", "turn_failed":
            return RawAgentEvent(key: key, surface: .cli, kind: .turnFailed(.failed), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

        default:
            return nil
        }
    }

    public static func parseTokenUsage(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> TokenUsageSample? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let usage = (obj["usage"] as? [String: Any])
            ?? (obj["tokenUsage"] as? [String: Any])
            ?? obj
        // Grok inputTokens ALREADY includes cachedReadTokens — never double-count cachedReadTokens.
        let input = PassiveLogParsers.uint64Value(usage["inputTokens"] ?? usage["input_tokens"])
        let cached = PassiveLogParsers.uint64Value(usage["cachedReadTokens"] ?? usage["cached_read_tokens"])
        let output = PassiveLogParsers.uint64Value(usage["outputTokens"] ?? usage["output_tokens"])
        let reasoning = PassiveLogParsers.uint64Value(usage["reasoningTokens"] ?? usage["reasoning_tokens"])
        let effectiveInput = max(input, cached)
        let total = effectiveInput &+ output &+ reasoning
        guard total > 0 else { return nil }

        let sid = PassiveLogParsers.firstNonEmptyString([obj["session_id"], obj["sessionId"]])
            ?? sessionID(from: fileURL)
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["timestamp"] ?? obj["ts"]) ?? fallbackTimestamp
        let scopeSuffix = PassiveLogParsers.firstNonEmptyString([obj["turn_id"], obj["turnId"], obj["id"]]) ?? "cumulative"

        return TokenUsageSample(
            tool: .grok,
            scopeKey: "grok:\(sid):\(scopeSuffix)",
            observedTotalTokens: total,
            timestamp: timestamp
        )
    }
}

// MARK: - Meta Muse Code (~/.local/share/muse/sessions/YYYY/MM/DD/<uuidv7>/session.jsonl)

public enum MuseCodeParser {
    public static func sessionID(from fileURL: URL) -> String {
        fileURL.deletingLastPathComponent().lastPathComponent
    }

    public static func parse(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> RawAgentEvent? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let sid = PassiveLogParsers.firstNonEmptyString([obj["session_id"], obj["sessionId"]])
            ?? sessionID(from: fileURL)
        guard !sid.isEmpty else { return nil }
        let payload = (obj["payload"] as? [String: Any]) ?? (obj["data"] as? [String: Any]) ?? obj
        let cwd = PassiveLogParsers.firstNonEmptyString([payload["cwd"], obj["cwd"], payload["workspace"]])
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["timestamp"] ?? obj["ts"] ?? obj["created_at"]) ?? fallbackTimestamp
        let key = CanonicalSessionKey(tool: .muse, nativeSessionID: sid)
        let type = (PassiveLogParsers.firstNonEmptyString([obj["type"], obj["event"], obj["kind"]]) ?? "").lowercased()

        switch type {
        case "session.started", "session_started", "route_facts":
            return RawAgentEvent(key: key, surface: .cli, kind: .sessionStarted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

        case "approval.requested", "permission.requested":
            let tool = PassiveLogParsers.firstNonEmptyString([payload["tool"], payload["tool_name"], payload["toolName"]])
            return RawAgentEvent(key: key, surface: .cli, kind: .waitingApproval(tool.map(PassiveLogParsers.classifyToolName)), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

        case "input.requested", "question.requested":
            return RawAgentEvent(key: key, surface: .cli, kind: .waitingInput, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

        case "decision_applied", "approval.resolved", "tool.completed", "tool_completed", "tool_result":
            return RawAgentEvent(key: key, surface: .cli, kind: .toolCompleted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

        case "tool.started", "tool_started", "tool_call", "tool.execution_start":
            let tool = PassiveLogParsers.firstNonEmptyString([payload["tool"], payload["tool_name"], payload["name"]]) ?? ""
            return RawAgentEvent(key: key, surface: .cli, kind: .toolStarted(PassiveLogParsers.classifyToolName(tool)), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

        case "user_message", "turn.started", "turn_started", "model_started":
            return RawAgentEvent(key: key, surface: .cli, kind: .turnStarted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

        case "compaction.started", "compacting":
            return RawAgentEvent(key: key, surface: .cli, kind: .compacting, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

        case "turn.completed", "turn_completed", "session.idle":
            return RawAgentEvent(key: key, surface: .cli, kind: .turnCompleted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

        case "turn.cancelled", "turn.aborted", "aborted":
            return RawAgentEvent(key: key, surface: .cli, kind: .turnFailed(.interrupted), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

        case "error", "turn.failed", "model_failed":
            return RawAgentEvent(key: key, surface: .cli, kind: .turnFailed(.failed), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)

        default:
            return nil
        }
    }

    public static func parseTokenUsage(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> TokenUsageSample? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let payload = (obj["payload"] as? [String: Any]) ?? (obj["data"] as? [String: Any]) ?? obj
        guard let usage = (payload["usage"] as? [String: Any]) ?? (obj["usage"] as? [String: Any]) else {
            return nil
        }

        let input = PassiveLogParsers.uint64Value(usage["input_tokens"] ?? usage["inputTokens"])
        let output = PassiveLogParsers.uint64Value(usage["output_tokens"] ?? usage["outputTokens"])
        let cacheRead = PassiveLogParsers.uint64Value(usage["cache_read_tokens"] ?? usage["cached_tokens"] ?? usage["cacheReadTokens"])
        let cacheWrite = PassiveLogParsers.uint64Value(usage["cache_write_tokens"] ?? usage["cacheWriteTokens"])
        let reasoning = PassiveLogParsers.uint64Value(usage["reasoning_tokens"] ?? usage["reasoningTokens"])
        let total = input &+ output &+ cacheRead &+ cacheWrite &+ reasoning
        guard total > 0 else { return nil }

        let sid = PassiveLogParsers.firstNonEmptyString([obj["session_id"], obj["sessionId"]])
            ?? sessionID(from: fileURL)
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["timestamp"] ?? obj["ts"]) ?? fallbackTimestamp
        let eventID = PassiveLogParsers.firstNonEmptyString([obj["id"], obj["event_id"], payload["turn_id"]])
            ?? "\(Int64(timestamp.timeIntervalSince1970 * 1000))"

        return TokenUsageSample(
            tool: .muse,
            scopeKey: "muse:\(sid):\(eventID)",
            observedTotalTokens: total,
            timestamp: timestamp
        )
    }
}

// MARK: - Tencent CodeBuddy (~/.codebuddy/projects/<cwd>/<sid>.jsonl)

public enum CodeBuddyParser {
    private static func isHostInjectedMetaRow(_ obj: [String: Any]) -> Bool {
        if (obj["skipRun"] as? Bool) == true || (obj["isMeta"] as? Bool) == true || (obj["isSubAgent"] as? Bool) == true {
            return true
        }
        if let pd = obj["providerData"] as? [String: Any] {
            if (pd["skipRun"] as? Bool) == true || (pd["isMeta"] as? Bool) == true || (pd["isSubAgent"] as? Bool) == true {
                return true
            }
        }
        return false
    }

    public static func parse(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> RawAgentEvent? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              !isHostInjectedMetaRow(obj)
        else { return nil }

        let sid = PassiveLogParsers.firstNonEmptyString([obj["sessionId"], obj["session_id"]])
            ?? fileURL.deletingPathExtension().lastPathComponent
        guard !sid.isEmpty else { return nil }

        let cwd = PassiveLogParsers.firstNonEmptyString([obj["cwd"], obj["workspace"]])
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["timestamp"] ?? obj["createdAt"]) ?? fallbackTimestamp
        let key = CanonicalSessionKey(tool: .codebuddy, nativeSessionID: sid)
        let type = (obj["type"] as? String ?? "").lowercased()
        let role = (obj["role"] as? String ?? "").lowercased()

        if type == "function_call" || type == "tool_call" {
            let name = PassiveLogParsers.firstNonEmptyString([obj["name"], obj["toolName"]]) ?? ""
            if name.lowercased().contains("ask_user") || name.lowercased().contains("question") {
                return RawAgentEvent(key: key, surface: .cli, kind: .waitingInput, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
            }
            return RawAgentEvent(key: key, surface: .cli, kind: .toolStarted(PassiveLogParsers.classifyToolName(name)), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
        }

        if type == "function_call_output" || type == "tool_result" {
            return RawAgentEvent(key: key, surface: .cli, kind: .toolCompleted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
        }

        if type == "error" {
            return RawAgentEvent(key: key, surface: .cli, kind: .turnFailed(.failed), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
        }

        if role == "user" || type == "user" {
            return RawAgentEvent(key: key, surface: .cli, kind: .turnStarted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
        }

        if role == "assistant" || type == "assistant" || type == "message" {
            if let content = obj["content"] as? [[String: Any]] {
                for block in content {
                    let bType = (block["type"] as? String ?? "").lowercased()
                    if bType == "tool_use" || bType == "function_call" {
                        let name = PassiveLogParsers.firstNonEmptyString([block["name"]]) ?? ""
                        return RawAgentEvent(key: key, surface: .cli, kind: .toolStarted(PassiveLogParsers.classifyToolName(name)), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
                    }
                }
            }
            if role == "assistant" || type == "assistant" || (obj["status"] as? String)?.lowercased() == "completed" {
                return RawAgentEvent(key: key, surface: .cli, kind: .turnCompleted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
            }
        }

        return nil
    }

    /// 94% of CodeBuddy token usage lives on `function_call` rows; deduplicate by `providerData.messageId`.
    public static func parseTokenUsage(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> TokenUsageSample? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              !isHostInjectedMetaRow(obj)
        else { return nil }

        let pd = obj["providerData"] as? [String: Any]
        let msg = obj["message"] as? [String: Any]
        guard let usage = (obj["usage"] as? [String: Any])
            ?? (pd?["usage"] as? [String: Any])
            ?? (msg?["usage"] as? [String: Any])
        else { return nil }

        let input = PassiveLogParsers.uint64Value(usage["input_tokens"] ?? usage["inputTokens"] ?? usage["prompt_tokens"])
        let output = PassiveLogParsers.uint64Value(usage["output_tokens"] ?? usage["outputTokens"] ?? usage["completion_tokens"])
        let cacheRead = PassiveLogParsers.uint64Value(usage["cache_read_input_tokens"] ?? usage["cache_read_tokens"] ?? usage["cacheReadTokens"])
        let cacheWrite = PassiveLogParsers.uint64Value(usage["cache_creation_input_tokens"] ?? usage["cache_write_tokens"] ?? usage["cacheWriteTokens"])
        let reasoning = PassiveLogParsers.uint64Value(usage["reasoning_tokens"] ?? usage["reasoningTokens"])
        let explicitTotal = PassiveLogParsers.uint64Value(usage["total_tokens"] ?? usage["totalTokens"])
        let sum = input &+ output &+ cacheRead &+ cacheWrite &+ reasoning
        let total = max(sum, explicitTotal)
        guard total > 0 else { return nil }

        let sid = PassiveLogParsers.firstNonEmptyString([obj["sessionId"], obj["session_id"]])
            ?? fileURL.deletingPathExtension().lastPathComponent
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["timestamp"] ?? obj["createdAt"]) ?? fallbackTimestamp
        let msgID = PassiveLogParsers.firstNonEmptyString([pd?["messageId"], obj["messageId"], obj["id"]])
            ?? "\(Int64(timestamp.timeIntervalSince1970 * 1000))"

        return TokenUsageSample(
            tool: .codebuddy,
            scopeKey: "codebuddy:\(sid):\(msgID)",
            observedTotalTokens: total,
            timestamp: timestamp
        )
    }
}

// MARK: - AWS Kiro CLI (~/.kiro/sessions/<hash>/sess_<uuid>/messages.jsonl & cli/<uuid>.jsonl)

public enum KiroCLIParser {
    public static func sessionID(from fileURL: URL) -> String {
        if fileURL.lastPathComponent == "messages.jsonl" {
            return fileURL.deletingLastPathComponent().lastPathComponent
        }
        return fileURL.deletingPathExtension().lastPathComponent
    }

    public static func parse(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> RawAgentEvent? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let sid = PassiveLogParsers.firstNonEmptyString([obj["session_id"], obj["sessionId"]])
            ?? sessionID(from: fileURL)
        guard !sid.isEmpty else { return nil }

        let cwd = PassiveLogParsers.firstNonEmptyString([obj["cwd"], obj["workspace"]])
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["timestamp"] ?? obj["created_at"]) ?? fallbackTimestamp
        let key = CanonicalSessionKey(tool: .kiro, nativeSessionID: sid)
        let type = (PassiveLogParsers.firstNonEmptyString([obj["type"], obj["kind"]]) ?? "").lowercased()

        if type == "pending_interaction" || obj["pending_interaction"] != nil {
            let interaction = (obj["pending_interaction"] as? [String: Any]) ?? obj
            let iKind = (PassiveLogParsers.firstNonEmptyString([interaction["kind"], interaction["type"]]) ?? "").lowercased()
            if iKind.contains("question") || iKind.contains("input") {
                return RawAgentEvent(key: key, surface: .cli, kind: .waitingInput, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
            }
            let tool = PassiveLogParsers.firstNonEmptyString([interaction["tool"], interaction["tool_name"]])
            return RawAgentEvent(key: key, surface: .cli, kind: .waitingApproval(tool.map(PassiveLogParsers.classifyToolName)), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
        }

        if type == "error" {
            return RawAgentEvent(key: key, surface: .cli, kind: .turnFailed(.failed), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
        }

        let role = (obj["role"] as? String ?? "").lowercased()
        if role == "user" || type == "user" {
            if let blocks = obj["content"] as? [[String: Any]],
               blocks.contains(where: { ($0["type"] as? String)?.lowercased().contains("tool_result") == true }) {
                return RawAgentEvent(key: key, surface: .cli, kind: .toolCompleted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
            }
            return RawAgentEvent(key: key, surface: .cli, kind: .turnStarted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
        }

        if role == "tool" || type == "tool_result" {
            return RawAgentEvent(key: key, surface: .cli, kind: .toolCompleted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
        }

        if role == "assistant" || type == "assistant" {
            if let toolUses = (obj["tool_uses"] as? [[String: Any]]) ?? (obj["toolCalls"] as? [[String: Any]]),
               let last = toolUses.last,
               let name = PassiveLogParsers.firstNonEmptyString([last["name"], last["toolName"]]) {
                return RawAgentEvent(key: key, surface: .cli, kind: .toolStarted(PassiveLogParsers.classifyToolName(name)), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
            }
            if let blocks = obj["content"] as? [[String: Any]] {
                for block in blocks.reversed() {
                    let bType = (block["type"] as? String ?? "").lowercased()
                    if bType == "tool_use" || bType == "tooluse" {
                        let name = PassiveLogParsers.firstNonEmptyString([block["name"]]) ?? ""
                        return RawAgentEvent(key: key, surface: .cli, kind: .toolStarted(PassiveLogParsers.classifyToolName(name)), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
                    }
                }
            }
            return RawAgentEvent(key: key, surface: .cli, kind: .turnCompleted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
        }

        return nil
    }

    public static func parseTokenUsage(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> TokenUsageSample? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let usage = (obj["usage"] as? [String: Any]) ?? (obj["tokenUsage"] as? [String: Any])
        else { return nil }

        let input = PassiveLogParsers.uint64Value(usage["input_tokens"] ?? usage["inputTokens"])
        let output = PassiveLogParsers.uint64Value(usage["output_tokens"] ?? usage["outputTokens"])
        let cacheRead = PassiveLogParsers.uint64Value(usage["cache_read_tokens"] ?? usage["cacheReadTokens"])
        let cacheWrite = PassiveLogParsers.uint64Value(usage["cache_write_tokens"] ?? usage["cacheWriteTokens"])
        let total = input &+ output &+ cacheRead &+ cacheWrite
        guard total > 0 else { return nil }

        let sid = PassiveLogParsers.firstNonEmptyString([obj["session_id"], obj["sessionId"]])
            ?? sessionID(from: fileURL)
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["timestamp"]) ?? fallbackTimestamp
        let msgID = PassiveLogParsers.firstNonEmptyString([obj["id"], obj["message_id"]])
            ?? "\(Int64(timestamp.timeIntervalSince1970 * 1000))"

        return TokenUsageSample(tool: .kiro, scopeKey: "kiro:\(sid):\(msgID)", observedTotalTokens: total, timestamp: timestamp)
    }
}

// MARK: - Factory Droid (~/.factory/sessions/<projectKey>/<uuid>.{jsonl,settings.json})

public enum FactoryDroidParser {
    public static func parse(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> RawAgentEvent? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let sid = PassiveLogParsers.firstNonEmptyString([obj["sessionId"], obj["session_id"]])
            ?? fileURL.deletingPathExtension().lastPathComponent
        guard !sid.isEmpty else { return nil }

        let cwd = PassiveLogParsers.firstNonEmptyString([obj["cwd"], obj["workingDirectory"]])
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["timestamp"]) ?? fallbackTimestamp
        let key = CanonicalSessionKey(tool: .droid, nativeSessionID: sid)
        let type = (obj["type"] as? String ?? "").lowercased()

        switch type {
        case "session_start":
            return RawAgentEvent(key: key, surface: .cli, kind: .sessionStarted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
        case "compaction_state":
            return RawAgentEvent(key: key, surface: .cli, kind: .compacting, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
        case "error":
            return RawAgentEvent(key: key, surface: .cli, kind: .turnFailed(.failed), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
        case "message":
            let msg = (obj["message"] as? [String: Any]) ?? obj
            let role = (msg["role"] as? String ?? "").lowercased()
            if role == "user" {
                if let blocks = msg["content"] as? [[String: Any]],
                   blocks.contains(where: { ($0["type"] as? String) == "tool_result" }) {
                    return RawAgentEvent(key: key, surface: .cli, kind: .toolCompleted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
                }
                return RawAgentEvent(key: key, surface: .cli, kind: .turnStarted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
            }
            if role == "assistant" {
                if let blocks = msg["content"] as? [[String: Any]] {
                    for block in blocks.reversed() {
                        let bType = (block["type"] as? String ?? "").lowercased()
                        if bType == "tool_use" {
                            let name = PassiveLogParsers.firstNonEmptyString([block["name"]]) ?? ""
                            return RawAgentEvent(key: key, surface: .cli, kind: .toolStarted(PassiveLogParsers.classifyToolName(name)), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
                        }
                        if bType == "thinking" {
                            return RawAgentEvent(key: key, surface: .cli, kind: .turnStarted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
                        }
                    }
                }
                return RawAgentEvent(key: key, surface: .cli, kind: .turnCompleted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
            }
            return nil
        default:
            return nil
        }
    }

    public static func parseSettingsTokenUsage(
        data: Data,
        sessionID: String,
        timestamp: Date
    ) -> TokenUsageSample? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let usage = (obj["tokenUsage"] as? [String: Any]) ?? (obj["usage"] as? [String: Any])
        else { return nil }

        let input = PassiveLogParsers.uint64Value(usage["inputTokens"] ?? usage["input_tokens"])
        let output = PassiveLogParsers.uint64Value(usage["outputTokens"] ?? usage["output_tokens"])
        let cacheCreate = PassiveLogParsers.uint64Value(usage["cacheCreationTokens"] ?? usage["cache_creation_tokens"])
        let cacheRead = PassiveLogParsers.uint64Value(usage["cacheReadTokens"] ?? usage["cache_read_tokens"])
        let thinking = PassiveLogParsers.uint64Value(usage["thinkingTokens"] ?? usage["thinking_tokens"])
        let total = input &+ output &+ cacheCreate &+ cacheRead &+ thinking
        guard total > 0 else { return nil }

        return TokenUsageSample(tool: .droid, scopeKey: "droid:settings:\(sessionID)", observedTotalTokens: total, timestamp: timestamp)
    }
}

// MARK: - DeepSeek Reasonix (~/.reasonix/projects/<slug>/sessions/<stem>.{events,adjudication,execution,wire}.jsonl)

public enum ReasonixParser {
    public static func sessionID(from fileURL: URL) -> String {
        let name = fileURL.lastPathComponent
        for suffix in [".adjudication.jsonl", ".events.jsonl", ".execution.jsonl", ".wire.jsonl", ".lease.json"] {
            if name.hasSuffix(suffix) {
                return String(name.dropLast(suffix.count))
            }
        }
        return fileURL.deletingPathExtension().lastPathComponent
    }

    public static func isSupportedSessionFile(_ name: String) -> Bool {
        name.hasSuffix(".adjudication.jsonl")
            || name.hasSuffix(".events.jsonl")
            || name.hasSuffix(".execution.jsonl")
            || name.hasSuffix(".wire.jsonl")
    }

    public static func parseLeasePID(data: Data) -> Int32? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let num = obj["pid"] as? NSNumber, num.int32Value > 0
        else { return nil }
        return num.int32Value
    }

    public static func parse(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> RawAgentEvent? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let sid = PassiveLogParsers.firstNonEmptyString([obj["session_id"], obj["sessionId"]])
            ?? sessionID(from: fileURL)
        guard !sid.isEmpty else { return nil }
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["timestamp"] ?? obj["ts"]) ?? fallbackTimestamp
        let key = CanonicalSessionKey(tool: .reasonix, nativeSessionID: sid)
        let name = fileURL.lastPathComponent

        if name.hasSuffix(".adjudication.jsonl") {
            let status = (obj["status"] as? String ?? "").lowercased()
            let tool = PassiveLogParsers.firstNonEmptyString([obj["tool"], obj["tool_name"], obj["action"]])
            if status == "open" || status == "pending" {
                return RawAgentEvent(key: key, surface: .cli, kind: .waitingApproval(tool.map(PassiveLogParsers.classifyToolName)), timestamp: timestamp, signalOrigin: .passive)
            }
            if status == "approved" || status == "denied" || status == "resolved" || status == "closed" {
                return RawAgentEvent(key: key, surface: .cli, kind: .toolCompleted, timestamp: timestamp, signalOrigin: .passive)
            }
            return nil
        }

        let type = (PassiveLogParsers.firstNonEmptyString([obj["type"], obj["event"], obj["kind"]]) ?? "").lowercased()
        switch type {
        case "turn_started", "user_message", "request_started":
            return RawAgentEvent(key: key, surface: .cli, kind: .turnStarted, timestamp: timestamp, signalOrigin: .passive)
        case "tool_started", "tool_call", "command_started":
            let tool = PassiveLogParsers.firstNonEmptyString([obj["tool"], obj["tool_name"], obj["name"]]) ?? ""
            return RawAgentEvent(key: key, surface: .cli, kind: .toolStarted(PassiveLogParsers.classifyToolName(tool)), timestamp: timestamp, signalOrigin: .passive)
        case "tool_completed", "tool_result", "command_completed":
            return RawAgentEvent(key: key, surface: .cli, kind: .toolCompleted, timestamp: timestamp, signalOrigin: .passive)
        case "turn_completed", "completed", "idle":
            return RawAgentEvent(key: key, surface: .cli, kind: .turnCompleted, timestamp: timestamp, signalOrigin: .passive)
        case "aborted", "cancelled", "canceled":
            return RawAgentEvent(key: key, surface: .cli, kind: .turnFailed(.interrupted), timestamp: timestamp, signalOrigin: .passive)
        case "error", "failed":
            return RawAgentEvent(key: key, surface: .cli, kind: .turnFailed(.failed), timestamp: timestamp, signalOrigin: .passive)
        default:
            return nil
        }
    }

    public static func parseTokenUsage(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> TokenUsageSample? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let usage = (obj["usage"] as? [String: Any]) ?? (obj["tokens"] as? [String: Any])
        else { return nil }

        let input = PassiveLogParsers.uint64Value(usage["input_tokens"] ?? usage["inputTokens"])
        let output = PassiveLogParsers.uint64Value(usage["output_tokens"] ?? usage["outputTokens"])
        let cacheRead = PassiveLogParsers.uint64Value(usage["cache_read_tokens"] ?? usage["cacheReadTokens"])
        let cacheWrite = PassiveLogParsers.uint64Value(usage["cache_write_tokens"] ?? usage["cacheWriteTokens"])
        let reasoning = PassiveLogParsers.uint64Value(usage["reasoning_tokens"] ?? usage["reasoningTokens"])
        let total = input &+ output &+ cacheRead &+ cacheWrite &+ reasoning
        guard total > 0 else { return nil }

        let sid = PassiveLogParsers.firstNonEmptyString([obj["session_id"], obj["sessionId"]]) ?? sessionID(from: fileURL)
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["timestamp"] ?? obj["ts"]) ?? fallbackTimestamp
        let id = PassiveLogParsers.firstNonEmptyString([obj["id"], obj["turn_id"]]) ?? "\(Int64(timestamp.timeIntervalSince1970 * 1000))"
        return TokenUsageSample(tool: .reasonix, scopeKey: "reasonix:\(sid):\(id)", observedTotalTokens: total, timestamp: timestamp)
    }
}

// MARK: - Prime Agent (~/.prime/agent/{daemon-workers/*/*.recovery.jsonl, sessions/*.jsonl})

public enum PrimeAgentParser {
    public static func sessionID(from fileURL: URL) -> String {
        let name = fileURL.lastPathComponent
        if name.hasSuffix(".recovery.jsonl") {
            return String(name.dropLast(".recovery.jsonl".count))
        }
        return fileURL.deletingPathExtension().lastPathComponent
    }

    public static func parse(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> RawAgentEvent? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        if let depth = obj["rlmDepth"] as? NSNumber, depth.intValue > 0 {
            return nil
        }
        return PiFamilyJSONLParser.parse(line: line, fileURL: fileURL, tool: .primeagent, fallbackTimestamp: fallbackTimestamp)
    }

    public static func parseTokenUsage(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> TokenUsageSample? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        if let depth = obj["rlmDepth"] as? NSNumber, depth.intValue > 0 {
            return nil
        }
        return PiFamilyJSONLParser.parseTokenUsage(line: line, fileURL: fileURL, tool: .primeagent, fallbackTimestamp: fallbackTimestamp)
    }
}

// MARK: - Jcode (~/.jcode/{active_pids,streaming_pids}/ + sessions/*.journal.jsonl)

public enum JcodeParser {
    public static func parsePIDEntry(fileURL: URL) -> Int32? {
        if let pid = Int32(fileURL.deletingPathExtension().lastPathComponent), pid > 0 {
            return pid
        }
        if let text = try? String(contentsOf: fileURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           let pid = Int32(text), pid > 0 {
            return pid
        }
        return nil
    }

    public static func parseJournalLine(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> RawAgentEvent? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let stem = fileURL.lastPathComponent.replacingOccurrences(of: ".journal.jsonl", with: "")
        let sid = PassiveLogParsers.firstNonEmptyString([obj["session_id"], obj["sessionId"]]) ?? stem
        guard !sid.isEmpty else { return nil }

        let cwd = PassiveLogParsers.firstNonEmptyString([obj["cwd"], obj["working_dir"]])
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["timestamp"] ?? obj["ts"]) ?? fallbackTimestamp
        let key = CanonicalSessionKey(tool: .jcode, nativeSessionID: sid)
        let type = (PassiveLogParsers.firstNonEmptyString([obj["type"], obj["event"], obj["kind"]]) ?? "").lowercased()

        switch type {
        case "ask_user", "waiting_input":
            return RawAgentEvent(key: key, surface: .cli, kind: .waitingInput, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
        case "tool_call", "tool_start", "tool_started":
            let tool = PassiveLogParsers.firstNonEmptyString([obj["tool"], obj["name"]]) ?? ""
            if tool.lowercased() == "ask_user" {
                return RawAgentEvent(key: key, surface: .cli, kind: .waitingInput, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
            }
            return RawAgentEvent(key: key, surface: .cli, kind: .toolStarted(PassiveLogParsers.classifyToolName(tool)), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
        case "tool_result", "tool_end":
            return RawAgentEvent(key: key, surface: .cli, kind: .toolCompleted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
        case "user", "user_message", "turn_start":
            return RawAgentEvent(key: key, surface: .cli, kind: .turnStarted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
        case "assistant", "turn_end", "turn_complete":
            return RawAgentEvent(key: key, surface: .cli, kind: .turnCompleted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
        case "error":
            return RawAgentEvent(key: key, surface: .cli, kind: .turnFailed(.failed), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
        default:
            return nil
        }
    }

    public static func parseTokenUsage(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> TokenUsageSample? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let usage = (obj["usage"] as? [String: Any]) ?? (obj["tokens"] as? [String: Any])
        else { return nil }

        let input = PassiveLogParsers.uint64Value(usage["input_tokens"] ?? usage["inputTokens"])
        let output = PassiveLogParsers.uint64Value(usage["output_tokens"] ?? usage["outputTokens"])
        let cacheRead = PassiveLogParsers.uint64Value(usage["cache_read_input_tokens"] ?? usage["cache_read_tokens"])
        let cacheWrite = PassiveLogParsers.uint64Value(usage["cache_creation_input_tokens"] ?? usage["cache_write_tokens"])
        let total = input &+ output &+ cacheRead &+ cacheWrite
        guard total > 0 else { return nil }

        let stem = fileURL.lastPathComponent.replacingOccurrences(of: ".journal.jsonl", with: "")
        let sid = PassiveLogParsers.firstNonEmptyString([obj["session_id"], obj["sessionId"]]) ?? stem
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["timestamp"] ?? obj["ts"]) ?? fallbackTimestamp
        let id = PassiveLogParsers.firstNonEmptyString([obj["id"], obj["turn_id"]]) ?? "\(Int64(timestamp.timeIntervalSince1970 * 1000))"
        return TokenUsageSample(tool: .jcode, scopeKey: "jcode:\(sid):\(id)", observedTotalTokens: total, timestamp: timestamp)
    }
}

// MARK: - Ante (~/.ante/sessions/<ses_ULID>/events.jsonl)

public enum AnteParser {
    public static func sessionID(from fileURL: URL) -> String {
        fileURL.deletingLastPathComponent().lastPathComponent
    }

    public static func parse(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> RawAgentEvent? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let sid = PassiveLogParsers.firstNonEmptyString([obj["session_id"], obj["sessionId"]]) ?? sessionID(from: fileURL)
        guard !sid.isEmpty else { return nil }
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["timestamp"] ?? obj["ts"]) ?? fallbackTimestamp
        let key = CanonicalSessionKey(tool: .ante, nativeSessionID: sid)
        let kind = (PassiveLogParsers.firstNonEmptyString([obj["type"], obj["event"], obj["kind"]]) ?? "").lowercased()

        switch kind {
        case "turnpause", "turn_pause", "approval_requested":
            return RawAgentEvent(key: key, surface: .cli, kind: .waitingInput, timestamp: timestamp, signalOrigin: .passive)
        case "turnstart", "turn_start", "user_message":
            return RawAgentEvent(key: key, surface: .cli, kind: .turnStarted, timestamp: timestamp, signalOrigin: .passive)
        case "toolcallstart", "tool_call_start", "toolcall", "tool_call":
            let tool = PassiveLogParsers.firstNonEmptyString([obj["tool"], obj["name"]]) ?? ""
            return RawAgentEvent(key: key, surface: .cli, kind: .toolStarted(PassiveLogParsers.classifyToolName(tool)), timestamp: timestamp, signalOrigin: .passive)
        case "toolcallend", "tool_call_end", "toolresult", "tool_result":
            return RawAgentEvent(key: key, surface: .cli, kind: .toolCompleted, timestamp: timestamp, signalOrigin: .passive)
        case "turnend", "turn_end", "turncomplete", "turn_complete":
            return RawAgentEvent(key: key, surface: .cli, kind: .turnCompleted, timestamp: timestamp, signalOrigin: .passive)
        case "error", "turnfailed", "turn_failed":
            return RawAgentEvent(key: key, surface: .cli, kind: .turnFailed(.failed), timestamp: timestamp, signalOrigin: .passive)
        default:
            return nil
        }
    }

    public static func parseTokenUsage(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> TokenUsageSample? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let usage = obj["usage"] as? [String: Any]
        else { return nil }

        // Ante protocol input_tokens includes cache.
        let input = PassiveLogParsers.uint64Value(usage["input_tokens"] ?? usage["inputTokens"])
        let cache = PassiveLogParsers.uint64Value(usage["cache_read_tokens"] ?? usage["cached_tokens"])
        let output = PassiveLogParsers.uint64Value(usage["output_tokens"] ?? usage["outputTokens"])
        let reasoning = PassiveLogParsers.uint64Value(usage["reasoning_tokens"] ?? usage["reasoningTokens"])
        let total = max(input, cache) &+ output &+ reasoning
        guard total > 0 else { return nil }

        let sid = PassiveLogParsers.firstNonEmptyString([obj["session_id"], obj["sessionId"]]) ?? sessionID(from: fileURL)
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["timestamp"] ?? obj["ts"]) ?? fallbackTimestamp
        let id = PassiveLogParsers.firstNonEmptyString([obj["id"], obj["turn_id"]]) ?? "\(Int64(timestamp.timeIntervalSince1970 * 1000))"
        return TokenUsageSample(tool: .ante, scopeKey: "ante:\(sid):\(id)", observedTotalTokens: total, timestamp: timestamp)
    }
}

// MARK: - Autohand Code (~/.autohand/active-agents/<id>.json + sessions/<id>/{conversation.jsonl, metadata.json})

public enum AutohandParser {
    public struct ActiveAgentObservation: Sendable, Equatable {
        public let event: RawAgentEvent
        public let pid: Int32?

        public init(event: RawAgentEvent, pid: Int32?) {
            self.event = event
            self.pid = pid
        }
    }

    public static func parseActiveAgentJSON(
        data: Data,
        fileURL: URL,
        fallbackTimestamp: Date,
        pidAlive: (Int32) -> Bool = { _ in true }
    ) -> ActiveAgentObservation? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let sid = PassiveLogParsers.firstNonEmptyString([obj["sessionId"], obj["session_id"], obj["id"]])
            ?? fileURL.deletingPathExtension().lastPathComponent
        guard !sid.isEmpty else { return nil }

        let pid = (obj["pid"] as? NSNumber).flatMap { $0.int32Value > 0 ? $0.int32Value : nil }
        let live = pid.map { pidAlive($0) }
        if live == false { return nil }

        let cwd = PassiveLogParsers.firstNonEmptyString([obj["cwd"], obj["workspace"]])
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["updatedAt"] ?? obj["timestamp"]) ?? fallbackTimestamp
        let status = (obj["status"] as? String ?? "").lowercased()
        let activity = obj["activity"] as? [String: Any]
        let phase = (activity?["phase"] as? String ?? "").lowercased()

        let kind: RawEventKind
        if phase == "waiting_input" || status == "waiting_input" || status == "waiting" {
            kind = .waitingInput
        } else if phase == "waiting_approval" || status == "waiting_approval" {
            kind = .waitingApproval(nil)
        } else if phase == "tool_use" || phase == "tool" {
            let tool = PassiveLogParsers.firstNonEmptyString([activity?["tool"], obj["tool"]]) ?? ""
            kind = .toolStarted(PassiveLogParsers.classifyToolName(tool))
        } else if status == "working" || status == "running" || status == "active" || phase == "thinking" {
            kind = .turnStarted
        } else if status == "error" || status == "failed" {
            kind = .turnFailed(.failed)
        } else if status == "completed" || status == "idle" {
            kind = .turnCompleted
        } else {
            return nil
        }

        let event = RawAgentEvent(
            key: CanonicalSessionKey(tool: .autohand, nativeSessionID: sid),
            surface: .cli,
            kind: kind,
            projectPath: cwd,
            timestamp: timestamp,
            signalOrigin: .passive,
            hasLiveProcessHandle: live
        )
        return ActiveAgentObservation(event: event, pid: pid)
    }

    public static func parseMetadataTokenUsage(
        data: Data,
        sessionID: String,
        timestamp: Date
    ) -> TokenUsageSample? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let usage = (obj["usage"] as? [String: Any]) ?? (obj["tokenUsage"] as? [String: Any])
        else { return nil }

        let input = PassiveLogParsers.uint64Value(usage["inputTokens"] ?? usage["input_tokens"])
        let output = PassiveLogParsers.uint64Value(usage["outputTokens"] ?? usage["output_tokens"])
        let cacheRead = PassiveLogParsers.uint64Value(usage["cacheReadTokens"] ?? usage["cache_read_tokens"])
        let cacheWrite = PassiveLogParsers.uint64Value(usage["cacheWriteTokens"] ?? usage["cache_write_tokens"])
        let total = input &+ output &+ cacheRead &+ cacheWrite
        guard total > 0 else { return nil }
        return TokenUsageSample(tool: .autohand, scopeKey: "autohand:meta:\(sessionID)", observedTotalTokens: total, timestamp: timestamp)
    }
}

// MARK: - Command Code (~/.commandcode/session-messages/<uuid>.json + projects/*/*.jsonl)

public enum CommandCodeParser {
    public static func parseSessionStatusJSON(
        data: Data,
        fileURL: URL,
        fallbackTimestamp: Date,
        pidAlive: (Int32) -> Bool = { _ in true }
    ) -> (event: RawAgentEvent, pid: Int32?)? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let sid = PassiveLogParsers.firstNonEmptyString([obj["sessionId"], obj["session_id"], obj["id"]])
            ?? fileURL.deletingPathExtension().lastPathComponent
        guard !sid.isEmpty else { return nil }

        let pid = (obj["pid"] as? NSNumber).flatMap { $0.int32Value > 0 ? $0.int32Value : nil }
        let live = pid.map { pidAlive($0) }
        if live == false { return nil }

        let cwd = PassiveLogParsers.firstNonEmptyString([obj["cwd"], obj["workspace"]])
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["updatedAt"] ?? obj["timestamp"]) ?? fallbackTimestamp
        let status = (PassiveLogParsers.firstNonEmptyString([obj["status"], obj["state"]]) ?? "").lowercased()

        let kind: RawEventKind
        switch status {
        case "waiting_approval", "approval":
            let tool = PassiveLogParsers.firstNonEmptyString([obj["tool"], obj["toolName"]])
            kind = .waitingApproval(tool.map(PassiveLogParsers.classifyToolName))
        case "waiting_question", "waiting_input":
            kind = .waitingInput
        case "working", "running", "streaming":
            kind = .turnStarted
        case "error", "failed":
            kind = .turnFailed(.failed)
        case "idle", "completed":
            kind = .turnCompleted
        default:
            return nil
        }

        let event = RawAgentEvent(
            key: CanonicalSessionKey(tool: .commandcode, nativeSessionID: sid),
            surface: .cli,
            kind: kind,
            projectPath: cwd,
            timestamp: timestamp,
            signalOrigin: .passive,
            hasLiveProcessHandle: live
        )
        return (event, pid)
    }
}

// MARK: - OpenClaude PID Status (~/.openclaude/sessions/<pid>.json)

public enum OpenClaudeStatusParser {
    public static func parsePIDStatusJSON(
        data: Data,
        fileURL: URL,
        fallbackTimestamp: Date,
        pidAlive: (Int32) -> Bool = { _ in true }
    ) -> (event: RawAgentEvent, pid: Int32?)? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let filenamePID = Int32(fileURL.deletingPathExtension().lastPathComponent)
        let pid = (obj["pid"] as? NSNumber).flatMap { $0.int32Value > 0 ? $0.int32Value : nil } ?? filenamePID
        let live = pid.map { pidAlive($0) }
        if live == false { return nil }

        let sid = PassiveLogParsers.firstNonEmptyString([obj["sessionId"], obj["session_id"]])
            ?? "pid-\(pid ?? 0)"
        let cwd = PassiveLogParsers.firstNonEmptyString([obj["cwd"], obj["workspace"]])
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["updatedAt"] ?? obj["timestamp"]) ?? fallbackTimestamp
        let status = (obj["status"] as? String ?? "").lowercased()
        let waitingFor = (obj["waitingFor"] as? String ?? "").lowercased()

        let kind: RawEventKind
        if status == "waiting" {
            if waitingFor.contains("approval") || waitingFor.contains("permission") || waitingFor.contains("tool") {
                kind = .waitingApproval(nil)
            } else {
                kind = .waitingInput
            }
        } else if status == "busy" || status == "working" || status == "running" {
            kind = .turnStarted
        } else if status == "error" || status == "failed" {
            kind = .turnFailed(.failed)
        } else if status == "idle" || status == "completed" {
            kind = .turnCompleted
        } else {
            return nil
        }

        let event = RawAgentEvent(
            key: CanonicalSessionKey(tool: .openclaude, nativeSessionID: sid),
            surface: .cli,
            kind: kind,
            projectPath: cwd,
            timestamp: timestamp,
            signalOrigin: .passive,
            hasLiveProcessHandle: live
        )
        return (event, pid)
    }
}

// MARK: - Mistral Vibe v3 (~/.vibe/logs/session/unified/<id>/tool-calls.jsonl + meta.json)

public enum MistralVibeParser {
    public static func sessionID(from fileURL: URL) -> String {
        fileURL.deletingLastPathComponent().lastPathComponent
    }

    public static func parseToolCallLine(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> RawAgentEvent? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let sid = PassiveLogParsers.firstNonEmptyString([obj["session_id"], obj["sessionId"]]) ?? sessionID(from: fileURL)
        guard !sid.isEmpty else { return nil }
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["timestamp"] ?? obj["ts"]) ?? fallbackTimestamp
        let key = CanonicalSessionKey(tool: .vibe, nativeSessionID: sid)
        let status = (PassiveLogParsers.firstNonEmptyString([obj["status"], obj["state"], obj["event"]]) ?? "").lowercased()
        let tool = PassiveLogParsers.firstNonEmptyString([obj["tool"], obj["tool_name"], obj["name"]]) ?? ""

        if status == "error" || status == "failed" {
            return RawAgentEvent(key: key, surface: .cli, kind: .turnFailed(.failed), timestamp: timestamp, signalOrigin: .passive)
        }
        if status == "completed" || status == "done" || status == "success" {
            return RawAgentEvent(key: key, surface: .cli, kind: .toolCompleted, timestamp: timestamp, signalOrigin: .passive)
        }
        return RawAgentEvent(key: key, surface: .cli, kind: .toolStarted(PassiveLogParsers.classifyToolName(tool)), timestamp: timestamp, signalOrigin: .passive)
    }

    public static func parseMetaTokenUsage(
        data: Data,
        sessionID: String,
        timestamp: Date
    ) -> TokenUsageSample? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if let usage = obj["usage"] as? [String: Any] {
            let input = PassiveLogParsers.uint64Value(usage["input_tokens"] ?? usage["inputTokens"])
            let output = PassiveLogParsers.uint64Value(usage["output_tokens"] ?? usage["outputTokens"])
            let cacheRead = PassiveLogParsers.uint64Value(usage["cache_read_tokens"] ?? usage["cacheReadTokens"])
            let cacheWrite = PassiveLogParsers.uint64Value(usage["cache_write_tokens"] ?? usage["cacheWriteTokens"])
            let total = input &+ output &+ cacheRead &+ cacheWrite
            if total > 0 {
                return TokenUsageSample(tool: .vibe, scopeKey: "vibe:meta:\(sessionID)", observedTotalTokens: total, timestamp: timestamp)
            }
        }
        let ctx = PassiveLogParsers.uint64Value(obj["context_tokens"] ?? obj["total_tokens"])
        guard ctx > 0 else { return nil }
        return TokenUsageSample(tool: .vibe, scopeKey: "vibe:meta:\(sessionID)", observedTotalTokens: ctx, timestamp: timestamp)
    }
}

// MARK: - Cognition Devin CLI JSONL (~/.local/share/devin/cli/sessions/<id>/log.jsonl)

public enum DevinJSONLParser {
    public static func sessionID(from fileURL: URL) -> String {
        fileURL.deletingLastPathComponent().lastPathComponent
    }

    public static func parse(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> RawAgentEvent? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let sid = PassiveLogParsers.firstNonEmptyString([obj["session_id"], obj["sessionId"]]) ?? sessionID(from: fileURL)
        guard !sid.isEmpty else { return nil }
        let cwd = PassiveLogParsers.firstNonEmptyString([obj["cwd"], obj["workspace"]])
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["timestamp"] ?? obj["ts"]) ?? fallbackTimestamp
        let key = CanonicalSessionKey(tool: .devin, nativeSessionID: sid)
        let type = (PassiveLogParsers.firstNonEmptyString([obj["type"], obj["event"]]) ?? "").lowercased()

        if let toolState = (obj["tool_call_state"] as? String)?.lowercased() {
            if toolState.contains("approval") || toolState.contains("confirm") || toolState.contains("waiting") {
                let tool = PassiveLogParsers.firstNonEmptyString([obj["tool"], obj["tool_name"]])
                return RawAgentEvent(key: key, surface: .cli, kind: .waitingApproval(tool.map(PassiveLogParsers.classifyToolName)), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
            }
            if toolState == "running" || toolState == "executing" {
                let tool = PassiveLogParsers.firstNonEmptyString([obj["tool"], obj["tool_name"]]) ?? ""
                return RawAgentEvent(key: key, surface: .cli, kind: .toolStarted(PassiveLogParsers.classifyToolName(tool)), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
            }
            if toolState == "completed" || toolState == "done" {
                return RawAgentEvent(key: key, surface: .cli, kind: .toolCompleted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
            }
        }

        switch type {
        case "user", "user_message", "turn_start":
            return RawAgentEvent(key: key, surface: .cli, kind: .turnStarted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
        case "tool_call", "tool_start":
            let tool = PassiveLogParsers.firstNonEmptyString([obj["tool"], obj["name"]]) ?? ""
            return RawAgentEvent(key: key, surface: .cli, kind: .toolStarted(PassiveLogParsers.classifyToolName(tool)), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
        case "tool_result", "tool_end":
            return RawAgentEvent(key: key, surface: .cli, kind: .toolCompleted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
        case "assistant", "turn_complete", "completed":
            return RawAgentEvent(key: key, surface: .cli, kind: .turnCompleted, projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
        case "error", "failed":
            return RawAgentEvent(key: key, surface: .cli, kind: .turnFailed(.failed), projectPath: cwd, timestamp: timestamp, signalOrigin: .passive)
        default:
            return nil
        }
    }

    /// Deduplicates per-request metrics by `metadata.request_id`.
    public static func parseTokenUsage(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> TokenUsageSample? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let metrics = (obj["metrics"] as? [String: Any]) ?? (obj["usage"] as? [String: Any])
        else { return nil }

        let input = PassiveLogParsers.uint64Value(metrics["input_tokens"] ?? metrics["inputTokens"])
        let output = PassiveLogParsers.uint64Value(metrics["output_tokens"] ?? metrics["outputTokens"])
        let cacheRead = PassiveLogParsers.uint64Value(metrics["cache_read_tokens"] ?? metrics["cacheReadTokens"])
        let cacheCreate = PassiveLogParsers.uint64Value(metrics["cache_creation_tokens"] ?? metrics["cacheWriteTokens"])
        let total = input &+ output &+ cacheRead &+ cacheCreate
        guard total > 0 else { return nil }

        let sid = PassiveLogParsers.firstNonEmptyString([obj["session_id"], obj["sessionId"]]) ?? sessionID(from: fileURL)
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["timestamp"] ?? obj["ts"]) ?? fallbackTimestamp
        let meta = obj["metadata"] as? [String: Any]
        let reqID = PassiveLogParsers.firstNonEmptyString([meta?["request_id"], obj["request_id"], obj["id"]])
            ?? "\(Int64(timestamp.timeIntervalSince1970 * 1000))"

        return TokenUsageSample(tool: .devin, scopeKey: "devin:\(sid):\(reqID)", observedTotalTokens: total, timestamp: timestamp)
    }
}
