import Foundation
import XCTest

@testable import SpilloverCore

final class EditorHistoryTests: XCTestCase {
    private let key = "-Users-example-Code-shop"

    private func line(_ n: Int, entrypoint: String = "claude-vscode") -> String {
        #"{"type":"user","timestamp":"2026-11-02T0\#(n % 10):00:00.000Z","entrypoint":"\#(entrypoint)","message":{"content":"step \#(n)"}}"#
    }

    private func write(_ lines: [String], to url: URL, modified: Date) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }

    func testAReloadedPanelGetsTheNewestHistory() throws {
        let box = try Sandbox()
        let store = ProfileStore(env: box.env)
        let office = try store.create(displayName: "office")
        let profiles = try store.all()
        let editorCopy = { (id: String) in box.home.appendingPathComponent(".claude/projects/\(self.key)/\(id).jsonl") }
        let officeCopy = { (id: String) in URL(fileURLWithPath: office.configDir!).appendingPathComponent("projects/\(self.key)/\(id).jsonl") }
        let now = Date()

        // The backend chat: the editor's copy stopped three days ago, the chat went on on Office.
        let backend = "ff361172-15e5-45e7-ba32-27e8c048dc6c"
        try write((1...3).map { line($0) }, to: editorCopy(backend), modified: now.addingTimeInterval(-3 * 86400))
        try write((1...9).map { line($0) }, to: officeCopy(backend), modified: now.addingTimeInterval(-60))
        // The portals chat: the editor only has an empty file.
        let portals = "ee9051c4-1111-4222-8333-944455556666"
        try write([], to: editorCopy(portals), modified: now.addingTimeInterval(-86400))
        try write((1...4).map { line($0) }, to: officeCopy(portals), modified: now.addingTimeInterval(-120))
        // An agent run (not a chat in a panel), and a chat running on the normal login.
        let agent = "1b671a64-40d5-491e-99b0-da01ff1f3341"
        try write([line(1, entrypoint: "sdk-py")], to: officeCopy(agent), modified: now)
        let skipped = "2c782b75-51e6-4f02-a112-eb12ff2f4452"
        try write([line(1)], to: officeCopy(skipped), modified: now)
        // A chat whose newest copy is the editor's own.
        let current = "3d893c86-62f7-4013-b223-fc23003f5563"
        try write([line(1)], to: officeCopy(current), modified: now.addingTimeInterval(-600))
        try write([line(1), line(2)], to: editorCopy(current), modified: now)

        let synced = EditorHistory(env: box.env).sync(profiles: profiles, skipping: [skipped], within: 8 * 86400, now: now)
        XCTAssertEqual(Set(synced), [backend, portals])
        XCTAssertEqual(box.read(editorCopy(backend)), box.read(officeCopy(backend)))
        XCTAssertEqual(box.read(editorCopy(portals)), box.read(officeCopy(portals)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: editorCopy(agent).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: editorCopy(skipped).path))
        XCTAssertEqual(box.read(editorCopy(current)).split(separator: "\n").count, 2)

        // Nothing new: nothing copied again.
        XCTAssertEqual(EditorHistory(env: box.env).sync(profiles: profiles, skipping: [skipped], within: 8 * 86400, now: now), [])
    }

    func testOnlyRecentlyChangedChatsAreLookedAt() throws {
        let box = try Sandbox()
        let store = ProfileStore(env: box.env)
        let office = try store.create(displayName: "office")
        let id = "ff361172-15e5-45e7-ba32-27e8c048dc6c"
        let officeCopy = URL(fileURLWithPath: office.configDir!).appendingPathComponent("projects/\(key)/\(id).jsonl")
        try write([line(1)], to: officeCopy, modified: Date().addingTimeInterval(-3600))
        XCTAssertEqual(EditorHistory(env: box.env).sync(profiles: try store.all(), within: 15 * 60), [])
        XCTAssertEqual(EditorHistory(env: box.env).sync(profiles: try store.all(), within: 2 * 3600), [id])
    }
}
