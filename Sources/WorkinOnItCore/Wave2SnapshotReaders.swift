import Foundation

public struct SnapshotSessionObservation: Sendable, Equatable {
    public let event: RawAgentEvent
    public let signature: String
    public let tokenUsage: TokenUsageSample?

    public init(event: RawAgentEvent, signature: String, tokenUsage: TokenUsageSample? = nil) {
        self.event = event
        self.signature = signature
        self.tokenUsage = tokenUsage
    }
}

// MARK: - Continue CLI (~/.continue/sessions/<uuid>.json)

public enum ContinueSnapshotReader {
    /// Defensively parses Continue's non-atomic whole-file session JSON.
    public static func parse(
        data: Data,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> SnapshotSessionObservation? {
        guard !data.isEmpty,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let sid = PassiveLogParsers.firstNonEmptyString([obj["sessionId"], obj["id"]])
            ?? fileURL.deletingPathExtension().lastPathComponent
        guard !sid.isEmpty else { return nil }

        let cwd = PassiveLogParsers.firstNonEmptyString([obj["workspaceDirectory"], obj["cwd"]])
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["updatedAt"] ?? obj["dateCreated"]) ?? fallbackTimestamp

        var kind: RawEventKind = .sessionStarted
        var tag = "idle"

        let history = obj["history"] as? [[String: Any]] ?? []
        if let lastItem = history.last {
            if let toolStates = lastItem["toolCallStates"] as? [[String: Any]], !toolStates.isEmpty {
                if let pending = toolStates.first(where: { ($0["status"] as? String)?.lowercased() == "generated" }) {
                    let tc = pending["toolCall"] as? [String: Any]
                    let fn = tc?["function"] as? [String: Any]
                    let name = PassiveLogParsers.firstNonEmptyString([fn?["name"], pending["toolName"]])
                    kind = .waitingApproval(name.map(PassiveLogParsers.classifyToolName))
                    tag = "generated:\(name ?? "tool")"
                } else if let calling = toolStates.last(where: { ($0["status"] as? String)?.lowercased() == "calling" }) {
                    let tc = calling["toolCall"] as? [String: Any]
                    let fn = tc?["function"] as? [String: Any]
                    let name = PassiveLogParsers.firstNonEmptyString([fn?["name"], calling["toolName"]]) ?? ""
                    kind = .toolStarted(PassiveLogParsers.classifyToolName(name))
                    tag = "calling:\(name)"
                } else if toolStates.contains(where: { ($0["status"] as? String)?.lowercased() == "errored" }) {
                    kind = .turnFailed(.failed)
                    tag = "errored"
                } else if toolStates.contains(where: { ($0["status"] as? String)?.lowercased() == "canceled" }) {
                    kind = .turnFailed(.interrupted)
                    tag = "canceled"
                } else {
                    kind = .turnCompleted
                    tag = "done:\(history.count)"
                }
            } else if let msg = lastItem["message"] as? [String: Any] {
                let role = (msg["role"] as? String ?? "").lowercased()
                if role == "user" {
                    kind = .turnStarted
                    tag = "user:\(history.count)"
                } else if role == "assistant" {
                    kind = .turnCompleted
                    tag = "assistant:\(history.count)"
                }
            }
        }

        var tokenUsage: TokenUsageSample?
        if let usage = obj["usage"] as? [String: Any] {
            let input = PassiveLogParsers.uint64Value(usage["promptTokens"] ?? usage["inputTokens"] ?? usage["input_tokens"])
            let output = PassiveLogParsers.uint64Value(usage["generatedTokens"] ?? usage["outputTokens"] ?? usage["output_tokens"])
            let cached = PassiveLogParsers.uint64Value(usage["cachedTokens"] ?? usage["cacheReadTokens"])
            let cacheWrite = PassiveLogParsers.uint64Value(usage["cacheWriteTokens"])
            let total = input &+ output &+ cached &+ cacheWrite
            if total > 0 {
                tokenUsage = TokenUsageSample(
                    tool: .continuecli,
                    scopeKey: "continue:\(sid)",
                    observedTotalTokens: total,
                    timestamp: timestamp
                )
            }
        }

        let event = RawAgentEvent(
            key: CanonicalSessionKey(tool: .continuecli, nativeSessionID: sid),
            surface: .cli,
            kind: kind,
            projectPath: cwd,
            timestamp: timestamp,
            signalOrigin: .passive
        )
        return SnapshotSessionObservation(event: event, signature: "continue:\(tag):\(history.count)", tokenUsage: tokenUsage)
    }
}

// MARK: - Atlassian Rovo Dev (~/.rovodev/sessions/<uuid>/{session_context.json, metadata.json})

public enum RovoDevSnapshotReader {
    public static func parse(
        data: Data,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> SnapshotSessionObservation? {
        guard !data.isEmpty,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let sid = PassiveLogParsers.firstNonEmptyString([obj["session_id"], obj["sessionId"], obj["id"]])
            ?? fileURL.deletingLastPathComponent().lastPathComponent
        guard !sid.isEmpty else { return nil }

        let cwd = PassiveLogParsers.firstNonEmptyString([obj["workspace_path"], obj["cwd"], obj["workspace"]])
        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["updated_at"] ?? obj["timestamp"]) ?? fallbackTimestamp

        var kind: RawEventKind = .sessionStarted
        var tag = "idle"
        let messages = (obj["message_history"] as? [[String: Any]]) ?? (obj["messages"] as? [[String: Any]]) ?? []
        if let last = messages.last {
            let msgKind = (last["kind"] as? String ?? last["role"] as? String ?? "").lowercased()
            if let parts = last["parts"] as? [[String: Any]], let lastPart = parts.last {
                let pKind = (lastPart["part_kind"] as? String ?? lastPart["type"] as? String ?? "").lowercased()
                if pKind == "tool-call" || pKind == "tool_call" {
                    let name = PassiveLogParsers.firstNonEmptyString([lastPart["tool_name"], lastPart["name"]]) ?? ""
                    kind = .toolStarted(PassiveLogParsers.classifyToolName(name))
                    tag = "tool:\(name):\(messages.count)"
                } else if pKind == "tool-return" || pKind == "tool_return" {
                    kind = .toolCompleted
                    tag = "toolret:\(messages.count)"
                } else if pKind == "user-prompt" || msgKind == "request" || msgKind == "user" {
                    kind = .turnStarted
                    tag = "user:\(messages.count)"
                } else {
                    kind = .turnCompleted
                    tag = "resp:\(messages.count)"
                }
            } else if msgKind == "request" || msgKind == "user" {
                kind = .turnStarted
                tag = "user:\(messages.count)"
            } else if msgKind == "response" || msgKind == "assistant" {
                kind = .turnCompleted
                tag = "resp:\(messages.count)"
            }
        }

        var tokenUsage: TokenUsageSample?
        if let usage = (obj["usage"] as? [String: Any]) ?? (obj["token_usage"] as? [String: Any]) {
            let input = PassiveLogParsers.uint64Value(usage["input_tokens"] ?? usage["request_tokens"])
            let output = PassiveLogParsers.uint64Value(usage["output_tokens"] ?? usage["response_tokens"])
            let cacheRead = PassiveLogParsers.uint64Value(usage["cache_read_tokens"])
            let cacheWrite = PassiveLogParsers.uint64Value(usage["cache_write_tokens"])
            let total = input &+ output &+ cacheRead &+ cacheWrite
            if total > 0 {
                tokenUsage = TokenUsageSample(tool: .rovodev, scopeKey: "rovodev:\(sid)", observedTotalTokens: total, timestamp: timestamp)
            }
        }

        let event = RawAgentEvent(
            key: CanonicalSessionKey(tool: .rovodev, nativeSessionID: sid),
            surface: .cli,
            kind: kind,
            projectPath: cwd,
            timestamp: timestamp,
            signalOrigin: .passive
        )
        return SnapshotSessionObservation(event: event, signature: "rovodev:\(tag)", tokenUsage: tokenUsage)
    }
}

// MARK: - Codebuff / Freebuff (~/.config/manicode/projects/<base>/chats/<id>/run-state.json)

public enum CodebuffSnapshotReader {
    public static func parseRunState(
        data: Data,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> SnapshotSessionObservation? {
        guard !data.isEmpty,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let chatID = fileURL.deletingLastPathComponent().lastPathComponent
        let projectBase = fileURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
        let sid = PassiveLogParsers.firstNonEmptyString([obj["chatId"], obj["sessionId"], obj["id"]])
            ?? "\(projectBase):\(chatID)"
        guard !sid.isEmpty else { return nil }

        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["updatedAt"] ?? obj["timestamp"]) ?? fallbackTimestamp
        let status = (PassiveLogParsers.firstNonEmptyString([obj["status"], obj["state"]]) ?? "").lowercased()

        let kind: RawEventKind
        if status.contains("ask") || status == "waiting_input" || status == "waiting" {
            kind = .waitingInput
        } else if status == "running" || status == "working" || status == "streaming" || status == "in_progress" {
            kind = .turnStarted
        } else if status == "error" || status == "failed" {
            kind = .turnFailed(.failed)
        } else if status == "cancelled" || status == "canceled" || status == "aborted" {
            kind = .turnFailed(.interrupted)
        } else if status == "completed" || status == "idle" || status == "done" {
            kind = .turnCompleted
        } else {
            return nil
        }

        let event = RawAgentEvent(
            key: CanonicalSessionKey(tool: .codebuff, nativeSessionID: sid),
            surface: .cli,
            kind: kind,
            projectPath: PassiveLogParsers.firstNonEmptyString([obj["cwd"], obj["projectRoot"]]),
            timestamp: timestamp,
            signalOrigin: .passive
        )
        return SnapshotSessionObservation(
            event: event,
            signature: "codebuff:\(status):\(Int64(timestamp.timeIntervalSince1970 * 1000))"
        )
    }
}

// MARK: - Augment Auggie 0.x Legacy Snapshot (~/.augment/sessions/*.json)

public enum AuggieLegacySnapshotReader {
    public static func parse(
        data: Data,
        fileURL: URL,
        fallbackTimestamp: Date
    ) -> SnapshotSessionObservation? {
        guard !data.isEmpty,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let sid = PassiveLogParsers.firstNonEmptyString([obj["sessionId"], obj["id"]])
            ?? fileURL.deletingPathExtension().lastPathComponent
        guard !sid.isEmpty else { return nil }

        let timestamp = PassiveLogParsers.parseEpochTimestamp(obj["updatedAt"] ?? obj["modified"]) ?? fallbackTimestamp
        let status = (obj["status"] as? String ?? "").lowercased()
        let kind: RawEventKind
        switch status {
        case "running", "working", "active":
            kind = .turnStarted
        case "error", "failed":
            kind = .turnFailed(.failed)
        case "completed", "done", "idle":
            kind = .turnCompleted
        default:
            let messages = obj["messages"] as? [[String: Any]] ?? []
            if let role = (messages.last?["role"] as? String)?.lowercased() {
                kind = role == "user" ? .turnStarted : .turnCompleted
            } else {
                kind = .sessionStarted
            }
        }

        var tokenUsage: TokenUsageSample?
        if let usage = obj["usage"] as? [String: Any] {
            let input = PassiveLogParsers.uint64Value(usage["inputTokens"] ?? usage["input_tokens"])
            let output = PassiveLogParsers.uint64Value(usage["outputTokens"] ?? usage["output_tokens"])
            let cacheRead = PassiveLogParsers.uint64Value(usage["cacheReadTokens"] ?? usage["cache_read_tokens"])
            let cacheWrite = PassiveLogParsers.uint64Value(usage["cacheWriteTokens"] ?? usage["cache_write_tokens"])
            let total = input &+ output &+ cacheRead &+ cacheWrite
            if total > 0 {
                tokenUsage = TokenUsageSample(tool: .auggie, scopeKey: "auggie:json:\(sid)", observedTotalTokens: total, timestamp: timestamp)
            }
        }

        let event = RawAgentEvent(
            key: CanonicalSessionKey(tool: .auggie, nativeSessionID: sid),
            surface: .cli,
            kind: kind,
            projectPath: PassiveLogParsers.firstNonEmptyString([obj["cwd"], obj["workspace"]]),
            timestamp: timestamp,
            signalOrigin: .passive
        )
        return SnapshotSessionObservation(
            event: event,
            signature: "auggie:\(status):\(Int64(timestamp.timeIntervalSince1970 * 1000))",
            tokenUsage: tokenUsage
        )
    }
}
