#if canImport(CoreFoundation)
import CoreFoundation
#endif
import Foundation

/// Privacy-safe passive JSONL parsers for Claude Code, OpenAI Codex, and Antigravity.
/// Never reads or retains prompts, responses, command arguments, or file contents.
public enum PassiveLogParsers {
    public static func classifyToolName(_ rawName: String) -> ToolCategory {
        let lower = rawName.lowercased()
        if lower.hasPrefix("mcp__") || lower.hasPrefix("mcp_") || lower.contains("mcp") {
            return .mcp
        }
        switch lower {
        case "bash", "bashoutput", "killshell", "exec_command", "shell", "shell_command", "run_command",
             "command_status", "send_command_input", "shell_execution", "run_terminal_cmd", "terminal", "execute_command":
            return .shell
        case "edit", "write", "multiedit", "notebookedit", "apply_patch", "write_file", "write_to_file",
             "replace_file_content", "multi_replace_file_content", "strreplace", "str_replace", "apply_diff",
             "create_file", "edit_file", "patch_file":
            return .edit
        case "read", "ls", "read_file", "view_file", "view_file_outline", "view_code_item", "list_dir",
             "view", "cat", "read_many_files":
            return .read
        case "glob", "grep", "websearch", "grep_search", "find_by_name", "search_web", "google_search",
             "find_files", "search_files", "codebase_search", "ripgrep":
            return .search
        case "webfetch", "browser", "read_url_content", "browse":
            return .browser
        case "task", "agent", "invoke_subagent", "spawn_agent", "sendmessage", "teamcreate", "delegate_task", "subagent":
            return .subagent
        default:
            return .other
        }
    }

    public static func parseISO8601(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFrac.date(from: value) { return date }
        let basic = ISO8601DateFormatter()
        basic.formatOptions = [.withInternetDateTime]
        return basic.date(from: value)
    }

    /// Parses numeric Unix epoch seconds or milliseconds (ignores booleans/tiny numbers), or ISO-8601 strings.
    public static func parseEpochTimestamp(_ value: Any?) -> Date? {
        guard let value else { return nil }
        if let str = value as? String {
            if let num = Double(str) {
                return dateFromEpochNumber(num)
            }
            return parseISO8601(str)
        }
        if let i64 = value as? Int64 {
            return dateFromEpochNumber(Double(i64))
        }
        if let i = value as? Int {
            return dateFromEpochNumber(Double(i))
        }
        if let d = value as? Double {
            return dateFromEpochNumber(d)
        }
        if let num = value as? NSNumber {
            // Epoch timestamps in seconds (>= 1e6 -> after 1970-01-12) naturally exclude bridged Booleans (0/1).
            return dateFromEpochNumber(num.doubleValue)
        }
        return nil
    }

    private static func dateFromEpochNumber(_ raw: Double) -> Date? {
        guard raw.isFinite, raw > 1_000_000 else { return nil }
        if raw > 1_000_000_000_000 {
            return Date(timeIntervalSince1970: raw / 1000.0)
        }
        return Date(timeIntervalSince1970: raw)
    }

    /// Safely extracts a non-negative integer token count from JSON values, ignoring booleans.
    public static func uint64Value(_ value: Any?) -> UInt64 {
        guard let value else { return 0 }
        if let num = value as? NSNumber {
            #if canImport(CoreFoundation)
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return 0
            }
            #endif
            let signed = num.int64Value
            return signed > 0 ? UInt64(signed) : 0
        }
        if let u64 = value as? UInt64 { return u64 }
        if let i64 = value as? Int64, i64 > 0 { return UInt64(i64) }
        if let i = value as? Int, i > 0 { return UInt64(i) }
        if let d = value as? Double, d.isFinite, d > 0 { return UInt64(d) }
        return 0
    }

    public static func firstNonEmptyString(_ candidates: [Any?]) -> String? {
        for candidate in candidates {
            if let str = candidate as? String, !str.isEmpty {
                return str
            }
        }
        return nil
    }
}

// MARK: - Claude Code & Agent Teams (~/.claude/projects/*/*.jsonl, ~/.claude/teams/*)

public enum ClaudeTranscriptParser {
    private static let interactiveWaitingTools: Set<String> = [
        "AskUserQuestion",
        "ExitPlanMode",
    ]

    public static func parse(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date,
        tool: AgentToolKind = .claude
    ) -> RawAgentEvent? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let type = obj["type"] as? String ?? ""
        let sessionID = (obj["sessionId"] as? String)
            ?? fileURL.deletingPathExtension().lastPathComponent
        guard !sessionID.isEmpty else { return nil }

        let isSidechain = (obj["isSidechain"] as? Bool) == true
        let nativeSessionID: String
        if isSidechain {
            if type == "user", isWarmupPrompt(obj["message"] as? [String: Any]) {
                return nil
            }
            let stem = fileURL.deletingPathExtension().lastPathComponent
            let fallbackAgent = stem.hasPrefix("agent-") ? String(stem.dropFirst(6)) : stem
            let rawAgent = (obj["agentId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let agentID = (rawAgent?.isEmpty == false ? rawAgent! : fallbackAgent)
            nativeSessionID = "\(sessionID)::\(agentID)"
        } else {
            nativeSessionID = sessionID
        }

        let cwd = obj["cwd"] as? String
        let timestamp = PassiveLogParsers.parseISO8601(obj["timestamp"] as? String) ?? fallbackTimestamp
        let key = CanonicalSessionKey(tool: tool, nativeSessionID: nativeSessionID)

        switch type {
        case "user":
            if let message = obj["message"] as? [String: Any],
               let blocks = message["content"] as? [[String: Any]] {
                let hasToolResult = blocks.contains { ($0["type"] as? String) == "tool_result" }
                if hasToolResult {
                    return RawAgentEvent(
                        key: key,
                        surface: .cli,
                        kind: .toolCompleted,
                        projectPath: cwd,
                        timestamp: timestamp,
                        signalOrigin: .passive
                    )
                }
            }
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .turnStarted,
                projectPath: cwd,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "assistant":
            if (obj["isApiErrorMessage"] as? Bool) == true {
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .turnFailed(.failed),
                    projectPath: cwd,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }
            guard let message = obj["message"] as? [String: Any] else { return nil }
            let stopReason = message["stop_reason"] as? String
            let blocks = message["content"] as? [[String: Any]] ?? []

            var toolUseNames: [String] = []
            for block in blocks where (block["type"] as? String) == "tool_use" {
                if let name = block["name"] as? String {
                    toolUseNames.append(name)
                }
            }

            if let waitingTool = toolUseNames.first(where: { interactiveWaitingTools.contains($0) }) {
                _ = waitingTool
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .waitingInput,
                    projectPath: cwd,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }

            if let lastTool = toolUseNames.last {
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .toolStarted(PassiveLogParsers.classifyToolName(lastTool)),
                    projectPath: cwd,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }

            if stopReason == "end_turn" || stopReason == "stop_sequence" {
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .turnCompleted,
                    projectPath: cwd,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }

            if stopReason == "max_tokens" {
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .turnFailed(.interrupted),
                    projectPath: cwd,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }

            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .turnStarted,
                projectPath: cwd,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "system":
            let subtype = obj["subtype"] as? String ?? ""
            if subtype == "compact_boundary" || subtype == "microcompact_boundary" {
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .compacting,
                    projectPath: cwd,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }
            if subtype == "turn_duration" {
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .turnCompleted,
                    projectPath: cwd,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }
            if subtype == "api_error" || (obj["isApiErrorMessage"] as? Bool) == true {
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .turnFailed(.failed),
                    projectPath: cwd,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }
            return nil

        default:
            return nil
        }
    }

    private static func isWarmupPrompt(_ message: [String: Any]?) -> Bool {
        guard let message else { return false }
        if let text = message["content"] as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines) == "Warmup"
        }
        if let blocks = message["content"] as? [[String: Any]], blocks.count == 1,
           let text = blocks[0]["text"] as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines) == "Warmup"
        }
        return false
    }

    public static func parseTokenUsage(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date,
        tool: AgentToolKind = .claude,
        inputIncludesCacheRead: Bool = false
    ) -> TokenUsageSample? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (obj["type"] as? String) == "assistant",
              (obj["isApiErrorMessage"] as? Bool) != true,
              let message = obj["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any]
        else { return nil }

        let input = PassiveLogParsers.uint64Value(usage["input_tokens"])
        let cacheCreate = PassiveLogParsers.uint64Value(usage["cache_creation_input_tokens"])
        let cacheRead = PassiveLogParsers.uint64Value(usage["cache_read_input_tokens"])
        let output = PassiveLogParsers.uint64Value(usage["output_tokens"])
        let effectiveInput = inputIncludesCacheRead ? max(input, cacheRead) : (input &+ cacheRead)
        let total = effectiveInput &+ cacheCreate &+ output
        guard total > 0 else { return nil }

        let timestamp = PassiveLogParsers.parseISO8601(obj["timestamp"] as? String) ?? fallbackTimestamp
        let msgID = (message["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let reqID = (obj["requestId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let prefix = tool.rawValue
        let scopeKey: String
        if let msgID, let reqID {
            scopeKey = "\(prefix):\(msgID):\(reqID)"
        } else if let msgID {
            scopeKey = "\(prefix):\(msgID)"
        } else if let uuid = (obj["uuid"] as? String), !uuid.isEmpty {
            scopeKey = "\(prefix):\(uuid)"
        } else {
            let sid = (obj["sessionId"] as? String) ?? fileURL.deletingPathExtension().lastPathComponent
            let suffix = reqID ?? "\(Int64(timestamp.timeIntervalSince1970 * 1000))"
            scopeKey = "\(prefix):\(sid):\(suffix)"
        }

        return TokenUsageSample(
            tool: tool,
            scopeKey: scopeKey,
            observedTotalTokens: total,
            timestamp: timestamp
        )
    }
}

public enum ClaudeAgentTeamsParser {
    public struct TeamConfig: Sendable, Equatable {
        public let teamName: String
        public let leadSessionID: String?
        public let memberCount: Int
        public let memberNames: Set<String>

        public init(teamName: String, leadSessionID: String?, memberCount: Int, memberNames: Set<String>) {
            self.teamName = teamName
            self.leadSessionID = leadSessionID
            self.memberCount = memberCount
            self.memberNames = memberNames
        }
    }

    public static func parseTeamConfig(data: Data, fallbackTeamName: String) -> TeamConfig? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let teamName = ((obj["teamName"] as? String) ?? (obj["name"] as? String) ?? fallbackTeamName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !teamName.isEmpty else { return nil }

        let leadSessionID = (obj["leadSessionId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let members = obj["members"] as? [[String: Any]] ?? []
        var names: Set<String> = []
        for member in members {
            if let name = member["name"] as? String, !name.isEmpty {
                names.insert(name)
            } else if let agentID = member["agentId"] as? String, !agentID.isEmpty {
                names.insert(agentID)
            }
        }
        return TeamConfig(
            teamName: teamName,
            leadSessionID: (leadSessionID?.isEmpty == false) ? leadSessionID : nil,
            memberCount: members.count,
            memberNames: names
        )
    }

    public static func parseInboxEvents(
        data: Data,
        teamName: String,
        leadSessionID: String?,
        fallbackTimestamp: Date,
        skipCount: Int
    ) -> (events: [RawAgentEvent], totalCount: Int) {
        guard let items = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return ([], 0)
        }
        let startIndex = (skipCount >= 0 && skipCount <= items.count) ? skipCount : 0
        var events: [RawAgentEvent] = []

        for item in items[startIndex...] {
            let timestamp = PassiveLogParsers.parseISO8601(item["timestamp"] as? String) ?? fallbackTimestamp
            let payload: [String: Any]
            if let text = item["text"] as? String,
               let textData = text.data(using: .utf8),
               let parsed = (try? JSONSerialization.jsonObject(with: textData)) as? [String: Any] {
                payload = parsed
            } else {
                payload = item
            }

            let msgType = (payload["type"] as? String ?? "").lowercased()
            let rawAgent = (payload["agent_id"] as? String)
                ?? (payload["agentId"] as? String)
                ?? (item["from"] as? String)
            let agentID = rawAgent?.trimmingCharacters(in: .whitespacesAndNewlines)

            let nativeID: String
            if let leadSessionID, !leadSessionID.isEmpty, let agentID, !agentID.isEmpty {
                nativeID = "\(leadSessionID)::\(agentID)"
            } else if let leadSessionID, !leadSessionID.isEmpty {
                nativeID = leadSessionID
            } else if let agentID, !agentID.isEmpty {
                nativeID = "team:\(teamName)::\(agentID)"
            } else {
                nativeID = "team:\(teamName)"
            }

            let key = CanonicalSessionKey(tool: .claude, nativeSessionID: nativeID)
            switch msgType {
            case "permission_request":
                let toolName = (payload["tool_name"] as? String) ?? (payload["toolName"] as? String)
                events.append(RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .waitingApproval(toolName.map(PassiveLogParsers.classifyToolName)),
                    timestamp: timestamp,
                    signalOrigin: .passive
                ))
            case "plan_approval_request":
                events.append(RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .waitingInput,
                    timestamp: timestamp,
                    signalOrigin: .passive
                ))
            case "shutdown_approved":
                events.append(RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .sessionEnded,
                    timestamp: timestamp,
                    signalOrigin: .passive
                ))
            case "idle_notification":
                // Skip high-frequency 2-4s idle heartbeats so they don't churn Lead/active states.
                continue
            default:
                continue
            }
        }

        return (events, items.count)
    }
}

// MARK: - OpenAI Codex (~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl)

public enum CodexRolloutParser {
    private static let waitingTools: Set<String> = [
        "request_user_input",
        "ask_user",
    ]

    public static func sessionID(from fileURL: URL) -> String {
        let stem = fileURL.deletingPathExtension().lastPathComponent
        // rollout-2026-12-07T09-30-00-<uuid> -> extract trailing UUID if present
        let pattern = #"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"#
        if let range = stem.range(of: pattern, options: .regularExpression) {
            return String(stem[range]).lowercased()
        }
        return stem
    }

    public static func parse(
        line: String,
        fileURL: URL,
        knownSessionID: String? = nil,
        knownSurface: AgentSurface = .unknown,
        fallbackTimestamp: Date,
        tool: AgentToolKind = .codex
    ) -> RawAgentEvent? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = obj["type"] as? String
        else { return nil }

        let payload = obj["payload"] as? [String: Any] ?? [:]
        let timestamp = PassiveLogParsers.parseISO8601(obj["timestamp"] as? String) ?? fallbackTimestamp

        let sessionID = (type == "session_meta" ? (payload["id"] as? String) : nil)
            ?? knownSessionID
            ?? Self.sessionID(from: fileURL)
        guard !sessionID.isEmpty else { return nil }

        let key = CanonicalSessionKey(tool: tool, nativeSessionID: sessionID)

        switch type {
        case "session_meta":
            let cwd = payload["cwd"] as? String
            let surface = detectSurface(payload: payload, fallback: knownSurface)
            return RawAgentEvent(
                key: key,
                surface: surface,
                kind: .sessionStarted,
                projectPath: cwd,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "event_msg":
            let eventType = payload["type"] as? String ?? ""
            switch eventType {
            case "task_started", "user_message", "agent_reasoning":
                return RawAgentEvent(
                    key: key,
                    surface: knownSurface,
                    kind: .turnStarted,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            case "task_complete":
                let hasError: Bool
                if let err = payload["error"], !(err is NSNull) {
                    if let s = err as? String {
                        hasError = !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    } else {
                        hasError = true
                    }
                } else {
                    hasError = false
                }
                return RawAgentEvent(
                    key: key,
                    surface: knownSurface,
                    kind: hasError ? .turnFailed(.failed) : .turnCompleted,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            case "turn_aborted":
                return RawAgentEvent(
                    key: key,
                    surface: knownSurface,
                    kind: .turnFailed(.interrupted),
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            case "rate_limit":
                return RawAgentEvent(
                    key: key,
                    surface: knownSurface,
                    kind: .turnFailed(.rateLimited),
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            case "error":
                return RawAgentEvent(
                    key: key,
                    surface: knownSurface,
                    kind: .turnFailed(.failed),
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            default:
                return nil
            }

        case "response_item":
            let itemType = payload["type"] as? String ?? ""
            switch itemType {
            case "function_call", "custom_tool_call":
                let name = payload["name"] as? String ?? ""
                if waitingTools.contains(name.lowercased()) {
                    return RawAgentEvent(
                        key: key,
                        surface: knownSurface,
                        kind: .waitingInput,
                        timestamp: timestamp,
                        signalOrigin: .passive
                    )
                }
                return RawAgentEvent(
                    key: key,
                    surface: knownSurface,
                    kind: .toolStarted(PassiveLogParsers.classifyToolName(name)),
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            case "function_call_output", "custom_tool_call_output":
                return RawAgentEvent(
                    key: key,
                    surface: knownSurface,
                    kind: .toolCompleted,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            case "reasoning":
                return RawAgentEvent(
                    key: key,
                    surface: knownSurface,
                    kind: .turnStarted,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            default:
                return nil
            }

        case "compacted":
            return RawAgentEvent(
                key: key,
                surface: knownSurface,
                kind: .compacting,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        default:
            return nil
        }
    }

    private static func detectSurface(payload: [String: Any], fallback: AgentSurface) -> AgentSurface {
        let originator = (payload["originator"] as? String ?? "").lowercased()
        let source = (payload["source"] as? String ?? "").lowercased()
        let combined = "\(originator) \(source)"
        if combined.contains("desktop") || combined.contains("app") {
            return .desktop
        }
        if combined.contains("vscode") || combined.contains("ide") {
            return .ide
        }
        if combined.contains("cli") || combined.contains("exec") {
            return .cli
        }
        return fallback
    }

    public static func parseTokenUsage(
        line: String,
        fileURL: URL,
        knownSessionID: String? = nil,
        fallbackTimestamp: Date,
        tool: AgentToolKind = .codex
    ) -> TokenUsageSample? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (obj["type"] as? String) == "event_msg",
              let payload = obj["payload"] as? [String: Any],
              (payload["type"] as? String) == "token_count",
              let info = payload["info"] as? [String: Any],
              let totalUsage = info["total_token_usage"] as? [String: Any]
        else { return nil }

        let explicitTotal = PassiveLogParsers.uint64Value(totalUsage["total_tokens"])
        let fallbackTotal = PassiveLogParsers.uint64Value(totalUsage["input_tokens"])
            &+ PassiveLogParsers.uint64Value(totalUsage["output_tokens"])
        let total = explicitTotal > 0 ? explicitTotal : fallbackTotal
        guard total > 0 else { return nil }

        let sessionID = (knownSessionID?.isEmpty == false ? knownSessionID : nil)
            ?? Self.sessionID(from: fileURL)
        guard !sessionID.isEmpty else { return nil }

        let timestamp = PassiveLogParsers.parseISO8601(obj["timestamp"] as? String) ?? fallbackTimestamp
        return TokenUsageSample(
            tool: tool,
            scopeKey: "\(tool.rawValue):\(sessionID)",
            observedTotalTokens: total,
            timestamp: timestamp
        )
    }
}

// MARK: - Antigravity (~/.gemini/{antigravity-cli,antigravity,antigravity-ide}/brain/<conv-id>/.system_generated/logs/transcript.jsonl)

public enum AntigravityTranscriptParser {
    public static func conversationID(from transcriptURL: URL) -> String? {
        // Supports both flat:   .../brain/<conversation-id>/.system_generated/logs/transcript.jsonl
        // and nested layouts:   .../brain/<ns>/.../<conversation-id>/.system_generated/logs/transcript.jsonl
        let components = transcriptURL.standardizedFileURL.pathComponents
        if let sysIdx = components.firstIndex(of: ".system_generated"), sysIdx > 0 {
            let candidate = components[sysIdx - 1]
            if !candidate.isEmpty, candidate != "brain", candidate != "/" {
                return candidate
            }
        }
        if let idx = components.firstIndex(of: "brain"), idx + 1 < components.count {
            let candidate = components[idx + 1]
            if !candidate.isEmpty, candidate != ".system_generated" {
                return candidate
            }
        }
        return nil
    }

    public static func conversationID(fromDBURL dbURL: URL) -> String? {
        let stem = dbURL.deletingPathExtension().lastPathComponent
        return stem.isEmpty ? nil : stem
    }

    public static func isBackupPath(_ url: URL) -> Bool {
        url.path.contains("antigravity-backup")
    }

    public static func detectSurface(for url: URL) -> AgentSurface {
        let components = url.standardizedFileURL.pathComponents
        if components.contains("antigravity-ide") {
            return .ide
        }
        if components.contains("antigravity") {
            return .desktop
        }
        return .cli
    }

    /// Reads optional `~/.gemini/antigravity-cli/cache/last_conversations.json` mapping workspace path -> conversation ID.
    public static func loadConversationWorkspaces(from cacheURL: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: cacheURL),
              let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return [:] }
        var map: [String: String] = [:]
        for (workspacePath, value) in raw {
            if let convID = value as? String, !convID.isEmpty {
                map[convID] = workspacePath
            } else if let nested = value as? [String: Any],
                      let convID = (nested["conversation_id"] as? String) ?? (nested["id"] as? String),
                      !convID.isEmpty {
                map[convID] = workspacePath
            }
        }
        return map
    }

    public static func parse(
        line: String,
        fileURL: URL,
        surface: AgentSurface? = nil,
        workspacePath: String? = nil,
        lastToolCategory: ToolCategory? = nil,
        fallbackTimestamp: Date
    ) -> RawAgentEvent? {
        guard !isBackupPath(fileURL),
              let conversationID = conversationID(from: fileURL),
              let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let effectiveSurface = surface ?? detectSurface(for: fileURL)
        let payload = obj["payload"] as? [String: Any]

        // Filter daemon background commands so historical lines do not keep sessions falsely working.
        if (obj["is_daemon"] as? Bool) == true
            || (obj["isDaemon"] as? Bool) == true
            || (payload?["is_daemon"] as? Bool) == true
            || (payload?["isDaemon"] as? Bool) == true {
            return nil
        }

        let type = (obj["type"] as? String ?? "").uppercased()
        let status = (obj["status"] as? String ?? "").uppercased()
        let timestamp = PassiveLogParsers.parseISO8601(obj["created_at"] as? String)
            ?? PassiveLogParsers.parseISO8601(obj["timestamp"] as? String)
            ?? fallbackTimestamp
        let key = CanonicalSessionKey(tool: .antigravity, nativeSessionID: conversationID)

        if type == "SYSTEM_MESSAGE" {
            return nil
        }

        // ERROR_MESSAGE can carry status == "DONE"; handle it before generic DONE checks.
        if type == "ERROR_MESSAGE" {
            return RawAgentEvent(
                key: key,
                surface: effectiveSurface,
                kind: .turnFailed(.failed),
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )
        }

        if type == "ASK_QUESTION" || type == "ASK_USER" {
            return RawAgentEvent(
                key: key,
                surface: effectiveSurface,
                kind: .waitingInput,
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )
        }

        if type == "NOTIFY_USER",
           let payload,
           (payload["BlockedOnUser"] as? Bool) == true || (payload["blocked_on_user"] as? Bool) == true {
            return RawAgentEvent(
                key: key,
                surface: effectiveSurface,
                kind: .waitingInput,
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )
        }

        if status == "WAITING" {
            return RawAgentEvent(
                key: key,
                surface: effectiveSurface,
                kind: .waitingApproval(nil),
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )
        }

        if status == "ERROR" || status == "FAILED" {
            return RawAgentEvent(
                key: key,
                surface: effectiveSurface,
                kind: .turnFailed(.failed),
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )
        }

        if status == "CANCELED" || status == "CANCELLED" || status == "INTERRUPTED" {
            return RawAgentEvent(
                key: key,
                surface: effectiveSurface,
                kind: .turnFailed(.interrupted),
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )
        }

        if type == "CHECKPOINT" {
            return RawAgentEvent(
                key: key,
                surface: effectiveSurface,
                kind: .compacting,
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )
        }

        if type == "USER_INPUT" {
            return RawAgentEvent(
                key: key,
                surface: effectiveSurface,
                kind: .turnStarted,
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )
        }

        if type == "PLANNER_RESPONSE" {
            let toolCalls = obj["tool_calls"] as? [[String: Any]] ?? []
            let toolNames = toolCalls.compactMap { $0["name"] as? String }.filter { !$0.isEmpty }
            if toolNames.contains(where: { $0.lowercased() == "ask_question" || $0.lowercased() == "ask_user" }) {
                return RawAgentEvent(
                    key: key,
                    surface: effectiveSurface,
                    kind: .waitingInput,
                    projectPath: workspacePath,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }
            if let lastTool = toolNames.last {
                return RawAgentEvent(
                    key: key,
                    surface: effectiveSurface,
                    kind: .toolStarted(PassiveLogParsers.classifyToolName(lastTool)),
                    projectPath: workspacePath,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }
            if status == "DONE" {
                return RawAgentEvent(
                    key: key,
                    surface: effectiveSurface,
                    kind: .turnCompleted,
                    projectPath: workspacePath,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }
            return RawAgentEvent(
                key: key,
                surface: effectiveSurface,
                kind: .turnStarted,
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )
        }

        // Tool steps (GENERIC inheriting prior PLANNER_RESPONSE tool category, or RUN_COMMAND, VIEW_FILE, etc.)
        if !type.isEmpty {
            if status == "RUNNING" {
                let category: ToolCategory = (type == "GENERIC")
                    ? (lastToolCategory ?? .other)
                    : PassiveLogParsers.classifyToolName(type)
                return RawAgentEvent(
                    key: key,
                    surface: effectiveSurface,
                    kind: .toolStarted(category),
                    projectPath: workspacePath,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }
            if status == "DONE" {
                return RawAgentEvent(
                    key: key,
                    surface: effectiveSurface,
                    kind: .toolCompleted,
                    projectPath: workspacePath,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }
        }

        return nil
    }

    public static func parseTokenUsage(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> TokenUsageSample? {
        guard !isBackupPath(fileURL),
              let conversationID = conversationID(from: fileURL),
              let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let payload = obj["payload"] as? [String: Any]
        if (obj["is_daemon"] as? Bool) == true
            || (obj["isDaemon"] as? Bool) == true
            || (payload?["is_daemon"] as? Bool) == true
            || (payload?["isDaemon"] as? Bool) == true {
            return nil
        }

        let type = (obj["type"] as? String ?? "").uppercased()
        guard type == "PLANNER_RESPONSE" else { return nil }

        let source: [String: Any]
        if obj["input_tokens"] != nil || obj["output_tokens"] != nil || obj["cache_read_tokens"] != nil
            || obj["inputTokens"] != nil || obj["outputTokens"] != nil || obj["cacheReadTokens"] != nil {
            source = obj
        } else {
            source = (obj["usage"] as? [String: Any])
                ?? (payload?["usage"] as? [String: Any])
                ?? payload
                ?? obj
        }

        let input = PassiveLogParsers.uint64Value(source["input_tokens"] ?? source["inputTokens"])
        let output = PassiveLogParsers.uint64Value(source["output_tokens"] ?? source["outputTokens"])
        let cacheRead = PassiveLogParsers.uint64Value(source["cache_read_tokens"] ?? source["cacheReadTokens"])
        let total = input &+ output &+ cacheRead
        guard total > 0 else { return nil }

        let timestamp = PassiveLogParsers.parseISO8601(obj["created_at"] as? String)
            ?? PassiveLogParsers.parseISO8601(obj["timestamp"] as? String)
            ?? fallbackTimestamp

        let stepID: String
        if let stepIndex = (obj["step_index"] as? Int) ?? (obj["stepIndex"] as? Int) ?? (obj["index"] as? Int) {
            stepID = "\(stepIndex)"
        } else if let strID = (obj["id"] as? String) ?? (obj["uuid"] as? String), !strID.isEmpty {
            stepID = strID
        } else {
            stepID = "\(Int64(timestamp.timeIntervalSince1970 * 1000))"
        }

        return TokenUsageSample(
            tool: .antigravity,
            scopeKey: "agy:\(conversationID):\(stepID)",
            observedTotalTokens: total,
            timestamp: timestamp
        )
    }
}
