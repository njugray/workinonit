import Darwin
import Foundation
import WorkinOnItCore

/// Read-only macOS `libproc` + `KERN_PROCARGS2` watchdog.
/// 1. `detectActiveAgentTools()` cheaply inspects current-user processes in memory (0 subprocesses, 0 fds)
///    to gate FSEvents and SQLite/snapshot polling strictly on running agents.
/// 2. `openFilePaths(under:)` verifies which tracked session logs are still held open by live processes.
enum ProcessLivenessWatchdog {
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

    /// Scans current-user processes using `proc_listallpids` + `proc_pidpath` + `KERN_PROCARGS2`
    /// and returns the set of `AgentToolKind` currently executing on this Mac.
    static func detectActiveAgentTools() -> Set<AgentToolKind> {
        let selfPID = getpid()
        let currentUID = getuid()
        let pids = listAllPIDs()
        guard !pids.isEmpty else { return [] }

        var activeTools: Set<AgentToolKind> = []
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        var nameBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))

        for pid in pids where pid > 0 && pid != selfPID {
            var bsdInfo = proc_bsdinfo()
            let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.size)
            let bsdRet = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, bsdSize)
            if bsdRet == bsdSize, bsdInfo.pbi_uid != currentUID {
                continue
            }

            let nameLen = nameBuffer.withUnsafeMutableBytes { buf in
                proc_name(pid, buf.baseAddress, UInt32(buf.count - 1))
            }
            let procName: String
            if nameLen > 0 {
                nameBuffer[min(Int(nameLen), nameBuffer.count - 1)] = 0
                procName = String(cString: nameBuffer)
            } else {
                procName = ""
            }

            let pathLen = pathBuffer.withUnsafeMutableBytes { buf in
                proc_pidpath(pid, buf.baseAddress, UInt32(buf.count - 1))
            }
            let execPath: String
            if pathLen > 0 {
                pathBuffer[min(Int(pathLen), pathBuffer.count - 1)] = 0
                execPath = String(cString: pathBuffer)
            } else {
                execPath = ""
            }

            let effectiveName = !procName.isEmpty
                ? procName
                : URL(fileURLWithPath: execPath).lastPathComponent
            guard !effectiveName.isEmpty else { continue }

            let lowerName = effectiveName.lowercased()
            let needsArgs = shouldInspectArguments(executableName: lowerName, executablePath: execPath.lowercased())
            let args = needsArgs ? readProcessArguments(pid: pid, maxArgs: 12) : []

            let cmd = ProcessCommandLine(
                pid: pid,
                executableName: effectiveName,
                executablePath: execPath,
                arguments: args
            )
            let matched = AgentProcessMatcher.matchTools(for: cmd)
            if !matched.isEmpty {
                activeTools.formUnion(matched)
            }
        }

        return activeTools
    }

    static func openFilePaths(under prefixes: [String]) -> Set<String> {
        let normalizedPrefixes = prefixes.map { prefix in
            let standardized = URL(fileURLWithPath: prefix).resolvingSymlinksInPath().standardizedFileURL.path
            return standardized.hasSuffix("/") ? standardized : standardized + "/"
        }
        guard !normalizedPrefixes.isEmpty else { return [] }

        let pids = listAllPIDs()
        guard !pids.isEmpty else { return [] }

        let currentUID = getuid()
        var openPaths: Set<String> = []
        var nameBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))

        for pid in pids where pid > 0 {
            var bsdInfo = proc_bsdinfo()
            let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.size)
            let bsdRet = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, bsdSize)
            if bsdRet == bsdSize, bsdInfo.pbi_uid != currentUID {
                continue
            }

            let nameLength = nameBuffer.withUnsafeMutableBytes { buf in
                proc_name(pid, buf.baseAddress, UInt32(buf.count - 1))
            }
            guard nameLength > 0 else { continue }
            nameBuffer[min(Int(nameLength), nameBuffer.count - 1)] = 0
            let processName = String(cString: nameBuffer).lowercased()
            let matchesToken = exactProcessNames.contains(processName)
                || candidateProcessTokens.contains(where: { processName.contains($0) })
            guard matchesToken else { continue }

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

                let path = withUnsafePointer(to: vnodeInfo.pvip.vip_path) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { cStr in
                        String(cString: cStr)
                    }
                }
                guard !path.isEmpty else { continue }
                let standardized = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
                if normalizedPrefixes.contains(where: { standardized.hasPrefix($0) }) {
                    openPaths.insert(standardized)
                }
            }
        }

        return openPaths
    }

    // MARK: - Low-level macOS libproc / sysctl helpers

    private static func listAllPIDs() -> [pid_t] {
        let initialCount = proc_listallpids(nil, 0)
        guard initialCount > 0 else { return [] }

        var pids = [pid_t](repeating: 0, count: Int(initialCount) + 64)
        let bytesFilled = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        guard bytesFilled > 0 else { return [] }

        let pidCount = min(Int(bytesFilled) / MemoryLayout<pid_t>.stride, pids.count)
        return Array(pids.prefix(pidCount))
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
