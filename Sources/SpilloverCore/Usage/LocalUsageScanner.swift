import Foundation

public struct TokenTotals: Codable, Equatable, Sendable {
    public var input = 0
    public var output = 0
    public var cacheCreation = 0
    public var cacheRead = 0
    public var messages = 0

    public init() {}

    public var total: Int { input + output + cacheCreation + cacheRead }

    mutating func add(_ other: TokenTotals) {
        input += other.input
        output += other.output
        cacheCreation += other.cacheCreation
        cacheRead += other.cacheRead
        messages += other.messages
    }
}

public struct UsageReport: Equatable, Sendable {
    public var total = TokenTotals()
    /// "yyyy-MM-dd" (UTC) -> totals
    public var byDay: [String: TokenTotals] = [:]
    public var byModel: [String: TokenTotals] = [:]
    /// Working directory recorded by Claude Code -> totals
    public var byProject: [String: TokenTotals] = [:]
    /// Estimated cost for priced models only (lower bound when `unpricedModels` is non-empty).
    public var pricedCostUSD: Double = 0
    public var unpricedModels: Set<String> = []

    public init() {}
}

/// Optional per-model prices (USD per million tokens), supplied by the user in
/// `<root>/prices.json`. Spillover ships no prices of its own: an unknown price is reported as
/// "unpriced", never as zero.
public struct PriceTable: Codable, Equatable, Sendable {
    public struct Price: Codable, Equatable, Sendable {
        public var input: Double
        public var output: Double
        public var cacheWrite: Double?
        public var cacheRead: Double?
    }

    /// Model id or id prefix -> price. Longest matching prefix wins.
    public var models: [String: Price] = [:]

    public init(models: [String: Price] = [:]) {
        self.models = models
    }

    public static func load(env: SBEnvironment) -> PriceTable {
        let url = env.paths.root.appendingPathComponent("prices.json")
        guard let data = try? Data(contentsOf: url),
            let table = try? JSONDecoder().decode(PriceTable.self, from: data)
        else { return PriceTable() }
        return table
    }

    public func price(for model: String) -> Price? {
        models.filter { model.hasPrefix($0.key) }.max { $0.key.count < $1.key.count }?.value
    }

    public func cost(_ t: TokenTotals, model: String) -> Double? {
        guard let p = price(for: model) else { return nil }
        let m = 1_000_000.0
        return Double(t.input) * p.input / m + Double(t.output) * p.output / m
            + Double(t.cacheCreation) * (p.cacheWrite ?? p.input) / m
            + Double(t.cacheRead) * (p.cacheRead ?? p.input) / m
    }
}

/// Token totals from a profile's local Claude Code session logs (`<config>/projects/**/*.jsonl`).
/// Reads only the usage counters, model, timestamp and working directory of each assistant
/// message; message content is never stored or returned.
public struct LocalUsageScanner {
    private let env: SBEnvironment

    public init(env: SBEnvironment) {
        self.env = env
    }

    public func scan(profile: Profile, since: Date, prices: PriceTable? = nil) -> UsageReport {
        let dir = URL(fileURLWithPath: profile.configDir ?? env.paths.defaultClaudeDir.path)
            .appendingPathComponent("projects", isDirectory: true)
        var report = UsageReport()
        let fm = FileManager.default
        guard
            let walker = fm.enumerator(
                at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])
        else { return report }
        // Which logs to read: those touched since `since`.
        var files: [(path: String, size: Int, modified: Double)] = []
        for case let url as URL in walker where url.pathExtension == "jsonl" {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let modified = values?.contentModificationDate ?? Date()
            if modified < since { continue }
            files.append((url.path, values?.fileSize ?? 0, modified.timeIntervalSince1970))
        }
        // The index keeps each log's usage lines, so a later scan reads only what was added since.
        let indexURL = Self.indexURL(root: env.paths.root, logs: dir)
        var index = Self.loadIndex(indexURL)
        var changed = false
        let lock = NSLock()
        var updates: [String: IndexedFile] = [:]
        DispatchQueue.concurrentPerform(iterations: files.count) { i in
            let f = files[i]
            let old = index.files[f.path]
            if let old, old.size == f.size, old.modified == f.modified { return }
            guard let handle = FileHandle(forReadingAtPath: f.path) else { return }
            defer { try? handle.close() }
            // A log that only grew is read from where the last scan stopped; anything else, from the start.
            var entry = IndexedFile(size: f.size, modified: f.modified, offset: 0, records: [])
            if let old, f.size >= old.size, old.offset <= f.size {
                entry.offset = old.offset
                entry.records = old.records
            }
            try? handle.seek(toOffset: UInt64(entry.offset))
            guard let data = try? handle.readToEnd() else { return }
            let (records, consumed) = Self.extract(data: data)
            entry.records += records
            entry.offset += consumed
            lock.lock()
            updates[f.path] = entry
            lock.unlock()
        }
        if !updates.isEmpty {
            for (k, v) in updates { index.files[k] = v }
            changed = true
        }
        let dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.timeZone = TimeZone(identifier: "UTC")
        dayFormatter.dateFormat = "yyyy-MM-dd"
        var seen = Set<String>()
        let cutoff = since.timeIntervalSince1970
        for f in files {
            guard let entry = index.files[f.path] else { continue }
            for r in entry.records {
                if let ts = r.ts, ts < cutoff { continue }
                if let id = r.id { guard seen.insert(id).inserted else { continue } }
                Self.add(r, day: r.ts.map { dayFormatter.string(from: Date(timeIntervalSince1970: $0)) } ?? "unknown", into: &report)
            }
        }
        if changed {
            // Logs that no longer exist leave the index.
            index.files = index.files.filter { fm.fileExists(atPath: $0.key) }
            Self.saveIndex(index, to: indexURL)
        }
        if let prices {
            report.pricedCostUSD = 0
            for (model, totals) in report.byModel {
                if let c = prices.cost(totals, model: model) {
                    report.pricedCostUSD += c
                } else {
                    report.unpricedModels.insert(model)
                }
            }
        }
        return report
    }

    /// One assistant message's counters, as kept in the index. No message content.
    struct Record: Codable, Equatable {
        var id: String?
        var ts: Double?
        var model: String
        var cwd: String
        var i: Int, o: Int, cw: Int, cr: Int
    }

    struct IndexedFile: Codable {
        var size: Int
        var modified: Double
        /// Bytes read so far: up to the end of the last whole line.
        var offset: Int
        var records: [Record]
    }

    struct Index: Codable {
        var version = 1
        var files: [String: IndexedFile] = [:]
    }

    static func indexURL(root: URL, logs: URL) -> URL {
        // One index per log folder, named by a stable hash of its path.
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in logs.standardizedFileURL.path.utf8 { h = (h ^ UInt64(b)) &* 0x100_0000_01b3 }
        return root.appendingPathComponent("cache", isDirectory: true)
            .appendingPathComponent("usage-\(String(h, radix: 16)).json")
    }

    static func loadIndex(_ url: URL) -> Index {
        guard let data = try? Data(contentsOf: url), let index = try? JSONDecoder().decode(Index.self, from: data),
            index.version == 1
        else { return Index() }
        return index
    }

    static func saveIndex(_ index: Index, to url: URL) {
        guard let data = try? JSONEncoder().encode(index) else { return }
        try? SafeFS.ensureDir(url.deletingLastPathComponent())
        try? SafeFS.writeAtomic(data, to: url)
    }

    static func add(_ r: Record, day: String, into report: inout UsageReport) {
        var t = TokenTotals()
        t.input = r.i
        t.output = r.o
        t.cacheCreation = r.cw
        t.cacheRead = r.cr
        t.messages = 1
        report.total.add(t)
        report.byModel[r.model, default: TokenTotals()].add(t)
        report.byProject[r.cwd, default: TokenTotals()].add(t)
        report.byDay[day, default: TokenTotals()].add(t)
    }

    /// The usage records in `data`, and how many bytes were whole lines (a partly written last
    /// line is left for the next scan).
    static func extract(data: Data) -> (records: [Record], consumed: Int) {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        var records: [Record] = []
        var consumed = 0
        var lineStart = data.startIndex
        while lineStart < data.endIndex {
            guard let lineEnd = data[lineStart...].firstIndex(of: 0x0A) else { break }
            let line = data[lineStart..<lineEnd]
            lineStart = data.index(after: lineEnd)
            consumed = lineStart - data.startIndex
            guard line.range(of: usageMarker) != nil,
                let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                let message = obj["message"] as? [String: Any],
                let usage = message["usage"] as? [String: Any]
            else { continue }
            let r = Record(
                id: message["id"] as? String,
                ts: (obj["timestamp"] as? String).flatMap { iso.date(from: $0) ?? isoPlain.date(from: $0) }?
                    .timeIntervalSince1970,
                model: (message["model"] as? String) ?? "unknown",
                cwd: (obj["cwd"] as? String) ?? "unknown",
                i: (usage["input_tokens"] as? NSNumber)?.intValue ?? 0,
                o: (usage["output_tokens"] as? NSNumber)?.intValue ?? 0,
                cw: (usage["cache_creation_input_tokens"] as? NSNumber)?.intValue ?? 0,
                cr: (usage["cache_read_input_tokens"] as? NSNumber)?.intValue ?? 0)
            if r.i + r.o + r.cw + r.cr == 0 { continue }
            records.append(r)
        }
        return (records, consumed)
    }

    static let usageMarker = Data("\"usage\"".utf8)

    /// Parse one JSONL file's bytes. Duplicate message ids (streamed partials) are counted once.
    static func accumulate(data: Data, since: Date, seen: inout Set<String>, into report: inout UsageReport) {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        let dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.timeZone = TimeZone(identifier: "UTC")
        dayFormatter.dateFormat = "yyyy-MM-dd"

        var lineStart = data.startIndex
        while lineStart < data.endIndex {
            let lineEnd = data[lineStart...].firstIndex(of: 0x0A) ?? data.endIndex
            let line = data[lineStart..<lineEnd]
            lineStart = lineEnd < data.endIndex ? data.index(after: lineEnd) : data.endIndex
            guard line.range(of: usageMarker) != nil,
                let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                let message = obj["message"] as? [String: Any],
                let usage = message["usage"] as? [String: Any]
            else { continue }

            let stamp = obj["timestamp"] as? String
            let date = stamp.flatMap { iso.date(from: $0) ?? isoPlain.date(from: $0) }
            if let date, date < since { continue }
            if let id = message["id"] as? String {
                guard seen.insert(id).inserted else { continue }
            }

            var t = TokenTotals()
            t.input = (usage["input_tokens"] as? NSNumber)?.intValue ?? 0
            t.output = (usage["output_tokens"] as? NSNumber)?.intValue ?? 0
            t.cacheCreation = (usage["cache_creation_input_tokens"] as? NSNumber)?.intValue ?? 0
            t.cacheRead = (usage["cache_read_input_tokens"] as? NSNumber)?.intValue ?? 0
            t.messages = 1
            if t.total == 0 { continue }

            let model = (message["model"] as? String) ?? "unknown"
            let project = (obj["cwd"] as? String) ?? "unknown"
            let day = date.map { dayFormatter.string(from: $0) } ?? "unknown"
            report.total.add(t)
            report.byModel[model, default: TokenTotals()].add(t)
            report.byProject[project, default: TokenTotals()].add(t)
            report.byDay[day, default: TokenTotals()].add(t)
        }
    }
}
