#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// What a file was when it was looked at. Two equal stamps mean it was not written, replaced or
/// re-moded in between (a change keeps neither the change time nor, usually, the size).
struct FileStamp: Equatable, Hashable, Sendable {
    var device: UInt64
    var inode: UInt64
    var size: Int64
    /// Nanoseconds since 1970.
    var modified: Int64
    var changed: Int64

    init(device: UInt64, inode: UInt64, size: Int64, modified: Int64, changed: Int64) {
        self.device = device
        self.inode = inode
        self.size = size
        self.modified = modified
        self.changed = changed
    }

    /// Follows symlinks. Nil when nothing is there.
    init?(path: String) {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        self.init(st)
    }

    init(_ st: stat) {
        func ns(_ t: timespec) -> Int64 { Int64(t.tv_sec) &* 1_000_000_000 &+ Int64(t.tv_nsec) }
        #if canImport(Darwin)
        let (m, c) = (st.st_mtimespec, st.st_ctimespec)
        #else
        let (m, c) = (st.st_mtim, st.st_ctim)
        #endif
        self.init(
            device: UInt64(truncatingIfNeeded: st.st_dev), inode: UInt64(truncatingIfNeeded: st.st_ino),
            size: Int64(st.st_size), modified: ns(m), changed: ns(c))
    }

    var modifiedDate: Date { Date(timeIntervalSince1970: Double(modified) / 1e9) }
}

/// Lists an account's transcripts (`<config>/projects/<folder>/<id>.jsonl`). Asks the system for
/// names, sizes and times only: Foundation also looks up each file's owner by name, which on Linux
/// reads /etc/passwd and /etc/group again for every file.
enum TranscriptFiles {
    struct Found: Sendable {
        let path: String
        /// The file's name without `.jsonl`.
        let name: String
        let stamp: FileStamp
    }

    /// The transcripts directly inside each folder of `projects`: main chats, not subagents.
    static func main(in projects: String) -> [Found] {
        var out: [Found] = []
        for dir in entries(projects) where dir.kind != .file {
            list(projects + "/" + dir.name, into: &out, deep: false)
        }
        return out
    }

    /// Every transcript below `projects`, subagents' too.
    static func all(in projects: String) -> [Found] {
        var out: [Found] = []
        list(projects, into: &out, deep: true)
        return out
    }

    private enum Kind { case file, folder, other }

    private static func list(_ folder: String, into out: inout [Found], deep: Bool) {
        for e in entries(folder) {
            let path = folder + "/" + e.name
            if e.name.hasSuffix(".jsonl"), e.kind != .folder {
                var st = stat()
                guard stat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { continue }
                var stamp = FileStamp(st)
                // A link counts as changed when it or its target was, whichever is later.
                var link = stat()
                if e.kind == .other, lstat(path, &link) == 0 { stamp.modified = max(stamp.modified, FileStamp(link).modified) }
                out.append(Found(path: path, name: String(e.name.dropLast(6)), stamp: stamp))
            } else if deep, e.kind != .file {
                // Links to folders are not followed below the top, so nothing is listed twice.
                var st = stat()
                guard e.kind == .folder || (lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR) else { continue }
                list(path, into: &out, deep: true)
            }
        }
    }

    private static func entries(_ folder: String) -> [(name: String, kind: Kind)] {
        guard let dir = opendir(folder) else { return [] }
        defer { closedir(dir) }
        var out: [(String, Kind)] = []
        while let e = readdir(dir) {
            let name = withUnsafePointer(to: &e.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: $0.pointee)) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            // d_type: 4 is a folder and 8 a file on both systems; links and "unknown" are looked at.
            out.append((name, e.pointee.d_type == 8 ? .file : e.pointee.d_type == 4 ? .folder : .other))
        }
        return out
    }
}

/// A 64-bit FNV-1a hash that is the same in every run (Swift's own is seeded per process).
func stableHash(_ bytes: some Sequence<UInt8>) -> UInt64 {
    var h: UInt64 = 0xcbf2_9ce4_8422_2325
    for b in bytes { h = (h ^ UInt64(b)) &* 0x100_0000_01b3 }
    return h
}
