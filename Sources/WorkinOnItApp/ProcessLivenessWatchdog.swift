import Darwin
import Foundation

/// Read-only macOS libproc watchdog that checks which watched session log files are currently
/// held open by live agent processes. Used strictly to demote exited sessions (never to promote).
enum ProcessLivenessWatchdog {
    private static let candidateProcessTokens: [String] = [
        "claude",
        "codex",
        "agy",
        "antigravity",
        "language_server",
        "copilot",
        "gemini",
        "qwen",
        "kimi",
        "cursor",
        "opencode",
        "kilo",
        "mimo",
        "zcode",
        "cline",
        "node",
        "bun",
        "deno",
        "electron",
    ]

    private static let exactProcessNames: Set<String> = [
        "agent",
    ]

    static func isProcessAlive(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    static func openFilePaths(under prefixes: [String]) -> Set<String> {
        let normalizedPrefixes = prefixes.map { prefix in
            let standardized = URL(fileURLWithPath: prefix).resolvingSymlinksInPath().standardizedFileURL.path
            return standardized.hasSuffix("/") ? standardized : standardized + "/"
        }
        guard !normalizedPrefixes.isEmpty else { return [] }

        let initialCount = proc_listallpids(nil, 0)
        guard initialCount > 0 else { return [] }

        var pids = [pid_t](repeating: 0, count: Int(initialCount) + 64)
        let bytesFilled = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        guard bytesFilled > 0 else { return [] }

        let pidCount = Int(bytesFilled) / MemoryLayout<pid_t>.stride
        var openPaths: Set<String> = []
        var nameBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))

        for index in 0..<min(pidCount, pids.count) {
            let pid = pids[index]
            guard pid > 0 else { continue }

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
}
