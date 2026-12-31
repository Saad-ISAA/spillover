import Foundation

/// Remembers which transcripts did not end on a usage limit when they were last read, so looking
/// for stopped chats reads only the ones written to since. Kept in `<root>/cache/quiet-chats`, for
/// every process: one line's worth of numbers per transcript (a hash of its path and its stamp),
/// no path, name or text. A stopped chat is never kept here, so it is read every time.
///
/// Being wrong is safe one way only, so anything unexpected in the file means "nothing remembered".
struct QuietChats {
    private struct Key: Hashable {
        let path: UInt64
        let stamp: FileStamp
    }

    private static let magic = Data("spillover quiet-chats 1\n".utf8)
    private static let words = 6
    /// New transcripts worth a write; fewer are simply read again.
    private static let worthSaving = 32

    private let url: URL
    private var known: Set<Key>
    private var seen: Set<Key> = []
    private var added = 0

    init(env: SBEnvironment) {
        url = env.paths.root.appendingPathComponent("cache", isDirectory: true).appendingPathComponent("quiet-chats")
        known = Self.load(url)
    }

    /// True when this very state of the transcript was read before and had no limit at its end.
    mutating func isQuiet(_ file: TranscriptFiles.Found) -> Bool {
        let key = Key(path: stableHash(file.path.utf8), stamp: file.stamp)
        guard known.contains(key) else { return false }
        seen.insert(key)
        return true
    }

    /// `file` is as it was listed, before it was read: what is written meanwhile gives another stamp.
    mutating func remember(_ file: TranscriptFiles.Found) {
        seen.insert(Key(path: stableHash(file.path.utf8), stamp: file.stamp))
        added += 1
    }

    /// Writes what this scan saw; transcripts that are gone or have changed leave the file.
    func save() {
        guard added >= Self.worthSaving else { return }
        var body = Data(capacity: seen.count * Self.words * 8)
        for k in seen {
            let s = k.stamp
            for w in [k.path, s.device, s.inode, UInt64(bitPattern: s.size), UInt64(bitPattern: s.modified), UInt64(bitPattern: s.changed)] {
                withUnsafeBytes(of: w.littleEndian) { body.append(contentsOf: $0) }
            }
        }
        var data = Self.magic
        withUnsafeBytes(of: stableHash(body).littleEndian) { data.append(contentsOf: $0) }
        data.append(body)
        try? SafeFS.ensureDir(url.deletingLastPathComponent())
        try? SafeFS.writeAtomic(data, to: url)
    }

    private static func load(_ url: URL) -> Set<Key> {
        guard SafeFS.trustProblem(url, name: "the cache") == nil, let data = try? Data(contentsOf: url),
            data.starts(with: magic), data.count >= magic.count + 8
        else { return [] }
        let body = data.dropFirst(magic.count + 8)
        guard body.count % (words * 8) == 0 else { return [] }
        return data.withUnsafeBytes { raw in
            func word(_ at: Int) -> UInt64 { UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: at, as: UInt64.self)) }
            let start = magic.count + 8
            guard stableHash(raw[start...]) == word(magic.count) else { return [] }
            var out = Set<Key>(minimumCapacity: body.count / (words * 8))
            for at in stride(from: start, to: raw.count, by: words * 8) {
                out.insert(
                    Key(
                        path: word(at),
                        stamp: FileStamp(
                            device: word(at + 8), inode: word(at + 16), size: Int64(bitPattern: word(at + 24)),
                            modified: Int64(bitPattern: word(at + 32)), changed: Int64(bitPattern: word(at + 40)))))
            }
            return out
        }
    }
}
