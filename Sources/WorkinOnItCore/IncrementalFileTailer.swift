import Foundation

/// Read-only incremental JSONL tailer tracking per-file inode, byte offset, and partial line buffers.
public struct IncrementalFileTailer: Sendable {
    private struct FileCursor: Sendable {
        var inode: UInt64
        var offset: UInt64
        var remainder: Data
    }

    private let initialTailBytes: UInt64
    private let maxReadChunkBytes: Int
    private var cursors: [URL: FileCursor] = [:]

    public init(initialTailBytes: UInt64 = 64 * 1024, maxReadChunkBytes: Int = 256 * 1024) {
        self.initialTailBytes = initialTailBytes
        self.maxReadChunkBytes = maxReadChunkBytes
    }

    public mutating func reset(for url: URL) {
        cursors.removeValue(forKey: url)
    }

    public mutating func prune(keeping activeURLs: Set<URL>) {
        cursors = cursors.filter { activeURLs.contains($0.key) }
    }

    /// Reads newly appended complete UTF-8 lines from `url` without modifying the file.
    public mutating func readNewLines(from url: URL) -> [String] {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let sizeNumber = attrs[.size] as? NSNumber
        else { return [] }

        let fileSize = sizeNumber.uint64Value
        let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0

        var cursor = cursors[url]
        var skippedPartialHead = false

        if var existing = cursor {
            if existing.inode != inode || fileSize < existing.offset {
                // File rotated or truncated; restart from tail window.
                let startOffset = fileSize > initialTailBytes ? (fileSize - initialTailBytes) : 0
                skippedPartialHead = startOffset > 0
                existing = FileCursor(inode: inode, offset: startOffset, remainder: Data())
            }
            cursor = existing
        } else {
            let startOffset = fileSize > initialTailBytes ? (fileSize - initialTailBytes) : 0
            skippedPartialHead = startOffset > 0
            cursor = FileCursor(inode: inode, offset: startOffset, remainder: Data())
        }

        guard var activeCursor = cursor else { return [] }
        guard fileSize > activeCursor.offset else {
            cursors[url] = activeCursor
            return []
        }

        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }

        do {
            try handle.seek(toOffset: activeCursor.offset)
        } catch {
            return []
        }

        var buffer = activeCursor.remainder
        activeCursor.remainder = Data()

        let bytesToRead = min(UInt64(maxReadChunkBytes), fileSize - activeCursor.offset)
        guard let chunk = try? handle.read(upToCount: Int(bytesToRead)), !chunk.isEmpty else {
            cursors[url] = activeCursor
            return []
        }
        activeCursor.offset += UInt64(chunk.count)
        buffer.append(chunk)

        let newlineByte: UInt8 = 0x0A
        var lines: [String] = []
        var searchStart = buffer.startIndex

        while let nlIndex = buffer[searchStart...].firstIndex(of: newlineByte) {
            let slice = buffer[searchStart..<nlIndex]
            searchStart = buffer.index(after: nlIndex)
            if skippedPartialHead {
                skippedPartialHead = false
                continue
            }
            if !slice.isEmpty, var line = String(data: slice, encoding: .utf8) {
                if line.hasSuffix("\r") { line.removeLast() }
                if !line.isEmpty { lines.append(line) }
            }
        }

        if searchStart < buffer.endIndex {
            activeCursor.remainder = Data(buffer[searchStart...])
        }
        cursors[url] = activeCursor
        return lines
    }
}
