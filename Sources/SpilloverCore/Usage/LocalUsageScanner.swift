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
        let all = TranscriptFiles.all(in: dir.path)
        // Which logs to read: those touched since `since`.
        let files = all.filter { $0.stamp.modifiedDate >= since }.map { (key: stableHash($0.path.utf8), file: $0) }

        // The index keeps each log's usage lines, so a later scan reads only what was added since.
        let (indexURL, oldURL) = Self.indexURLs(root: env.paths.root, logs: dir)
        var worthSaving = false
        var index: UsageIndex
        if let saved = UsageIndex.load(indexURL) {
            index = saved
        } else {
            index = UsageIndex.converting(json: oldURL) ?? UsageIndex()
            worthSaving = true
        }

        let changed = files.filter { index.entries[$0.key]?.stamp != $0.file.stamp }
        let lock = NSLock()
        var next = 0
        var bytes: Int64 = 0
        // A few at a time: this runs in the background, beside the chats themselves.
        let workers = min(changed.count, max(1, min(4, ProcessInfo.processInfo.activeProcessorCount / 2)))
        let known = index.entries
        DispatchQueue.concurrentPerform(iterations: workers) { _ in
            while true {
                lock.lock()
                let i = next
                next += 1
                lock.unlock()
                guard i < changed.count else { return }
                let (key, file) = changed[i]
                // A log that only grew is read from where the last scan stopped; anything else, from the start.
                var entry = UsageIndex.Entry(stamp: file.stamp)
                // Not the log the index knew: until that is saved, the log growing back past its old
                // size would look like one that only grew.
                var startsOver = known[key] != nil
                if var old = known[key], file.stamp.size >= old.stamp.size, old.offset <= file.stamp.size,
                    old.stamp.inode == 0 || (old.stamp.inode == file.stamp.inode && old.stamp.device == file.stamp.device)
                {
                    old.stamp = file.stamp
                    entry = old
                    startsOver = false
                }
                guard let read = TranscriptUsageReader.read(file.path, from: entry.offset) else { continue }
                lock.lock()
                entry.added += read.lines.map { index.record($0) }
                bytes += read.end - entry.offset
                if startsOver { worthSaving = true }
                entry.offset = read.end
                index.entries[key] = entry
                lock.unlock()
            }
        }

        var seen = Set<UInt64>()
        var byDay: [Int?: TokenTotals] = [:]
        var byModel: [UInt32: TokenTotals] = [:]
        var byFolder: [UInt32: TokenTotals] = [:]
        let cutoff = since.timeIntervalSince1970
        for (key, _) in files {
            guard let entry = index.entries[key] else { continue }
            index.forEachRecord(of: entry) { r in
                if r.time < cutoff { return }  // false for an unknown time (NaN)
                if r.id != 0, !seen.insert(r.id).inserted { return }
                var t = TokenTotals()
                t.input = Int(r.input)
                t.output = Int(r.output)
                t.cacheCreation = Int(r.cacheCreation)
                t.cacheRead = Int(r.cacheRead)
                t.messages = 1
                report.total.add(t)
                byModel[r.model, default: TokenTotals()].add(t)
                byFolder[r.folder, default: TokenTotals()].add(t)
                byDay[r.time.isNaN ? nil : Int((r.time / 86400).rounded(.down)), default: TokenTotals()].add(t)
            }
        }
        report.byModel = Dictionary(uniqueKeysWithValues: byModel.map { (index.strings[Int($0.key)], $0.value) })
        report.byProject = Dictionary(uniqueKeysWithValues: byFolder.map { (index.strings[Int($0.key)], $0.value) })
        let dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.timeZone = TimeZone(identifier: "UTC")
        dayFormatter.dateFormat = "yyyy-MM-dd"
        report.byDay = Dictionary(uniqueKeysWithValues: byDay.map { day, t in
            (day.map { dayFormatter.string(from: Date(timeIntervalSince1970: Double($0) * 86400)) } ?? "unknown", t)
        })

        // A few new lines are cheaper to read again than to save with everything else.
        if worthSaving || bytes >= Self.worthSaving {
            // Logs that no longer exist leave the index.
            let present = Set(all.map { stableHash($0.path.utf8) })
            index.entries = index.entries.filter { present.contains($0.key) }
            if (try? index.save(to: indexURL)) != nil { try? FileManager.default.removeItem(at: oldURL) }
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

    /// New transcript bytes that make saving the index worth it.
    static let worthSaving: Int64 = 512 * 1024

    /// One index per log folder, named by a stable hash of its path; and the JSON one of versions
    /// up to 0.1.33.
    static func indexURLs(root: URL, logs: URL) -> (index: URL, old: URL) {
        let name = "usage-\(String(stableHash(logs.standardizedFileURL.path.utf8), radix: 16))"
        let cache = root.appendingPathComponent("cache", isDirectory: true)
        return (cache.appendingPathComponent(name + ".index"), cache.appendingPathComponent(name + ".json"))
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
