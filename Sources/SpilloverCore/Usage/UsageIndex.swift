import Foundation

/// What the usage totals need from an account's transcripts, kept in `<root>/cache` so a scan reads
/// only what was written since the last one. Per assistant message: token counters, time, model,
/// working directory and a hash of its id. Transcripts are named by a hash of their path. No
/// message content.
///
/// A flat file of fixed-size numbers, used as it is rather than decoded: a year of heavy use is a few
/// hundred thousand messages, and turning those into objects on every scan took most of its time
/// and memory. A file that is damaged, or that others could write, counts as no index.
struct UsageIndex {
    struct Record: Equatable {
        /// `stableHash` of the message id; 0 when it has none.
        var id: UInt64
        /// Seconds since 1970; NaN when unknown.
        var time: Double
        /// Positions in `strings`.
        var model: UInt32
        var folder: UInt32
        var input: UInt32
        var output: UInt32
        var cacheCreation: UInt32
        var cacheRead: UInt32

        static let size = 40
    }

    /// One transcript: how far it was read, and where its records are.
    struct Entry {
        /// Zero inode: converted from the older index, which did not keep one.
        var stamp: FileStamp
        /// Bytes read so far, up to the end of the last whole line.
        var offset: Int64
        fileprivate var saved: Range<Int>
        var added: [Record] = []

        init(stamp: FileStamp, offset: Int64 = 0) {
            self.stamp = stamp
            self.offset = offset
            saved = 0..<0
        }
    }

    private(set) var strings: [String] = []
    private var positions: [String: UInt32] = [:]
    /// By `stableHash` of the transcript's path.
    var entries: [UInt64: Entry] = [:]
    /// The saved file; its records start at `recordsAt`.
    private var data = Data()
    private var recordsAt = 0

    init() {}

    mutating func position(of s: String) -> UInt32 {
        if let p = positions[s] { return p }
        let p = UInt32(strings.count)
        strings.append(s)
        positions[s] = p
        return p
    }

    mutating func record(_ line: TranscriptUsageReader.Line) -> Record {
        Record(
            id: Self.messageID(line.id), time: line.time ?? .nan, model: position(of: line.model), folder: position(of: line.folder),
            input: UInt32(clamping: line.input), output: UInt32(clamping: line.output),
            cacheCreation: UInt32(clamping: line.cacheCreation), cacheRead: UInt32(clamping: line.cacheRead))
    }

    /// Calls `body` with every record of `entry`, oldest first.
    func forEachRecord(of entry: Entry, _ body: (Record) -> Void) {
        data.withUnsafeBytes { raw in
            for i in entry.saved { body(Self.record(raw, at: recordsAt + i * Record.size)) }
        }
        entry.added.forEach(body)
    }

    // MARK: File

    private static let magic = Data("spillover usage-index 2\n".utf8)  // 24 bytes: numbers stay aligned
    private static let entrySize = 72
    /// Magic, checksum, and the numbers of strings, entries and records.
    private static let headerSize = 24 + 8 + 24

    static func load(_ url: URL) -> UsageIndex? {
        guard SafeFS.trustProblem(url, name: "the index") == nil,
            // Read, not mapped: cut short by another program while mapped, it would end this process.
            let data = try? Data(contentsOf: url), data.count >= headerSize, data.starts(with: magic)
        else { return nil }
        var index = UsageIndex()
        let ok = data.withUnsafeBytes { raw -> Bool in
            func word(_ at: Int) -> UInt64 { UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: at, as: UInt64.self)) }
            guard word(24) == checksum(raw, from: 32), let strings = Int(exactly: word(32)), let entries = Int(exactly: word(40)),
                let records = Int(exactly: word(48)), strings <= raw.count, entries <= raw.count, records <= raw.count
            else { return false }
            index.recordsAt = headerSize + entries * entrySize
            var at = index.recordsAt + records * Record.size
            guard at <= raw.count else { return false }
            for _ in 0..<strings {
                guard at + 8 <= raw.count, let n = Int(exactly: word(at)), n <= raw.count - at - 8 else { return false }
                _ = index.position(of: String(decoding: raw[(at + 8)..<(at + 8 + n)], as: UTF8.self))
                at += 8 + n
            }
            guard index.strings.count == strings else { return false }
            index.entries.reserveCapacity(entries)
            for i in 0..<entries {
                let e = headerSize + i * entrySize
                guard let first = Int(exactly: word(e + 56)), let count = Int(exactly: word(e + 64)), first <= records, count <= records - first
                else { return false }
                var entry = Entry(
                    stamp: FileStamp(
                        device: word(e + 8), inode: word(e + 16), size: Int64(bitPattern: word(e + 24)),
                        modified: Int64(bitPattern: word(e + 32)), changed: Int64(bitPattern: word(e + 40))),
                    offset: Int64(bitPattern: word(e + 48)))
                entry.saved = first..<(first + count)
                index.entries[word(e)] = entry
            }
            for i in 0..<records {
                let r = record(raw, at: index.recordsAt + i * Record.size)
                guard r.model < strings, r.folder < strings else { return false }
            }
            return true
        }
        guard ok else { return nil }
        index.data = data
        return index
    }

    func save(to url: URL) throws {
        let all = Array(entries)
        let total = all.reduce(0) { $0 + $1.value.saved.count + $1.value.added.count }
        var out = Data(capacity: Self.headerSize + all.count * Self.entrySize + total * Record.size + strings.count * 64)
        func put(_ v: UInt64) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        out.append(Self.magic)
        put(0)
        put(UInt64(strings.count))
        put(UInt64(all.count))
        put(UInt64(total))
        var first = 0
        for (key, e) in all {
            let s = e.stamp, count = e.saved.count + e.added.count
            for w in [
                key, s.device, s.inode, UInt64(bitPattern: s.size), UInt64(bitPattern: s.modified), UInt64(bitPattern: s.changed),
                UInt64(bitPattern: e.offset), UInt64(first), UInt64(count),
            ] { put(w) }
            first += count
        }
        for (_, e) in all {
            if !e.saved.isEmpty {
                let from = data.startIndex + recordsAt
                out.append(data[(from + e.saved.lowerBound * Record.size)..<(from + e.saved.upperBound * Record.size)])
            }
            for r in e.added {
                put(r.id)
                put(r.time.bitPattern)
                for (a, b) in [(r.model, r.folder), (r.input, r.output), (r.cacheCreation, r.cacheRead)] { put(UInt64(a) | UInt64(b) << 32) }
            }
        }
        for s in strings {
            put(UInt64(s.utf8.count))
            out.append(contentsOf: s.utf8)
        }
        let sum = out.withUnsafeBytes { Self.checksum($0, from: 32) }
        withUnsafeBytes(of: sum.littleEndian) { out.replaceSubrange(24..<32, with: $0) }
        try SafeFS.ensureDir(url.deletingLastPathComponent())
        try SafeFS.writeAtomic(out, to: url)
    }

    private static func record(_ raw: UnsafeRawBufferPointer, at: Int) -> Record {
        func word(_ i: Int) -> UInt64 { UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: at + i * 8, as: UInt64.self)) }
        let (a, b, c) = (word(2), word(3), word(4))
        return Record(
            id: word(0), time: Double(bitPattern: word(1)), model: UInt32(truncatingIfNeeded: a), folder: UInt32(a >> 32),
            input: UInt32(truncatingIfNeeded: b), output: UInt32(b >> 32),
            cacheCreation: UInt32(truncatingIfNeeded: c), cacheRead: UInt32(c >> 32))
    }

    /// FNV-1a over 8-byte words (the last one padded), over everything after the checksum itself.
    private static func checksum(_ raw: UnsafeRawBufferPointer, from start: Int) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        var at = start
        while at + 8 <= raw.count {
            h = (h ^ UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: at, as: UInt64.self))) &* 0x100_0000_01b3
            at += 8
        }
        var last: UInt64 = 0
        while at < raw.count {
            last = last << 8 | UInt64(raw[at])
            at += 1
        }
        return (h ^ last) &* 0x100_0000_01b3
    }

    // MARK: The older index

    /// Versions up to 0.1.33 kept the same facts as JSON. It is taken over once: without it, the
    /// first scan after an update would read every transcript again.
    static func converting(json url: URL) -> UsageIndex? {
        struct OldRecord: Decodable {
            var id: String?
            var ts: Double?
            var model: String
            var cwd: String
            var i: Int, o: Int, cw: Int, cr: Int
        }
        struct OldFile: Decodable {
            var size: Int
            var offset: Int
            var records: [OldRecord]
        }
        struct Old: Decodable {
            var version: Int
            var files: [String: OldFile]
        }
        guard SafeFS.trustProblem(url, name: "the index") == nil, let data = try? Data(contentsOf: url),
            let old = try? JSONDecoder().decode(Old.self, from: data), old.version == 1
        else { return nil }
        var index = UsageIndex()
        for (path, f) in old.files {
            var e = Entry(stamp: FileStamp(device: 0, inode: 0, size: Int64(f.size), modified: 0, changed: 0), offset: Int64(f.offset))
            e.added = f.records.map { r in
                Record(
                    id: messageID(r.id), time: r.ts ?? .nan, model: index.position(of: r.model), folder: index.position(of: r.cwd),
                    input: UInt32(clamping: r.i), output: UInt32(clamping: r.o),
                    cacheCreation: UInt32(clamping: r.cw), cacheRead: UInt32(clamping: r.cr))
            }
            index.entries[stableHash(path.utf8)] = e
        }
        return index
    }

    static func messageID(_ id: String?) -> UInt64 { id.map { max(1, stableHash($0.utf8)) } ?? 0 }
}
