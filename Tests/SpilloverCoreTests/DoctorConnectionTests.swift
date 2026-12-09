import Foundation
import XCTest

@testable import SpilloverCore

/// Health checks use "connected" only for terminals and editors Spillover routes, and do not
/// grade an editor's extension while that editor is not connected.
final class DoctorConnectionTests: XCTestCase {
    private let package = """
        {"contributes":{"configuration":{"properties":{
          "claudeCode.claudeProcessWrapper":{"type":"string","scope":"machine"}}}}}
        """

    /// VS Code has been run and has the Claude extension, but is not connected.
    private func editorWithExtension(_ box: Sandbox) throws {
        _ = try box.write(".vscode/extensions/anthropic.claude-code-2.1.330-linux-x64/package.json", package)
        let settings = Editor.code.settingsFile(env: box.env)
        _ = try box.write(String(settings.path.dropFirst(box.home.path.count + 1)), "{}")
    }

    func testAnUnconnectedEditorsExtensionIsOnlyAFact() throws {
        let box = try Sandbox()
        try editorWithExtension(box)
        let checks = Doctor(env: box.env, keychain: nil).run()

        XCTAssertEqual(checks.first { $0.id == "editor.code" }?.status, .info)
        let ext = try XCTUnwrap(checks.first { $0.id == "extension" })
        XCTAssertEqual(ext.status, .info, "not a pass while VS Code is not connected")
        XCTAssertTrue(ext.detail.contains("once VS Code is connected"))
        XCTAssertNil(checks.first { $0.id == "extension-reopen" }, "moving panel chats does not apply yet")
    }

    func testAConnectedEditorsExtensionIsChecked() throws {
        let box = try Sandbox()
        try editorWithExtension(box)
        _ = try box.fakeExecutable(".spillover/bin/spillover-launch")
        XCTAssertTrue(Setup(env: box.env).connectEditor(.code, force: false).ok)
        let checks = Doctor(env: box.env, keychain: nil).run()

        XCTAssertEqual(checks.first { $0.id == "editor.code" }?.status, .ok)
        XCTAssertEqual(checks.first { $0.id == "extension" }?.status, .ok)
        XCTAssertNotNil(checks.first { $0.id == "extension-reopen" })
    }

    func testUnconnectedTerminalsPointAtTheTerminalCommand() throws {
        let box = try Sandbox()
        let shell = try XCTUnwrap(Doctor(env: box.env, keychain: nil).run().first { $0.id == "shell" })
        XCTAssertEqual(shell.detail, "Not connected. Run `spillover install --shell`.")
    }
}
