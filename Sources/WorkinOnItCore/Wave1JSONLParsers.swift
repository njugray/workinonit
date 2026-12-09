import Foundation

// MARK: - GitHub Copilot CLI (~/.copilot/session-state/<uuid>/events.jsonl)

public enum CopilotEventsParser {
    public static func sessionID(from fileURL: URL) -> String {
        if fileURL.lastPathComponent == "events.jsonl" {
            return fileURL.deletingLastPathComponent().lastPathComponent
        }
        return fileURL.deletingPathExtension().lastPathComponent
    }

    public static func parseWorkspaceYAML(at url: URL) -> String? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("cwd:") else { continue }
            var value = String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            if (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")) {
                if value.count >= 2 {
                    value = String(value.dropFirst().dropLast())
                }
            }
            if !value.isEmpty { return value }
        }
        return nil
    }

    public static func parse(
        line: String,
        fileURL: URL,
        workspacePath: String? = nil,
        fallbackTimestamp: Date
    ) -> RawAgentEvent? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = obj["type"] as? String
        else { return nil }

        let payload = obj["data"] as? [String: Any] ?? [:]
        let sid = (payload["sessionId"] as? String) ?? sessionID(from: fileURL)
        guard !sid.isEmpty else { return nil }

        let timestamp = PassiveLogParsers.parseISO8601(obj["timestamp"] as? String) ?? fallbackTimestamp
        let context = payload["context"] as? [String: Any]
        let cwd = (context?["cwd"] as? String) ?? (payload["cwd"] as? String) ?? workspacePath
        let key = CanonicalSessionKey(tool: .copilot, nativeSessionID: sid)

        switch type {
        case "session.start", "session.resume":
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .sessionStarted,
                projectPath: cwd,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "user.message", "assistant.turn_start", "assistant.reasoning":
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .turnStarted,
                projectPath: cwd,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "tool.execution_start":
            let toolName = (payload["toolName"] as? String) ?? ""
            if toolName.lowercased() == "ask_user" {
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .waitingInput,
                    projectPath: cwd,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .toolStarted(PassiveLogParsers.classifyToolName(toolName)),
                projectPath: cwd,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "assistant.message":
            guard let requests = payload["toolRequests"] as? [[String: Any]], !requests.isEmpty else {
                return nil
            }
            let names = requests.compactMap { ($0["name"] as? String) ?? ($0["toolName"] as? String) }
            if names.contains(where: { $0.lowercased() == "ask_user" }) {
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .waitingInput,
                    projectPath: cwd,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }
            if let lastTool = names.last {
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .toolStarted(PassiveLogParsers.classifyToolName(lastTool)),
                    projectPath: cwd,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }
            return nil

        case "tool.execution_complete", "permission.completed", "user_input.completed", "session.compaction_complete":
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .toolCompleted,
                projectPath: cwd,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "session.compaction_start":
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .compacting,
                projectPath: cwd,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "permission.requested":
            if (payload["resolvedByHook"] as? Bool) == true { return nil }
            let req = payload["permissionRequest"] as? [String: Any]
            let reqKind = (req?["kind"] as? String ?? "").lowercased()
            let category: ToolCategory? = switch reqKind {
            case "shell", "bash": .shell
            case "write", "edit": .edit
            case "read": .read
            case "url", "web", "browser": .browser
            case "mcp": .mcp
            default: nil
            }
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .waitingApproval(category),
                projectPath: cwd,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "user_input.requested":
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .waitingInput,
                projectPath: cwd,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "assistant.turn_end":
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .turnCompleted,
                projectPath: cwd,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "session.task_complete":
            let failed = (payload["success"] as? Bool) == false
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: failed ? .turnFailed(.failed) : .turnCompleted,
                projectPath: cwd,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "session.error":
            let errorType = (payload["errorType"] as? String ?? "").lowercased()
            let phase: AgentActivityPhase = errorType == "rate_limit" ? .rateLimited : .failed
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .turnFailed(phase),
                projectPath: cwd,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "abort":
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .turnFailed(.interrupted),
                projectPath: cwd,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "session.shutdown":
            let shutdownType = (payload["shutdownType"] as? String ?? "").lowercased()
            if shutdownType == "error" {
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .turnFailed(.failed),
                    projectPath: cwd,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .sessionEnded,
                projectPath: cwd,
                timestamp: timestamp,
                signalOrigin: .passive
            )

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
              (obj["type"] as? String) == "session.usage_record"
        else { return nil }

        let payload = obj["data"] as? [String: Any] ?? [:]
        let usage = (payload["usage"] as? [String: Any]) ?? payload
        // Copilot's `inputTokens` already includes cached tokens, so sum only input + output.
        let input = PassiveLogParsers.uint64Value(usage["inputTokens"] ?? usage["input_tokens"])
        let output = PassiveLogParsers.uint64Value(usage["outputTokens"] ?? usage["output_tokens"])
        let total = input &+ output
        guard total > 0 else { return nil }

        let sid = (payload["sessionId"] as? String) ?? sessionID(from: fileURL)
        guard !sid.isEmpty else { return nil }

        let timestamp = PassiveLogParsers.parseISO8601(obj["timestamp"] as? String) ?? fallbackTimestamp
        let recordID = (obj["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (payload["requestId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (payload["turnId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? "\(Int64(timestamp.timeIntervalSince1970 * 1000))"

        return TokenUsageSample(
            tool: .copilot,
            scopeKey: "copilot:\(sid):\(recordID)",
            observedTotalTokens: total,
            timestamp: timestamp
        )
    }
}

// MARK: - Google Gemini CLI (~/.gemini/tmp/<slug>/chats/session-*.jsonl)

public enum GeminiTranscriptParser {
    public static func sessionID(from fileURL: URL) -> String {
        fileURL.deletingPathExtension().lastPathComponent
    }

    public static func loadProjectRoot(for sessionFileURL: URL) -> String? {
        var cursor = sessionFileURL.standardizedFileURL.deletingLastPathComponent()
        for _ in 0..<4 {
            if cursor.lastPathComponent == "chats" {
                let slugDir = cursor.deletingLastPathComponent()
                let rootFile = slugDir.appendingPathComponent(".project_root")
                if let raw = try? String(contentsOf: rootFile, encoding: .utf8) {
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return trimmed }
                }
                break
            }
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path { break }
            cursor = parent
        }
        return nil
    }

    public static func parse(
        line: String,
        fileURL: URL,
        knownSessionID: String? = nil,
        workspacePath: String? = nil,
        fallbackTimestamp: Date
    ) -> RawAgentEvent? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        // Ignore JSONL mutation patches; wait for semantic message/error records.
        if obj["$set"] != nil || obj["$patch"] != nil || obj["$rewindTo"] != nil {
            return nil
        }

        let type = (obj["type"] as? String ?? "").lowercased()
        let sid = (obj["sessionId"] as? String) ?? knownSessionID ?? sessionID(from: fileURL)
        guard !sid.isEmpty else { return nil }

        let timestamp = PassiveLogParsers.parseISO8601(obj["timestamp"] as? String)
            ?? PassiveLogParsers.parseISO8601(obj["lastUpdated"] as? String)
            ?? PassiveLogParsers.parseISO8601(obj["startTime"] as? String)
            ?? fallbackTimestamp
        let key = CanonicalSessionKey(tool: .gemini, nativeSessionID: sid)

        if type.isEmpty, obj["sessionId"] != nil {
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .sessionStarted,
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )
        }

        switch type {
        case "user":
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .turnStarted,
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "error":
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .turnFailed(.failed),
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "gemini":
            let toolCalls = obj["toolCalls"] as? [[String: Any]] ?? []
            if !toolCalls.isEmpty {
                let statuses = toolCalls.map { ($0["status"] as? String ?? "").lowercased() }
                if let waitingIdx = statuses.lastIndex(of: "awaiting_approval") {
                    let name = toolCalls[waitingIdx]["name"] as? String
                    return RawAgentEvent(
                        key: key,
                        surface: .cli,
                        kind: .waitingApproval(name.map(PassiveLogParsers.classifyToolName)),
                        projectPath: workspacePath,
                        timestamp: timestamp,
                        signalOrigin: .passive
                    )
                }
                if let activeIdx = statuses.lastIndex(where: { $0 == "scheduled" || $0 == "executing" || $0 == "validating" }) {
                    let name = (toolCalls[activeIdx]["name"] as? String) ?? ""
                    return RawAgentEvent(
                        key: key,
                        surface: .cli,
                        kind: .toolStarted(PassiveLogParsers.classifyToolName(name)),
                        projectPath: workspacePath,
                        timestamp: timestamp,
                        signalOrigin: .passive
                    )
                }
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .toolCompleted,
                    projectPath: workspacePath,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .turnCompleted,
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        default:
            return nil
        }
    }

    public static func parseTokenUsage(
        line: String,
        fileURL: URL,
        knownSessionID: String? = nil,
        fallbackTimestamp: Date
    ) -> TokenUsageSample? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        if obj["$set"] != nil || obj["$patch"] != nil || obj["$rewindTo"] != nil {
            return nil
        }

        let type = (obj["type"] as? String ?? "").lowercased()
        guard type == "gemini",
              let tokens = obj["tokens"] as? [String: Any]
        else { return nil }

        let explicitTotal = PassiveLogParsers.uint64Value(tokens["total"])
        let summedParts = PassiveLogParsers.uint64Value(tokens["input"])
            &+ PassiveLogParsers.uint64Value(tokens["output"])
            &+ PassiveLogParsers.uint64Value(tokens["cached"])
            &+ PassiveLogParsers.uint64Value(tokens["thoughts"])
            &+ PassiveLogParsers.uint64Value(tokens["tool"])
        let total = explicitTotal > 0 ? explicitTotal : summedParts
        guard total > 0 else { return nil }

        let sid = (obj["sessionId"] as? String) ?? knownSessionID ?? sessionID(from: fileURL)
        guard !sid.isEmpty else { return nil }

        let timestamp = PassiveLogParsers.parseISO8601(obj["timestamp"] as? String)
            ?? PassiveLogParsers.parseISO8601(obj["lastUpdated"] as? String)
            ?? PassiveLogParsers.parseISO8601(obj["startTime"] as? String)
            ?? fallbackTimestamp
        let msgID = (obj["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (obj["messageId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? "\(Int64(timestamp.timeIntervalSince1970 * 1000))"

        return TokenUsageSample(
            tool: .gemini,
            scopeKey: "gemini:\(sid):\(msgID)",
            observedTotalTokens: total,
            timestamp: timestamp
        )
    }
}

// MARK: - Qwen Code (~/.qwen/projects/<cwd>/chats/<sid>.jsonl & ~/.qwen/sessions/<pid>.json)

public struct QwenActiveSessionRecord: Sendable, Equatable {
    public let pid: Int32
    public let sessionID: String
    public let cwd: String?
    public let surface: AgentSurface

    public init(pid: Int32, sessionID: String, cwd: String?, surface: AgentSurface) {
        self.pid = pid
        self.sessionID = sessionID
        self.cwd = cwd
        self.surface = surface
    }
}

public enum QwenTranscriptParser {
    public static func parseActiveSessionRegistry(data: Data) -> QwenActiveSessionRecord? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let pidNumber = obj["pid"] as? NSNumber,
              let sessionID = (obj["sessionId"] as? String) ?? (obj["session_id"] as? String),
              !sessionID.isEmpty
        else { return nil }

        let pid = pidNumber.int32Value
        guard pid > 0 else { return nil }
        let cwd = (obj["cwd"] as? String) ?? (obj["work_dir"] as? String)
        let kind = (obj["kind"] as? String ?? "").lowercased()
        let surface: AgentSurface = switch kind {
        case "external": .ide
        default: .cli
        }
        return QwenActiveSessionRecord(pid: pid, sessionID: sessionID, cwd: cwd, surface: surface)
    }

    public static func parse(
        line: String,
        fileURL: URL,
        workspacePath: String? = nil,
        fallbackTimestamp: Date
    ) -> RawAgentEvent? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let type = (obj["type"] as? String ?? "").lowercased()
        let sid = (obj["sessionId"] as? String) ?? fileURL.deletingPathExtension().lastPathComponent
        guard !sid.isEmpty else { return nil }

        let cwd = (obj["cwd"] as? String) ?? workspacePath
        let timestamp = PassiveLogParsers.parseISO8601(obj["timestamp"] as? String) ?? fallbackTimestamp
        let key = CanonicalSessionKey(tool: .qwen, nativeSessionID: sid)

        switch type {
        case "user":
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .turnStarted,
                projectPath: cwd,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "assistant":
            let message = obj["message"] as? [String: Any]
            let parts = message?["parts"] as? [[String: Any]] ?? []
            if let lastCall = parts.compactMap({ $0["functionCall"] as? [String: Any] }).last {
                let name = (lastCall["name"] as? String) ?? ""
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .toolStarted(PassiveLogParsers.classifyToolName(name)),
                    projectPath: cwd,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .turnCompleted,
                projectPath: cwd,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "tool_result":
            let res = obj["toolCallResult"] as? [String: Any]
            let status = (res?["status"] as? String ?? "").lowercased()
            if status == "cancelled" || status == "canceled" {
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
                kind: .toolCompleted,
                projectPath: cwd,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "system":
            let subtype = (obj["subtype"] as? String ?? "").lowercased()
            if subtype == "turn_result" || subtype == "tool_loop_end" {
                let status = (obj["status"] as? String ?? "").lowercased()
                if status == "error" || obj["error"] != nil {
                    return RawAgentEvent(
                        key: key,
                        surface: .cli,
                        kind: .turnFailed(.failed),
                        projectPath: cwd,
                        timestamp: timestamp,
                        signalOrigin: .passive
                    )
                }
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .turnCompleted,
                    projectPath: cwd,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }
            if subtype == "agent_retry" {
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .turnStarted,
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

    public static func parseTokenUsage(
        line: String,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> TokenUsageSample? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (obj["type"] as? String ?? "").lowercased() == "assistant"
        else { return nil }

        let message = obj["message"] as? [String: Any]
        guard let usage = (obj["usageMetadata"] as? [String: Any])
            ?? (message?["usageMetadata"] as? [String: Any])
        else { return nil }

        let explicitTotal = PassiveLogParsers.uint64Value(usage["totalTokenCount"])
        let summedParts = PassiveLogParsers.uint64Value(usage["promptTokenCount"])
            &+ PassiveLogParsers.uint64Value(usage["candidatesTokenCount"])
            &+ PassiveLogParsers.uint64Value(usage["thoughtsTokenCount"])
            &+ PassiveLogParsers.uint64Value(usage["cachedContentTokenCount"])
        let total = explicitTotal > 0 ? explicitTotal : summedParts
        guard total > 0 else { return nil }

        let sid = (obj["sessionId"] as? String) ?? fileURL.deletingPathExtension().lastPathComponent
        guard !sid.isEmpty else { return nil }

        let timestamp = PassiveLogParsers.parseISO8601(obj["timestamp"] as? String) ?? fallbackTimestamp
        let msgID = (obj["uuid"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (obj["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? "\(Int64(timestamp.timeIntervalSince1970 * 1000))"

        return TokenUsageSample(
            tool: .qwen,
            scopeKey: "qwen:\(sid):\(msgID)",
            observedTotalTokens: total,
            timestamp: timestamp
        )
    }
}

// MARK: - Moonshot Kimi Code CLI (~/.kimi-code/sessions/.../agents/*/wire.jsonl & legacy ~/.kimi/sessions/*/*/wire.jsonl)

public enum KimiWireParser {
    public static func sessionID(from fileURL: URL) -> String? {
        let components = fileURL.standardizedFileURL.pathComponents
        if let agentsIdx = components.firstIndex(of: "agents"),
           agentsIdx >= 1,
           agentsIdx + 1 < components.count {
            let sid = components[agentsIdx - 1]
            let agentName = components[agentsIdx + 1]
            if !sid.isEmpty {
                return agentName == "main" ? sid : "\(sid)::\(agentName)"
            }
        }
        let parent = fileURL.deletingLastPathComponent().lastPathComponent
        if !parent.isEmpty, parent != "sessions" {
            return parent
        }
        return nil
    }

    public static func parse(
        line: String,
        fileURL: URL,
        workspacePath: String? = nil,
        fallbackTimestamp: Date
    ) -> RawAgentEvent? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let sid = sessionID(from: fileURL)
            ?? (obj["sessionId"] as? String)
            ?? (obj["session_id"] as? String)
        guard let sid, !sid.isEmpty else { return nil }

        // Support both kimi-code (top-level type/payload) and legacy kimi-cli (message.{type,payload}).
        let envelope = (obj["message"] as? [String: Any]) ?? obj
        let rawType = (envelope["type"] as? String) ?? (obj["type"] as? String) ?? ""
        let payload = (envelope["payload"] as? [String: Any])
            ?? (envelope["data"] as? [String: Any])
            ?? (obj["payload"] as? [String: Any])
            ?? (obj["data"] as? [String: Any])
            ?? envelope

        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["timestamp"])
            ?? PassiveLogParsers.parseEpochTimestamp(envelope["timestamp"])
            ?? fallbackTimestamp
        let key = CanonicalSessionKey(tool: .kimi, nativeSessionID: sid)

        switch rawType {
        // Modern kimi-code wire protocol
        case "turn.prompt":
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .turnStarted,
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "context.append_loop_event":
            let loopEvent = (payload["event"] as? String ?? "").lowercased()
            switch loopEvent {
            case "step.begin", "content.part":
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .turnStarted,
                    projectPath: workspacePath,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            case "tool.call":
                let name = (payload["name"] as? String)
                    ?? (payload["toolName"] as? String)
                    ?? ((payload["function"] as? [String: Any])?["name"] as? String)
                    ?? ""
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .toolStarted(PassiveLogParsers.classifyToolName(name)),
                    projectPath: workspacePath,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            case "tool.result":
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .toolCompleted,
                    projectPath: workspacePath,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            default:
                return nil
            }

        case "tools.settled", "interaction.resolved":
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .toolCompleted,
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "interaction.request":
            let kindStr = (payload["kind"] as? String ?? "").lowercased()
            if kindStr == "approval" {
                let toolName = (payload["toolName"] as? String) ?? (payload["tool_name"] as? String)
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .waitingApproval(toolName.map(PassiveLogParsers.classifyToolName)),
                    projectPath: workspacePath,
                    timestamp: timestamp,
                    signalOrigin: .passive
                )
            }
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .waitingInput,
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "turn.ended":
            let reason = (payload["reason"] as? String ?? "").lowercased()
            let eventKind: RawEventKind = switch reason {
            case "failed": .turnFailed(.failed)
            case "cancelled", "canceled": .turnFailed(.interrupted)
            case "blocked": .waitingInput
            default: .turnCompleted
            }
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: eventKind,
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "turn.cancel", "prompt.aborted":
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .turnFailed(.interrupted),
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        // Legacy kimi-cli wire protocol
        case "TurnBegin", "StepBegin":
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .turnStarted,
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "ToolCallRequest", "ToolCall":
            let name = (payload["name"] as? String)
                ?? ((payload["function"] as? [String: Any])?["name"] as? String)
                ?? ""
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .toolStarted(PassiveLogParsers.classifyToolName(name)),
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "ApprovalRequest":
            let toolName = (payload["tool_name"] as? String) ?? (payload["action"] as? String)
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .waitingApproval(toolName.map(PassiveLogParsers.classifyToolName)),
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "QuestionRequest":
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .waitingInput,
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "ApprovalResponse", "ToolResult":
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .toolCompleted,
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "TurnEnd":
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .turnCompleted,
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )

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

        let sid = sessionID(from: fileURL)
            ?? (obj["sessionId"] as? String)
            ?? (obj["session_id"] as? String)
        guard let sid, !sid.isEmpty else { return nil }

        let envelope = (obj["message"] as? [String: Any]) ?? obj
        let rawType = (envelope["type"] as? String) ?? (obj["type"] as? String) ?? ""
        let payload = (envelope["payload"] as? [String: Any])
            ?? (envelope["data"] as? [String: Any])
            ?? (obj["payload"] as? [String: Any])
            ?? (obj["data"] as? [String: Any])
            ?? envelope

        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["timestamp"])
            ?? PassiveLogParsers.parseEpochTimestamp(envelope["timestamp"])
            ?? fallbackTimestamp

        switch rawType {
        case "usage.record":
            let inputOther = PassiveLogParsers.uint64Value(payload["inputOther"] ?? payload["input_other"])
            let output = PassiveLogParsers.uint64Value(payload["output"])
            let cacheRead = PassiveLogParsers.uint64Value(payload["inputCacheRead"] ?? payload["input_cache_read"])
            let cacheCreate = PassiveLogParsers.uint64Value(payload["inputCacheCreation"] ?? payload["input_cache_creation"])
            let total = inputOther &+ output &+ cacheRead &+ cacheCreate
            guard total > 0 else { return nil }

            let recordID = (payload["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (envelope["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (obj["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? "\(Int64(timestamp.timeIntervalSince1970 * 1000))"

            return TokenUsageSample(
                tool: .kimi,
                scopeKey: "kimi:\(sid):\(recordID)",
                observedTotalTokens: total,
                timestamp: timestamp
            )

        case "StatusUpdate":
            guard let tokenUsage = (payload["token_usage"] as? [String: Any])
                ?? (payload["tokenUsage"] as? [String: Any])
            else { return nil }

            let explicitTotal = PassiveLogParsers.uint64Value(tokenUsage["total_tokens"] ?? tokenUsage["totalTokens"])
            let kimiParts = PassiveLogParsers.uint64Value(tokenUsage["input_other"] ?? tokenUsage["inputOther"])
                &+ PassiveLogParsers.uint64Value(tokenUsage["output"])
                &+ PassiveLogParsers.uint64Value(tokenUsage["input_cache_read"] ?? tokenUsage["inputCacheRead"])
                &+ PassiveLogParsers.uint64Value(tokenUsage["input_cache_creation"] ?? tokenUsage["inputCacheCreation"])
            let genericParts = PassiveLogParsers.uint64Value(tokenUsage["input_tokens"] ?? tokenUsage["inputTokens"])
                &+ PassiveLogParsers.uint64Value(tokenUsage["output_tokens"] ?? tokenUsage["outputTokens"])
            let total = explicitTotal > 0 ? explicitTotal : (kimiParts > 0 ? kimiParts : genericParts)
            guard total > 0 else { return nil }

            let recordID = (payload["step_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (payload["turn_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (envelope["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (obj["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? "\(Int64(timestamp.timeIntervalSince1970 * 1000))"

            return TokenUsageSample(
                tool: .kimi,
                scopeKey: "kimi:\(sid):\(recordID)",
                observedTotalTokens: total,
                timestamp: timestamp
            )

        default:
            return nil
        }
    }
}

// MARK: - Cursor CLI (~/.cursor/projects/<cwd>/agent-transcripts/<id>/<id>.jsonl)

public enum CursorTranscriptParser {
    public static func sessionID(from fileURL: URL) -> String {
        let components = fileURL.standardizedFileURL.pathComponents
        let stem = fileURL.deletingPathExtension().lastPathComponent
        if let subIdx = components.firstIndex(of: "subagents"), subIdx >= 1 {
            return "\(components[subIdx - 1])::\(stem)"
        }
        return stem
    }

    public static func parse(
        line: String,
        fileURL: URL,
        workspacePath: String? = nil,
        fallbackTimestamp: Date
    ) -> RawAgentEvent? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let sid = (obj["sessionId"] as? String) ?? sessionID(from: fileURL)
        guard !sid.isEmpty else { return nil }
        let timestamp = PassiveLogParsers.parseISO8601(obj["timestamp"] as? String) ?? fallbackTimestamp
        let key = CanonicalSessionKey(tool: .cursor, nativeSessionID: sid)

        if let type = (obj["type"] as? String)?.lowercased(), type == "turn_ended" {
            let status = (obj["status"] as? String ?? "").lowercased()
            let eventKind: RawEventKind = (status == "success") ? .turnCompleted : .turnFailed(.failed)
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: eventKind,
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )
        }

        let role = (obj["role"] as? String ?? "").lowercased()
        switch role {
        case "user":
            return RawAgentEvent(
                key: key,
                surface: .cli,
                kind: .turnStarted,
                projectPath: workspacePath,
                timestamp: timestamp,
                signalOrigin: .passive
            )

        case "assistant":
            let message = obj["message"] as? [String: Any]
            let blocks = message?["content"] as? [[String: Any]] ?? []
            if let lastTool = blocks.last(where: { ($0["type"] as? String) == "tool_use" }) {
                let name = (lastTool["name"] as? String) ?? ""
                return RawAgentEvent(
                    key: key,
                    surface: .cli,
                    kind: .toolStarted(PassiveLogParsers.classifyToolName(name)),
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

        default:
            return nil
        }
    }
}
