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
        case "bash", "bashoutput", "killshell", "exec_command", "shell", "shell_command", "run_command", "command_status", "send_command_input":
            return .shell
        case "edit", "write", "multiedit", "notebookedit", "apply_patch", "write_file", "write_to_file", "replace_file_content", "multi_replace_file_content":
            return .edit
        case "read", "ls", "read_file", "view_file", "view_file_outline", "view_code_item", "list_dir":
            return .read
        case "glob", "grep", "websearch", "grep_search", "find_by_name", "search_web", "google_search":
            return .search
        case "webfetch", "browser", "read_url_content", "browse":
            return .browser
        case "task", "agent", "invoke_subagent", "spawn_agent":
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
}

// MARK: - Claude Code (~/.claude/projects/*/*.jsonl)

public enum ClaudeTranscriptParser {
    private static let interactiveWaitingTools: Set<String> = [
        "AskUserQuestion",
        "ExitPlanMode",
    ]

    public static func parse(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> RawAgentEvent? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        // Ignore subagent sidechain noise so each parent session stays clean.
        if (obj["isSidechain"] as? Bool) == true { return nil }

        let type = obj["type"] as? String ?? ""
        let sessionID = (obj["sessionId"] as? String)
            ?? fileURL.deletingPathExtension().lastPathComponent
        guard !sessionID.isEmpty else { return nil }

        let cwd = obj["cwd"] as? String
        let timestamp = PassiveLogParsers.parseISO8601(obj["timestamp"] as? String) ?? fallbackTimestamp
        let key = CanonicalSessionKey(tool: .claude, nativeSessionID: sessionID)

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
        fallbackTimestamp: Date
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

        let key = CanonicalSessionKey(tool: .codex, nativeSessionID: sessionID)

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
                return RawAgentEvent(
                    key: key,
                    surface: knownSurface,
                    kind: .turnCompleted,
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
}

// MARK: - Antigravity (~/.gemini/antigravity-cli/brain/<conv-id>/.system_generated/logs/transcript.jsonl)

public enum AntigravityTranscriptParser {
    public static func conversationID(from transcriptURL: URL) -> String? {
        // .../brain/<conversation-id>/.system_generated/logs/transcript.jsonl
        let components = transcriptURL.standardizedFileURL.pathComponents
        if let idx = components.firstIndex(of: "brain"), idx + 1 < components.count {
            let candidate = components[idx + 1]
            if !candidate.isEmpty, candidate != ".system_generated" {
                return candidate
            }
        }
        return nil
    }

    public static func isBackupPath(_ url: URL) -> Bool {
        url.path.contains("antigravity-backup")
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
        workspacePath: String? = nil,
        fallbackTimestamp: Date
    ) -> RawAgentEvent? {
        guard !isBackupPath(fileURL),
              let conversationID = conversationID(from: fileURL),
              let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let type = (obj["type"] as? String ?? "").uppercased()
        let status = (obj["status"] as? String ?? "").uppercased()
        let timestamp = PassiveLogParsers.parseISO8601(obj["created_at"] as? String)
            ?? PassiveLogParsers.parseISO8601(obj["timestamp"] as? String)
            ?? fallbackTimestamp
        let key = CanonicalSessionKey(tool: .antigravity, nativeSessionID: conversationID)

        if type == "ASK_QUESTION" || type == "ASK_USER" {
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .waitingInput,
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )
        }

        if type == "NOTIFY_USER",
           let payload = obj["payload"] as? [String: Any],
           (payload["BlockedOnUser"] as? Bool) == true || (payload["blocked_on_user"] as? Bool) == true {
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .waitingInput,
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )
        }

        if status == "ERROR" || status == "FAILED" {
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .turnFailed(.failed),
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )
        }

        if type == "USER_INPUT" {
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .turnStarted,
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )
        }

        if type == "PLANNER_RESPONSE" {
            let toolCalls = obj["tool_calls"] as? [[String: Any]] ?? []
            if let firstTool = toolCalls.first, let name = firstTool["name"] as? String {
                if name.lowercased() == "ask_question" {
                    return RawAgentEvent(
                        key: key,
                        surface: .cli,
                        kind: .waitingInput,
                        projectPath: workspacePath,
                        timestamp: timestamp,
                        signalOrigin: .passive
                    )
                }
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .toolStarted(PassiveLogParsers.classifyToolName(name)),
                    projectPath: workspacePath,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }
            if status == "DONE" {
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .turnCompleted,
                    projectPath: workspacePath,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .turnStarted,
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )
        }

        // Tool steps (RUN_COMMAND, VIEW_FILE, REPLACE_FILE_CONTENT, etc.)
        if !type.isEmpty {
            if status == "RUNNING" {
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .toolStarted(PassiveLogParsers.classifyToolName(type)),
                    projectPath: workspacePath,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }
            if status == "DONE" {
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .toolCompleted,
                    projectPath: workspacePath,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }
        }

        return nil
    }
}
