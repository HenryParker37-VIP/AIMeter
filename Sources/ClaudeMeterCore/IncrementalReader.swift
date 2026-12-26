import Foundation

/// Where we stopped reading a transcript file.
public struct FileCursor: Equatable, Sendable, Codable {
    public var path: String
    /// Device + inode. A change means the file was replaced (rotation) → re-read from 0.
    public var fileId: String
    /// Byte offset just past the last complete line consumed.
    public var offset: Int64
    public var size: Int64
    public var mtime: Double
    /// Hash of the first `headLength` bytes. Detects a replaced file even when the OS reuses the inode.
    public var headHash: String
    public var headLength: Int

    public init(path: String, fileId: String, offset: Int64, size: Int64, mtime: Double,
                headHash: String = "", headLength: Int = 0) {
        self.path = path; self.fileId = fileId; self.offset = offset; self.size = size; self.mtime = mtime
        self.headHash = headHash; self.headLength = headLength
    }
}

public struct FileStat: Equatable, Sendable {
    public var fileId: String
    public var size: Int64
    public var mtime: Double

    public static func of(_ path: String) -> FileStat? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              (attrs[.type] as? FileAttributeType) == .typeRegular else { return nil }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let inode = (attrs[.systemFileNumber] as? NSNumber)?.stringValue ?? "?"
        let dev = (attrs[.systemNumber] as? NSNumber)?.stringValue ?? "?"
        return FileStat(fileId: "\(dev):\(inode)", size: size, mtime: mtime)
    }
}

public struct ReadResult: Sendable {
    public var cursor: FileCursor
    public var linesRead: Int
    /// True when the file was truncated or replaced and reading restarted at 0.
    public var restarted: Bool
}

/// Reads only bytes appended since the last cursor and yields complete lines.
/// A trailing partial line (writer still mid-write) is left for the next pass.
public enum IncrementalJSONLReader {
    public static let chunkSize = 1 << 20  // 1 MiB
    static let headSize = 256

    static func headHash(path: String, length: Int) -> String? {
        guard length > 0, let fh = FileHandle(forReadingAtPath: path) else { return length == 0 ? "" : nil }
        defer { try? fh.close() }
        guard let data = try? fh.read(upToCount: length), data.count == length else { return nil }
        return TranscriptLineParser.stableHash(data)
    }

    public static func needsRead(path: String, cursor: FileCursor?) -> Bool {
        guard let st = FileStat.of(path) else { return false }
        guard let c = cursor else { return st.size > 0 }
        return c.fileId != st.fileId || st.size != c.offset || st.mtime != c.mtime
    }

    public static func read(path: String, cursor: FileCursor?, onLine: (Data) -> Void) throws -> ReadResult {
        guard let st = FileStat.of(path) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: path])
        }
        var start: Int64 = 0
        var restarted = false
        if let c = cursor {
            let sameHead = c.headLength == 0 || headHash(path: path, length: c.headLength) == c.headHash
            if c.fileId == st.fileId && st.size >= c.offset && sameHead {
                start = c.offset
            } else {
                restarted = true
            }
        }
        let end = st.size  // snapshot: bytes appended during this pass are read next time
        let headLen = Int(min(Int64(headSize), end))
        var cursorOut = FileCursor(path: path, fileId: st.fileId, offset: start, size: st.size, mtime: st.mtime,
                                   headHash: headHash(path: path, length: headLen) ?? "", headLength: headLen)
        guard end > start else {
            return ReadResult(cursor: cursorOut, linesRead: 0, restarted: restarted)
        }

        guard let fh = FileHandle(forReadingAtPath: path) else {
            throw CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: path])
        }
        defer { try? fh.close() }
        try fh.seek(toOffset: UInt64(start))

        var pending = Data()
        var consumed = start
        var position = start
        var lines = 0
        while position < end {
            let want = Int(min(Int64(chunkSize), end - position))
            guard let chunk = try fh.read(upToCount: want), !chunk.isEmpty else { break }
            position += Int64(chunk.count)
            pending.append(chunk)

            var lineStart = pending.startIndex
            while let nl = pending[lineStart...].firstIndex(of: 0x0A) {
                var line = pending[lineStart..<nl]
                if line.last == 0x0D { line = line.dropLast() }
                if !line.isEmpty { drainPool { onLine(Data(line)) }; lines += 1 }
                consumed += Int64(nl - lineStart + 1)
                lineStart = pending.index(after: nl)
            }
            pending = Data(pending[lineStart...])
        }
        cursorOut.offset = consumed
        return ReadResult(cursor: cursorOut, linesRead: lines, restarted: restarted)
    }
}

/// Frees Foundation's autoreleased JSON objects per line so importing gigabytes of logs keeps memory flat.
@inline(__always)
func drainPool(_ body: () -> Void) {
    #if canImport(ObjectiveC)
    autoreleasepool { body() }
    #else
    body()
    #endif
}
