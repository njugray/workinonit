import Darwin
import Foundation
import os
import WorkinOnItCore

/// Read-only macOS `libproc` + `KERN_PROCARGS2` watchdog.
/// 1. `scanActiveAgentTools()` inspects current-user processes via `PROC_UID_ONLY` and an
///    in-memory `(pid, startTime, commHash)` cache so steady-state ticks perform zero
///    `proc_pidpath` / `KERN_PROCARGS2` syscalls for unchanged processes.
/// 2. `openFilePaths(under:forPIDs:)` verifies which tracked session logs are still held open
///    strictly for matched agent PIDs, pre-filtering raw paths before resolving symlinks.
enum ProcessLivenessWatchdog {
    struct ProcessScanResult: Sendable {
        let activeTools: Set<AgentToolKind>
        let pidsByTool: [AgentToolKind: [pid_t]]
    }

    private struct ProcessIdentity: Hashable, Sendable {
        let pid: pid_t
        let startSec: UInt64
        let startUsec: UInt64
        let commHash: UInt64
    }

    /// Cache of already-classified live processes, pruned automatically as processes exit.
    private static let identityCache = OSAllocatedUnfairLock<[ProcessIdentity: Set<AgentToolKind>]>(initialState: [:])

    private static let candidateProcessTokens: [String] = [
        "claude", "codex", "agy", "antigravity", "language_server",
        "copilot", "gemini", "qwen", "kimi", "cursor", "opencode",
        "kilo", "mimo", "zcode", "cline", "mcode", "minimax",
        "goose", "kiro", "droid", "muse", "grok", "trae", "qoder",
        "codebuddy", "devin", "crush", "vibe", "auggie", "rovodev",
        "hermes", "codebuff", "freebuff", "openclaude", "reasonix",
        "prime-agent", "jcode", "ante", "autohand", "command-code",
        "openclaw", "node", "bun", "deno", "python", "electron",
    ]

    private static let exactProcessNames: Set<String> = [
        "agent", "pi", "omp", "cn", "acli",
    ]

    static func isProcessAlive(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    static func detectActiveAgentTools() -> Set<AgentToolKind> {
        scanActiveAgentTools().activeTools
    }

    /// Scans current-user processes using `proc_listpids(PROC_UID_ONLY)` + cached `ProcessIdentity`
    /// and returns both the active `AgentToolKind` set and matched PIDs per tool.
    static func scanActiveAgentTools() -> ProcessScanResult {
        let selfPID = getpid()
        let currentUID = getuid()
        let pids = listCurrentUserPIDs(uid: currentUID)
        guard !pids.isEmpty else {
            identityCache.withLock { $0.removeAll() }
            return ProcessScanResult(activeTools: [], pidsByTool: [:])
        }

        let previousCache = identityCache.withLock { $0 }
        var nextCache: [ProcessIdentity: Set<AgentToolKind>] = [:]
        nextCache.reserveCapacity(pids.count)

        var activeTools: Set<AgentToolKind> = []
        var pidsByTool: [AgentToolKind: [pid_t]] = [:]

        // Lazily allocated only if at least one brand-new (uncached) PID is encountered.
        var pathBuffer: [UInt8] = []
        var nameBuffer: [UInt8] = []

        for pid in pids where pid > 0 && pid != selfPID {
            var bsdInfo = proc_bsdinfo()
            let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.size)
            let bsdRet = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, bsdSize)
            guard bsdRet == bsdSize, bsdInfo.pbi_uid == currentUID else {
                continue
            }

            let commHash = hashFixedCString(bsdInfo.pbi_comm)
            let identity = ProcessIdentity(
                pid: pid,
                startSec: bsdInfo.pbi_start_tvsec,
                startUsec: bsdInfo.pbi_start_tvusec,
                commHash: commHash
            )

            let matched: Set<AgentToolKind>
            if let cached = previousCache[identity] {
                matched = cached
            } else {
                if nameBuffer.isEmpty {
                    nameBuffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
                    pathBuffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
                }

                let nameLen = nameBuffer.withUnsafeMutableBytes { buf in
                    proc_name(pid, buf.baseAddress, UInt32(buf.count - 1))
                }
                let procName = nameLen > 0
                    ? decodeUTF8Buffer(nameBuffer, length: Int(nameLen))
                    : ""

                let pathLen = pathBuffer.withUnsafeMutableBytes { buf in
                    proc_pidpath(pid, buf.baseAddress, UInt32(buf.count - 1))
                }
                let execPath = pathLen > 0
                    ? decodeUTF8Buffer(pathBuffer, length: Int(pathLen))
                    : ""

                let effectiveName = !procName.isEmpty
                    ? procName
                    : URL(fileURLWithPath: execPath).lastPathComponent

                if effectiveName.isEmpty {
                    matched = []
                } else {
                    let lowerName = effectiveName.lowercased()
                    let needsArgs = shouldInspectArguments(
                        executableName: lowerName,
                        executablePath: execPath.lowercased()
                    )
                    let args = needsArgs ? readProcessArguments(pid: pid, maxArgs: 12) : []

                    let cmd = ProcessCommandLine(
                        pid: pid,
                        executableName: effectiveName,
                        executablePath: execPath,
                        arguments: args
                    )
                    matched = AgentProcessMatcher.matchTools(for: cmd)
                }
            }

            nextCache[identity] = matched
            if !matched.isEmpty {
                activeTools.formUnion(matched)
                for tool in matched {
                    pidsByTool[tool, default: []].append(pid)
                }
            }
        }

        let updatedCache = nextCache
        identityCache.withLock { $0 = updatedCache }
        return ProcessScanResult(activeTools: activeTools, pidsByTool: pidsByTool)
    }

    /// Inspects open vnode file descriptors strictly for `targetPIDs` (when provided) to verify
    /// which session logs under `prefixes` are still held open, avoiding system-wide FD & realpath storms.
    static func openFilePaths(under prefixes: [String], forPIDs targetPIDs: [pid_t]? = nil) -> Set<String> {
        let rawPrefixes = prefixes.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        let normalizedPrefixes = prefixes.map { prefix in
            let standardized = URL(fileURLWithPath: prefix).resolvingSymlinksInPath().standardizedFileURL.path
            return standardized.hasSuffix("/") ? standardized : standardized + "/"
        }
        guard !normalizedPrefixes.isEmpty else { return [] }

        let currentUID = getuid()
        let pidsToInspect: [pid_t]
        let filterByToken: Bool
        if let targetPIDs {
            guard !targetPIDs.isEmpty else { return [] }
            pidsToInspect = targetPIDs
            filterByToken = false
        } else {
            let all = listCurrentUserPIDs(uid: currentUID)
            guard !all.isEmpty else { return [] }
            pidsToInspect = all
            filterByToken = true
        }

        var openPaths: Set<String> = []
        var nameBuffer = filterByToken ? [UInt8](repeating: 0, count: Int(MAXPATHLEN)) : []

        for pid in pidsToInspect where pid > 0 {
            if filterByToken {
                let nameLength = nameBuffer.withUnsafeMutableBytes { buf in
                    proc_name(pid, buf.baseAddress, UInt32(buf.count - 1))
                }
                guard nameLength > 0 else { continue }
                let processName = decodeUTF8Buffer(nameBuffer, length: Int(nameLength)).lowercased()
                let matchesToken = exactProcessNames.contains(processName)
                    || candidateProcessTokens.contains(where: { processName.contains($0) })
                guard matchesToken else { continue }
            }

            let fdBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard fdBytes > 0 else { continue }

            let fdStride = MemoryLayout<proc_fdinfo>.stride
            let fdCapacity = (Int(fdBytes) / fdStride) + 16
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: fdCapacity)
            let actualBytes = fds.withUnsafeMutableBytes { buf in
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buf.baseAddress, Int32(buf.count))
            }
            guard actualBytes > 0 else { continue }

            let actualCount = min(Int(actualBytes) / fdStride, fds.count)
            for fdIndex in 0..<actualCount {
                let fd = fds[fdIndex]
                guard fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) else { continue }

                var vnodeInfo = vnode_fdinfowithpath()
                let vnodeSize = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
                let ret = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &vnodeInfo, vnodeSize)
                guard ret == vnodeSize else { continue }

                let path = decodeFixedCString(vnodeInfo.pvip.vip_path, maxLen: Int(MAXPATHLEN))
                guard !path.isEmpty else { continue }

                // Fast string-prefix pre-filter skips 99.9% of system/library/node_modules FDs
                // with zero URL allocation and zero realpath() VFS syscalls.
                let matchesRawOrStd = normalizedPrefixes.contains(where: { path.hasPrefix($0) })
                    || rawPrefixes.contains(where: { path.hasPrefix($0) })
                guard matchesRawOrStd else { continue }

                let standardized = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
                if normalizedPrefixes.contains(where: { standardized.hasPrefix($0) }) {
                    openPaths.insert(standardized)
                }
            }
        }

        return openPaths
    }

    // MARK: - Low-level macOS libproc / sysctl helpers

    private static func listCurrentUserPIDs(uid: uid_t) -> [pid_t] {
        let byteEstimate = proc_listpids(UInt32(PROC_UID_ONLY), uid, nil, 0)
        if byteEstimate > 0 {
            let stride = MemoryLayout<pid_t>.stride
            var pids = [pid_t](repeating: 0, count: (Int(byteEstimate) / stride) + 64)
            let bytesFilled = pids.withUnsafeMutableBytes { buffer in
                proc_listpids(UInt32(PROC_UID_ONLY), uid, buffer.baseAddress, Int32(buffer.count))
            }
            if bytesFilled > 0 {
                let pidCount = min(Int(bytesFilled) / stride, pids.count)
                return Array(pids.prefix(pidCount))
            }
        }

        // Fallback if PROC_UID_ONLY is unavailable
        let initialCount = proc_listallpids(nil, 0)
        guard initialCount > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(initialCount) + 64)
        let countFilled = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        guard countFilled > 0 else { return [] }
        return Array(pids.prefix(min(Int(countFilled), pids.count)))
    }

    private static func hashFixedCString<T>(_ tuple: T) -> UInt64 {
        withUnsafeBytes(of: tuple) { raw in
            var hash: UInt64 = 14_695_981_039_346_656_037
            for byte in raw {
                if byte == 0 { break }
                hash ^= UInt64(byte)
                hash &*= 1_099_511_628_211
            }
            return hash
        }
    }

    private static func decodeFixedCString<T>(_ tuple: T, maxLen: Int) -> String {
        withUnsafeBytes(of: tuple) { raw in
            let limit = min(raw.count, maxLen)
            var end = 0
            while end < limit && raw[end] != 0 {
                end += 1
            }
            guard end > 0 else { return "" }
            return String(decoding: raw[0..<end], as: UTF8.self)
        }
    }

    private static func decodeUTF8Buffer(_ buffer: [UInt8], length: Int) -> String {
        let clamped = min(length, buffer.count)
        var end = 0
        while end < clamped && buffer[end] != 0 {
            end += 1
        }
        guard end > 0 else { return "" }
        return String(decoding: buffer[0..<end], as: UTF8.self)
    }

    private static func shouldInspectArguments(executableName: String, executablePath: String) -> Bool {
        if executableName == "acli"
            || executableName == "jcode"
            || executableName.contains("language_server")
            || executableName.contains("agy")
            || executableName.contains("jetski")
            || executableName.contains("antigravity") {
            return true
        }
        switch executableName {
        case "node", "nodejs", "bun", "deno", "python", "python3", "electron",
             "bash", "sh", "zsh", "ruby", "java", "uv", "npx", "pnpm", "tsx":
            return true
        default:
            return executableName.hasPrefix("python3.")
                || executableName.hasPrefix("code helper")
                || executablePath.contains("/visual studio code.app/")
        }
    }

    /// Reads up to `maxArgs` command-line arguments via `sysctl(CTL_KERN, KERN_PROCARGS2, pid)`.
    /// Pure in-memory kernel read: zero subprocesses, zero file descriptors.
    private static func readProcessArguments(pid: pid_t, maxArgs: Int) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size: size_t = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0,
              size > MemoryLayout<Int32>.size,
              size <= 512 * 1024
        else { return [] }

        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &size, nil, 0) == 0,
              size > MemoryLayout<Int32>.size
        else { return [] }

        let argc: Int32 = buffer.withUnsafeBytes { raw in
            raw.loadUnaligned(as: Int32.self)
        }
        guard argc > 0 else { return [] }

        var cursor = MemoryLayout<Int32>.size
        // Skip exec_path string
        while cursor < size && buffer[cursor] != 0 { cursor += 1 }
        // Skip trailing NUL padding after exec_path
        while cursor < size && buffer[cursor] == 0 { cursor += 1 }

        var args: [String] = []
        let limit = min(Int(argc), maxArgs)
        args.reserveCapacity(limit)

        while cursor < size && args.count < limit {
            let start = cursor
            while cursor < size && buffer[cursor] != 0 { cursor += 1 }
            if cursor > start {
                if let str = String(bytes: buffer[start..<cursor], encoding: .utf8) {
                    args.append(str)
                }
            }
            cursor += 1
        }
        return args
    }
}
