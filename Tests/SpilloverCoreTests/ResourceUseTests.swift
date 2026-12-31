import Foundation
import XCTest

@testable import SpilloverCore

/// The work a front end repeats every 30 seconds reads only what changed, and never shows or acts
/// on anything older for it.
final class ResourceUseTests: XCTestCase {
    private let limit = #"{"type":"assistant","timestamp":"2026-10-28T21:49:49.000Z","cwd":"/Users/example/Code/shop","entrypoint":"claude-vscode","error":"rate_limit","message":{"content":[]}}"#
    private let prompt = #"{"type":"user","timestamp":"2026-10-28T21:40:00.000Z","cwd":"/Users/example/Code/shop","message":{"content":"build the wallet"}}"#

    private func id(_ n: Int) -> String { String(format: "00000000-0000-4000-8000-%012d", n) }

    private func chat(_ box: Sandbox, _ n: Int, _ lines: [String]) throws -> URL {
        try box.write(".claude/projects/-p\(n % 3)/\(id(n)).jsonl", lines.joined(separator: "\n") + "\n")
    }

    private func append(_ line: String, to file: URL) throws {
        let h = try FileHandle(forWritingTo: file)
        try h.seekToEnd()
        try h.write(contentsOf: Data((line + "\n").utf8))
        try h.close()
    }

    /// A scan as a new process does it, and which transcripts it read.
    private func scan(_ box: Sandbox) -> (stopped: [String], read: Set<String>) {
        var read: Set<String> = []
        let stops = LimitStops(env: box.env) {
            read.insert($0.deletingPathExtension().lastPathComponent)
            return LimitStops.readTail(of: $0, bytes: 64 * 1024)
        }.scan(profiles: [.builtInDefault()])
        return (stops.map(\.conversationId), read)
    }

    private func quietFile(_ box: Sandbox) -> URL { box.home.appendingPathComponent(".spillover/cache/quiet-chats") }

    // MARK: Stopped chats

    func testUnchangedTranscriptsAreReadOnceAcrossProcesses() throws {
        let box = try Sandbox()
        for n in 0..<40 { _ = try chat(box, n, [prompt]) }
        XCTAssertEqual(scan(box).read.count, 40)
        let again = scan(box)
        XCTAssertEqual(again.read, [])
        XCTAssertEqual(again.stopped, [])
    }

    func testAChatThatStopsAfterwardsIsFoundOnTheNextScanAndStaysFound() throws {
        let box = try Sandbox()
        let files = try (0..<40).map { try chat(box, $0, [prompt]) }
        _ = scan(box)
        try append(limit, to: files[7])
        for _ in 0..<2 {
            let found = scan(box)
            XCTAssertEqual(found.stopped, [id(7)])
            XCTAssertEqual(found.read, [id(7)])
        }
        // Answered: it is no longer stopped, at once.
        try append(#"{"type":"user","timestamp":"2026-10-28T22:40:00.000Z","message":{"content":"go on"}}"#, to: files[7])
        XCTAssertEqual(scan(box).stopped, [])
    }

    func testATranscriptRewrittenWithTheSameSizeAndTimeIsReadAgain() throws {
        let box = try Sandbox()
        let files = try (0..<40).map { try chat(box, $0, [prompt + String(repeating: " ", count: 400)]) }
        _ = scan(box)
        let was = try FileManager.default.attributesOfItem(atPath: files[3].path)
        let size = try XCTUnwrap(was[.size] as? Int)
        try Data((limit + String(repeating: " ", count: size - limit.utf8.count - 1) + "\n").utf8).write(to: files[3])
        try FileManager.default.setAttributes([.modificationDate: try XCTUnwrap(was[.modificationDate])], ofItemAtPath: files[3].path)
        XCTAssertEqual(scan(box).stopped, [id(3)])
    }

    func testATranscriptThatCannotBeReadIsNotTakenForQuiet() throws {
        let box = try Sandbox()
        for n in 0..<40 { _ = try chat(box, n, n == 5 ? [prompt, limit] : [prompt]) }
        let stops = LimitStops(env: box.env) { _ in nil }.scan(profiles: [.builtInDefault()])
        XCTAssertEqual(stops, [])
        XCTAssertEqual(scan(box).stopped, [id(5)])
    }

    func testTheQuietChatsFileIsPrivateNamesNothingAndIsIgnoredWhenDamaged() throws {
        let box = try Sandbox()
        for n in 0..<40 { _ = try chat(box, n, [prompt]) }
        _ = scan(box)
        let file = quietFile(box)
        let good = try Data(contentsOf: file)
        XCTAssertEqual(SafeFS.permissions(of: file), 0o600)
        for text in ["0000-4000", "projects", "wallet", "example"] { XCTAssertNil(good.range(of: Data(text.utf8)), text) }

        var flipped = good
        flipped[flipped.count - 3] ^= 0xFF
        for bad in [flipped, good.dropLast(5), Data("x".utf8), Data()] {
            try Data(bad).write(to: file)
            XCTAssertEqual(scan(box).read.count, 40)
            XCTAssertEqual(try Data(contentsOf: file).count, good.count, "rebuilt")
            XCTAssertEqual(scan(box).read, [])
        }
        // One others could write is not believed.
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o666)], ofItemAtPath: file.path)
        XCTAssertEqual(scan(box).read.count, 40)
    }

    func testManyProcessesAtOnceAgree() throws {
        let box = try Sandbox()
        for n in 0..<60 { _ = try chat(box, n, n == 9 ? [prompt, limit] : [prompt]) }
        let env = box.env
        let lock = NSLock()
        nonisolated(unsafe) var results: [[String]] = []
        DispatchQueue.concurrentPerform(iterations: 12) { _ in
            let found = LimitStops(env: env).scan(profiles: [.builtInDefault()]).map(\.conversationId)
            lock.lock()
            results.append(found)
            lock.unlock()
        }
        XCTAssertEqual(results, Array(repeating: [id(9)], count: 12))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: quietFile(box).deletingLastPathComponent().path), ["quiet-chats"])
        XCTAssertEqual(scan(box).read, [id(9)])
    }

    // MARK: Routes

    func testRoutesAreReadOnceForManyFoldersAndAgainAfterAnyChange() throws {
        let box = try Sandbox()
        let work = try ProfileStore(env: box.env).create(displayName: "work")
        let home = try ProfileStore(env: box.env).create(displayName: "home")
        let shop = try box.mkdir("Code/shop"), wallet = try box.mkdir("Code/wallet")
        let store = RouteStore(env: box.env)
        try store.set(folder: shop.path, profileId: work.id, knownProfileIDs: [work.id, home.id])
        XCTAssertNotNil(store.read().table)
        let first = try XCTUnwrap(store.read().table)
        XCTAssertTrue(first.isSame(as: try XCTUnwrap(store.read().table)), "kept, not read again")

        // Another process assigns a folder: the kept store follows at once.
        let resolver = Resolver(env: box.env)
        func account(_ folder: URL) -> String? {
            if case .routed(let p, _) = resolver.resolve(cwd: folder.path, record: false) { return p.id }
            return nil
        }
        XCTAssertEqual(account(shop), work.id)
        XCTAssertNil(account(wallet))
        try RouteStore(env: box.env).set(folder: wallet.path, profileId: home.id, knownProfileIDs: [work.id, home.id])
        XCTAssertEqual(account(wallet), home.id)
        try RouteStore(env: box.env).set(folder: shop.path, profileId: home.id, knownProfileIDs: [work.id, home.id])
        XCTAssertEqual(account(shop), home.id)
        // And refuses at once when the file can no longer be trusted, or read.
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o666)], ofItemAtPath: box.env.paths.routesFile.path)
        guard case .refused = resolver.resolve(cwd: shop.path, record: false) else { return XCTFail("trusted a file others can write") }
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: box.env.paths.routesFile.path)
        try Data("{".utf8).write(to: box.env.paths.routesFile)
        guard case .refused = resolver.resolve(cwd: shop.path, record: false) else { return XCTFail("used routes that no longer load") }
    }

    // MARK: Usage

    private func usage(_ id: String, _ n: Int, _ day: String = "2099-01-01", cwd: String = "/Users/example/Code/shop") -> String {
        #"{"timestamp":"\#(day)T00:00:00.500Z","cwd":"\#(cwd)","message":{"id":"\#(id)","model":"m","content":"build the wallet","usage":{"input_tokens":\#(n)}}}"#
    }

    private func cache(_ box: Sandbox) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: box.home.appendingPathComponent(".spillover/cache"), includingPropertiesForKeys: nil)
    }

    func testTheUsageIndexGivesTheSameTotalsAsReadingEverything() throws {
        let box = try Sandbox()
        try box.write(".claude/projects/-p/a.jsonl", [usage("1", 1), usage("2", 2, "2099-01-02"), usage("2", 2), usage("old", 64, "2001-01-01")].joined(separator: "\n") + "\n")
        try box.write(".claude/projects/-p/a/subagents/b.jsonl", usage("1", 1) + "\n" + usage("3", 4, cwd: "/Users/example/Code/é") + "\n")
        let since = Date(timeIntervalSince1970: 1_700_000_000)
        let first = LocalUsageScanner(env: box.env).scan(profile: .builtInDefault(), since: since)
        XCTAssertEqual(first.total.input, 7)
        XCTAssertEqual(first.total.messages, 3)
        XCTAssertEqual(first.byDay.mapValues(\.input), ["2099-01-01": 5, "2099-01-02": 2])
        XCTAssertEqual(first.byModel.mapValues(\.input), ["m": 7])
        XCTAssertEqual(first.byProject["/Users/example/Code/é"]?.input, 4)
        XCTAssertEqual(LocalUsageScanner(env: box.env).scan(profile: .builtInDefault(), since: since), first)
        // Damaged: read again from the logs.
        let file = try XCTUnwrap(try cache(box).first)
        XCTAssertEqual(SafeFS.permissions(of: file), 0o600)
        let good = try Data(contentsOf: file)
        XCTAssertNil(good.range(of: Data("wallet".utf8)))
        var flipped = good
        flipped[good.count / 2] ^= 0xFF
        for bad in [flipped, good.dropLast(9), Data("{}".utf8), Data()] {
            try Data(bad).write(to: file)
            XCTAssertEqual(LocalUsageScanner(env: box.env).scan(profile: .builtInDefault(), since: since), first)
            XCTAssertEqual(try Data(contentsOf: file).count, good.count, "rebuilt")
        }
    }

    func testTheIndexOfOlderVersionsIsTakenOverWithoutReadingTheLogsAgain() throws {
        let box = try Sandbox()
        let log = try box.write(".claude/projects/-p/a.jsonl", usage("1", 1) + "\n")
        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: log.path)[.size] as? Int)
        let logs = URL(fileURLWithPath: box.env.paths.defaultClaudeDir.path).appendingPathComponent("projects", isDirectory: true)
        let (index, old) = LocalUsageScanner.indexURLs(root: box.env.paths.root, logs: logs)
        // 100 instead of the log's 1, so it shows which one was used.
        try box.write(
            ".spillover/cache/\(old.lastPathComponent)",
            #"{"version":1,"files":{"\#(log.path)":{"size":\#(size),"modified":1.5,"offset":\#(size),"records":[{"id":"1","ts":4070908800,"model":"m","cwd":"/x","i":100,"o":0,"cw":0,"cr":0}]}}}"#,
            mode: 0o600)
        let scanner = LocalUsageScanner(env: box.env)
        XCTAssertEqual(scanner.scan(profile: .builtInDefault(), since: Date(timeIntervalSince1970: 0)).total.input, 100)
        XCTAssertEqual(try cache(box).map(\.lastPathComponent), [index.lastPathComponent])
        try append(usage("1", 1) + "\n" + usage("2", 2), to: log)
        XCTAssertEqual(scanner.scan(profile: .builtInDefault(), since: Date(timeIntervalSince1970: 0)).total.input, 102)
    }

    func testLongLinesAreReadInPiecesWithoutLosingAny() throws {
        let box = try Sandbox()
        let big = #"{"type":"user","message":{"content":""# + String(repeating: "x", count: 3 << 20) + #""}}"#
        let log = try box.write("long.jsonl", (0..<4000).map { usage("a\($0)", 1) }.joined(separator: "\n") + "\n" + big + "\n" + usage("z", 5) + "\n" + #"{"half"#)
        let read = try XCTUnwrap(TranscriptUsageReader.read(log.path, from: 0))
        XCTAssertEqual(read.lines.count, 4001)
        XCTAssertEqual(read.lines.last?.input, 5)
        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: log.path)[.size] as? Int64)
        XCTAssertEqual(read.end, size - 6)
        XCTAssertEqual(try XCTUnwrap(TranscriptUsageReader.read(log.path, from: read.end)).lines, [])
    }

    func testTimestampsAreReadAsTheFormatterReadsThem() {
        let f = ISO8601DateFormatter()
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for s in ["2026-12-30T21:40:01Z", "2024-02-29T00:00:00.250Z", "1999-12-31T23:59:59.999Z", "2000-03-01T12:30:00Z", "2026-12-30T21:40:01+03:00", "2023-02-29T00:00:00Z", "soon"] {
            let expected = (precise.date(from: s) ?? f.date(from: s))?.timeIntervalSince1970
            let got = TranscriptUsageReader.seconds(s)
            XCTAssertEqual(got == nil, expected == nil, s)
            if let got, let expected { XCTAssertEqual(got, expected, accuracy: 0.0005, s) }
        }
    }

    /// Shorter, then longer than ever: the short one must not be forgotten in between.
    func testATranscriptThatShrinksAndGrowsAgainIsCountedRight() throws {
        let box = try Sandbox()
        let since = Date(timeIntervalSince1970: 0)
        let file = try chat(box, 1, (0..<20).map { usage("a\($0)", 100) })
        func total() -> Int { LocalUsageScanner(env: box.env).scan(profile: .builtInDefault(), since: since).total.input }
        XCTAssertEqual(total(), 2000)
        // In place, as a program that cuts it short does: the same file.
        let h = try FileHandle(forWritingTo: file)
        try h.truncate(atOffset: 0)
        try h.write(contentsOf: Data((usage("b0", 7) + "\n").utf8))
        try h.close()
        XCTAssertEqual(total(), 7)
        for n in 1..<40 { try append(usage("b\(n)", 7), to: file) }
        XCTAssertEqual(total(), 280)
    }

    func testAnIndexCutShortWhileItIsUsedDoesNoHarm() throws {
        let box = try Sandbox()
        let env = box.env
        let logs = box.home.appendingPathComponent(".claude/projects")
        _ = try chat(box, 1, (0..<2000).map { usage("a\($0)", 1) })
        _ = LocalUsageScanner(env: env).scan(profile: .builtInDefault(), since: Date(timeIntervalSince1970: 0))
        let (file, _) = LocalUsageScanner.indexURLs(root: env.paths.root, logs: logs)
        let index = try XCTUnwrap(UsageIndex.load(file))
        let h = try FileHandle(forWritingTo: file)
        try h.truncate(atOffset: 0)
        try h.close()
        var sum = 0
        for e in index.entries.values { index.forEachRecord(of: e) { sum += Int($0.input) } }
        XCTAssertEqual(sum, 2000)
    }

    /// A new link to an old transcript is as recent as the link.
    func testALinkCountsAsChangedWhenItOrItsTargetWas() throws {
        let box = try Sandbox()
        let target = try box.write("elsewhere/\(id(1)).jsonl", limit + "\n")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60 * 86400)], ofItemAtPath: target.path)
        _ = try chat(box, 2, [prompt])
        let link = box.home.appendingPathComponent(".claude/projects/-p2/\(id(1)).jsonl")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        func age() throws -> Double {
            let found = try XCTUnwrap(TranscriptFiles.main(in: box.home.appendingPathComponent(".claude/projects").path).first { $0.name == id(1) })
            return Date().timeIntervalSince1970 - Double(found.stamp.modified) / 1e9
        }
        XCTAssertLessThan(try age(), 3600)
        XCTAssertEqual(scan(box).stopped, [id(1)])
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 86400)], ofItemAtPath: target.path)
        XCTAssertLessThan(try age(), 0, "the target's date when that is later")
    }

}
