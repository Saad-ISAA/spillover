import Foundation
import XCTest

@testable import SpilloverCore

/// The chosen accounts of a limited folder survive everything around them: older versions, removed
/// accounts, waiting moves, subfolders. Temporary homes and stand-in accounts only.
final class AutoAccountsReviewTests: XCTestCase {
    private let chat = "1b671a64-40d5-491e-99b0-da01ff1f3341"
    private let auto = Profile.autoID

    private struct Home {
        let box: Sandbox
        let env: SBEnvironment
        let service: AppService
        let orgA: Profile, orgB: Profile, third: Profile
        let folder: String
    }

    private func setup(processEnv: [String: String] = ["PATH": "/usr/bin:/bin", "SPILLOVER_REAL_CLAUDE": "/usr/bin/true"]) throws -> Home {
        let box = try Sandbox(processEnv: processEnv)
        var env = box.env
        env.temporaryFolders = []
        let a = try account("Org A", organization: true, env), b = try account("Org B", organization: true, env)
        let c = try account("Third", organization: false, env)
        return Home(box: box, env: env, service: AppService(env: env), orgA: a, orgB: b, third: c, folder: try box.mkdir("bots").path)
    }

    private func account(_ name: String, organization: Bool, _ env: SBEnvironment) throws -> Profile {
        let p = try ProfileStore(env: env).create(displayName: name)
        let type = organization ? "claude_team" : "claude_max"
        try Data(#"{"oauthAccount":{"accountUuid":"u-\#(p.id)","organizationUuid":"o","organizationType":"\#(type)"}}"#.utf8)
            .write(to: ClaudeAccountState(env: env).stateFile(for: p))
        try Data("placeholder".utf8).write(to: CredentialFile.url(for: p, paths: env.paths))
        return p
    }

    private func set(_ h: Home, _ id: String, _ accounts: AutoAccountsChange = .keep, on folder: String? = nil) throws {
        try h.service.assign(folder: folder ?? h.folder, to: id, accounts: accounts)
    }

    private func choice(_ h: Home, _ folder: String? = nil) throws -> [String]? {
        try h.service.routes.route(on: folder ?? h.folder)?.autoAccounts
    }

    private func picked(_ h: Home) -> String? {
        if case .routed(let p, _) = Resolver(env: h.env).resolve(cwd: h.folder, record: false) { return p.id }
        return nil
    }

    private func transcript(_ p: Profile, _ h: Home) throws -> URL {
        URL(fileURLWithPath: try XCTUnwrap(p.configDir))
            .appendingPathComponent("projects/\(ConversationStore.projectKey(cwd: h.folder))/\(chat).jsonl")
    }

    private let idle = #"{"type":"assistant","message":{"stop_reason":"end_turn","content":[]}}"# + "\n"
    private let busy = #"{"type":"user","message":{"role":"user","content":"go on"}}"# + "\n"

    private func hold(_ p: Profile, _ h: Home, _ text: String) throws {
        let file = try transcript(p, h)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func move(_ h: Home, from: Profile, to: Profile, automatic: Bool, end: @escaping @Sendable () throws -> Bool = { true }) async throws -> ChatMover.Ending {
        let session = RunningSession(pid: 4242, executable: "/usr/bin/claude", cwd: h.folder, configDir: from.configDir, spilloverProfile: from.id, startedAt: nil, conversationId: chat)
        return try await ChatMover(env: h.env).perform(
            MoveRequest(session: session, conversationId: chat, cwd: h.folder, source: from, target: to), automatic: automatic,
            profiles: try h.service.allProfiles(), stillBehind: { true }, stopsWork: { false }, switching: {}, poll: 0.02, maxWait: 5,
            end: { _ in try end() })
    }

    private func launch(_ h: Home) -> LaunchDecision {
        LaunchPlanner(env: h.env, runner: FakeRunner()).plan(
            LaunchRequest(mode: .shellShim, cwd: h.folder, args: ["--resume", chat], environment: h.env.processEnv))
    }

    // MARK: 1. An older version

    /// What a version from before this feature leaves of routes.json: it reads the entries without
    /// their accounts and writes them all back.
    private func rewrittenByAnOlderVersion(_ h: Home) throws {
        struct OldRoute: Codable { var folder: String, profileId: String, createdAt: String }
        struct OldFile: Codable { var version: Int, routes: [OldRoute] }
        let old = try JSONDecoder().decode(OldFile.self, from: Data(h.box.read(h.env.paths.routesFile).utf8))
        XCTAssertEqual(old.version, 1, "an older launcher still starts chats")
        try h.box.write(".spillover/routes.json", String(decoding: try JSONEncoder().encode(old), as: UTF8.self), mode: 0o600)
    }

    func testAnOlderVersionCannotEraseTheChoice() throws {
        let h = try setup()
        try set(h, auto, .only([h.orgA.id]))
        try rewrittenByAnOlderVersion(h)
        XCTAssertEqual(try choice(h), [h.orgA.id])
        XCTAssertEqual(picked(h), h.orgA.id)
        // Nor while the folder is on one account.
        try set(h, h.third.id)
        try rewrittenByAnOlderVersion(h)
        try set(h, auto)
        XCTAssertEqual(try choice(h), [h.orgA.id])
    }

    /// The two files are written one after the other. Every state in between, and a lost or broken
    /// choices file, leaves the folder limited or refused, never wider.
    func testAWriteCutOffBetweenTheFilesNeverWidensTheFolder() throws {
        let h = try setup()
        let routes = h.env.paths.routesFile, choices = h.env.paths.chosenAccountsFile
        func read() throws -> [Data?] { [try? Data(contentsOf: routes), try? Data(contentsOf: choices)] }
        func put(_ data: Data?, _ url: URL) throws {
            if let data { try SafeFS.writeAtomic(data, to: url) } else { try? FileManager.default.removeItem(at: url) }
        }
        let steps: [(String, AutoAccountsChange)] = [
            (auto, .only([h.orgA.id])), (auto, .only([h.orgB.id])), (h.third.id, .keep), (auto, .all),
        ]
        for (id, change) in steps {
            let before = try read()
            try set(h, id, change)
            let after = try read()
            // Only one of the two was written.
            for (r, c) in [(before[0], after[1]), (after[0], before[1])] {
                try put(r, routes)
                try put(c, choices)
                let route = try h.service.routes.route(on: h.folder)
                XCTAssertFalse(route?.profileId == auto && route?.accounts == nil, "\(id) \(change)")
            }
            try put(after[0], routes)
            try put(after[1], choices)
        }
        // A broken file refuses, a lost one falls back on the copy.
        try set(h, auto, .only([h.orgA.id]))
        try h.box.write(".spillover/auto-accounts.json", "{ broken", mode: 0o600)
        guard case .refused(let refusal) = Resolver(env: h.env).resolve(cwd: h.folder, record: false) else { return XCTFail("used a broken file") }
        XCTAssertTrue(refusal.message.contains("auto-accounts.json"), refusal.message)
        XCTAssertThrowsError(try set(h, auto), "nor is it written over")
        try FileManager.default.removeItem(at: choices)
        XCTAssertEqual(try choice(h), [h.orgA.id], "routes.json has a copy")
    }

    func testStatusAndHealthSayWhenTheLauncherIgnoresTheChoice() throws {
        let h = try setup()
        func health() -> String? { Doctor(env: h.env, keychain: nil).run().first { $0.id == "launcher-outdated" }?.detail }
        try h.box.write(".spillover/bin/spillover-launch", "an older build", mode: 0o755)
        XCTAssertNil(health(), "no folder is limited")
        try set(h, auto, .only([h.orgA.id]))
        XCTAssertEqual(health()?.contains("spillover install"), true)
        XCTAssertEqual(health(), ShellShim(env: h.env).outdatedLauncherNote())
        try h.box.write(".spillover/bin/spillover-launch", "a build with auto-accounts.json in it", mode: 0o755)
        XCTAssertNil(health())
    }

    // MARK: 2. A chat the person moved

    func testAChatThePersonMovedStaysWhereTheyMovedIt() async throws {
        let h = try setup()
        try set(h, auto, .only([h.orgB.id]))
        try hold(h.orgA, h, idle)
        // Written a moment ago, and once more as the process ends.
        let source = try transcript(h.orgA, h), last = idle
        _ = try await move(h, from: h.orgA, to: h.orgB, automatic: false) {
            let out = try FileHandle(forWritingTo: source)
            defer { try? out.close() }
            try out.seekToEnd()
            try out.write(contentsOf: Data(last.utf8))
            return true
        }
        guard case .exec(let plan, _) = launch(h) else { return XCTFail("refused: \(launch(h))") }
        XCTAssertEqual(plan.environment[ProfileEnvironment.profileKey], h.orgB.id)
        XCTAssertEqual(try Data(contentsOf: transcript(h.orgB, h)), try Data(contentsOf: source), "with its last lines")
        // Hours later too: what the move wrote for the launcher has expired by then.
        try? FileManager.default.removeItem(at: h.env.paths.root.appendingPathComponent("moved-chats.json"))
        guard case .exec(let later, _) = launch(h) else { return XCTFail("refused later: \(launch(h))") }
        XCTAssertEqual(later.environment[ProfileEnvironment.profileKey], h.orgB.id)
    }

    // MARK: 3. A waiting move

    func testAWaitingMoveChecksTheChoiceBeforeItCopies() async throws {
        for automatic in [true, false] {
            let h = try setup()
            try set(h, auto, .only([h.orgA.id]))
            try hold(h.third, h, busy)
            let text = idle, file = try transcript(h.third, h)
            async let ending = move(h, from: h.third, to: h.orgA, automatic: automatic)
            try await Task.sleep(nanoseconds: 100_000_000)
            try set(h, auto, .only([h.orgB.id]))
            try Data(text.utf8).write(to: file)
            do {
                let how = try await ending
                XCTAssertTrue(automatic, "a move the person asked for says why it stopped")
                XCTAssertEqual(how, .dropped)
            } catch {
                XCTAssertFalse(automatic)
                XCTAssertTrue(error.localizedDescription.contains("chosen accounts"), "\(error)")
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: try transcript(h.orgA, h).path), "nothing was copied")
            XCTAssertFalse(MoveConsents(env: h.env).allows(chat, on: h.orgA.id))
        }
    }

    // MARK: 4. Below a limited folder

    func testPlainAutoBelowALimitedFolderKeepsItsLimit() throws {
        let h = try setup()
        let sub = try h.box.mkdir("bots/sub").path
        try set(h, auto, .only([h.orgA.id]))
        try set(h, auto, on: sub)
        XCTAssertEqual(try choice(h, sub), [h.orgA.id])
        // Also from one account to Auto; and all is the way to widen it, which then stays.
        try set(h, auto, .all, on: sub)
        XCTAssertNil(try choice(h, sub))
        try set(h, auto, on: sub)
        XCTAssertNil(try choice(h, sub), "it had every account already")
        try set(h, h.third.id, on: sub)
        try set(h, auto, on: sub)
        XCTAssertEqual(try choice(h, sub), [h.orgA.id])
    }

    // MARK: 5. and 8. Removed accounts

    func testRemovingTheFoldersAccountKeepsItsChoice() throws {
        let h = try setup()
        try set(h, auto, .only([h.orgA.id]))
        try set(h, h.third.id)
        try h.service.removeProfile(id: h.third.id, unassign: true, deleteDirectory: false)
        try set(h, auto)
        XCTAssertEqual(try choice(h), [h.orgA.id])
    }

    func testANewAccountDoesNotTakeARemovedOnesPlace() throws {
        let h = try setup()
        try set(h, auto, .only([h.orgA.id, h.orgB.id]))
        try h.service.removeProfile(id: h.orgB.id, unassign: false, deleteDirectory: true)
        let again = try account("Org B", organization: true, h.env)
        let limit = try XCTUnwrap(Resolver(env: h.env).autoAccounts(cwd: h.folder))
        XCTAssertEqual(limit.usable.map(\.id), [h.orgA.id])
        XCTAssertFalse(limit.accounts.contains { $0.id == again.id })
    }

    // MARK: 7. An account named All

    func testAnAccountNamedAllDoesNotTakeTheWord() throws {
        let h = try setup()
        XCTAssertNotEqual(try h.service.profiles.create(displayName: "All").id, "all")
    }

    func testAnOlderAccountWithTheIdAllIsNotEveryAccount() throws {
        let h = try setup()
        try h.box.write(
            ".spillover/profiles.json",
            h.box.read(h.env.paths.profilesFile).replacingOccurrences(of: "\"id\" : \"third\"", with: "\"id\" : \"all\""), mode: 0o600)
        XCTAssertTrue(try h.service.allProfiles().contains { $0.id == "all" })
        let commands = FrontEndCommands(service: h.service)
        XCTAssertThrowsError(try commands.routeSet([h.folder, auto, "--accounts", "all"])) {
            XCTAssertTrue($0.localizedDescription.contains("--accounts all,"), $0.localizedDescription)
        }
        XCTAssertEqual(try commands.routeSet([h.folder, auto, "--accounts", "all,"]).accounts, .only(["all"]))
        XCTAssertEqual(try commands.routeSet([h.folder, auto, "--accounts", "*"]).accounts, .all)
        XCTAssertEqual(AutoAccounts.list(["all"]), "'all',", "as a message gives it")
    }

    // MARK: 6. Slips in the command

    func testASlipInRouteSetIsRefused() throws {
        let h = try setup()
        let commands = FrontEndCommands(service: h.service)
        for (words, says) in [
            (["--accounts"], "needs account ids"), (["--accounts", "--json"], "needs account ids"), (["org-a"], "Did not expect: org-a"),
            (["--accounts", "org-a,", "org-b"], "Did not expect: org-b"), (["--account", "org-a"], "no option --account"),
            (["--account=org-a"], "no option --account=org-a"),
        ] {
            XCTAssertThrowsError(try commands.routeSet([h.folder, auto] + words), "\(words)") {
                XCTAssertTrue($0.localizedDescription.contains(says), "\(words): \($0.localizedDescription)")
            }
        }
        // An empty value is a choice of none, which the store refuses.
        XCTAssertThrowsError(try set(h, auto, commands.routeSet([h.folder, auto, "--accounts="]).accounts))
        XCTAssertNil(try h.service.routes.route(on: h.folder))
    }

    // MARK: What a folder starts from

    /// The rule both pickers tick their accounts by, also for a folder in no list.
    func testAPickerStartsFromWhatPlainAutoWouldGive() throws {
        let h = try setup()
        let commands = FrontEndCommands(service: h.service)
        let sub = try h.box.mkdir("bots/sub").path
        XCTAssertNil(commands.which(folder: h.folder).autoChoice)
        try set(h, auto, .only([h.orgA.id]))
        try h.service.unassign(folder: h.folder)
        XCTAssertFalse(commands.state().folders.contains { $0.path == h.folder }, "no longer listed")
        let kept = try XCTUnwrap(commands.which(folder: h.folder).autoChoice)
        XCTAssertEqual(kept.accounts, [h.orgA.id])
        XCTAssertEqual(kept.note, "These are the accounts chosen for this folder earlier.")
        XCTAssertNil(commands.which(folder: sub).autoChoice, "the folder above is not on Auto")

        try set(h, auto)
        for account in [nil, h.third.id] {
            if let account { try set(h, account, on: sub) }
            let inherited = try XCTUnwrap(commands.which(folder: sub).autoChoice)
            XCTAssertEqual(inherited.accounts, [h.orgA.id])
            XCTAssertEqual(inherited.note, "These are the accounts chosen for \(h.folder).")
            let given = try h.service.assign(folder: sub, to: auto)
            XCTAssertEqual(given.accounts, inherited.accounts)
            try set(h, auto, .all, on: sub)
        }
        // Given every account itself, it starts from every account.
        XCTAssertNil(commands.which(folder: sub).autoChoice)
    }

    func testAChangeNamesTheFoldersBelowWithACopyOfTheEarlierAccounts() throws {
        let h = try setup()
        let sub = try h.box.mkdir("bots/sub").path, other = try h.box.mkdir("bots/other").path, beside = try h.box.mkdir("bots-2").path
        try set(h, auto, .only([h.orgA.id]))
        XCTAssertNil(try h.service.routes.autoChoice(for: h.folder)?.copiesNote)
        try set(h, auto, on: sub)
        try set(h, auto, .only([h.orgB.id]), on: other)
        try set(h, auto, .only([h.orgA.id]), on: beside)
        XCTAssertEqual(
            try h.service.routes.autoChoice(for: h.folder)?.copiesNote,
            "Folders below it that keep their own copy of the earlier accounts: \(sub).")
        try set(h, auto, .only([h.orgB.id]))
        XCTAssertEqual(try choice(h, sub), [h.orgA.id], "not changed")
    }

    func testRouteListAndWhichSayThatAChoiceIsKept() throws {
        let h = try setup()
        let commands = FrontEndCommands(service: h.service)
        try set(h, auto, .only([h.orgA.id]))
        XCTAssertEqual(try commands.waitingChoices(), [], "in use")
        let says = ["\(h.folder) keeps the accounts chosen for Auto, for when it is on Auto again: \(h.orgA.id)."]
        try set(h, h.third.id)
        XCTAssertEqual(try commands.waitingChoices(), says)
        try h.service.unassign(folder: h.folder)
        XCTAssertEqual(try commands.waitingChoices(), says)
        XCTAssertEqual(try commands.waitingChoices(on: h.folder), says)
        XCTAssertEqual(try commands.waitingChoices(on: h.box.mkdir("else").path), [])
        // And auto later says whose accounts these are and how to have every one.
        let start = try XCTUnwrap(h.service.routes.autoChoice(for: h.folder))
        XCTAssertEqual(
            FrontEndCommands.taken(start, on: h.folder),
            "These are the accounts chosen for this folder earlier. For every account: spillover route set \"\(h.folder)\" auto --accounts all")
    }

    // MARK: The last copy of a move

    func testAFailedLastCopyIsTriedAgain() async throws {
        let h = try setup()
        try set(h, auto, .only([h.orgB.id]))
        try hold(h.orgA, h, idle)
        let source = try transcript(h.orgA, h), target = try transcript(h.orgB, h), text = idle + idle
        let folder = target.deletingLastPathComponent().path
        let written = Date().addingTimeInterval(-10)
        try FileManager.default.setAttributes([.modificationDate: written.addingTimeInterval(-10)], ofItemAtPath: source.path)
        _ = try await move(h, from: h.orgA, to: h.orgB, automatic: false) {
            try Data(text.utf8).write(to: source)
            try FileManager.default.setAttributes([.modificationDate: written], ofItemAtPath: source.path)
            // Nothing new can be written there, as on a full disk.
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
            return true
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), idle, "the last copy failed")
        guard case .exec(let plan, _) = launch(h) else { return XCTFail("refused: \(launch(h))") }
        XCTAssertEqual(plan.environment[ProfileEnvironment.profileKey], h.orgB.id)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), text)
    }

    func testATargetThatWentOnFromTheSourceIsNotReplaced() async throws {
        let h = try setup()
        try hold(h.orgA, h, idle)
        let source = try transcript(h.orgA, h), target = try transcript(h.orgB, h)
        let last = idle + idle, further = last + busy
        _ = try await move(h, from: h.orgA, to: h.orgB, automatic: false) {
            // The chat is already started again on the new account when the move finishes.
            try Data(last.utf8).write(to: source)
            try Data(further.utf8).write(to: target)
            return true
        }
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), further)
        // Also when the source looks newer.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: source.path)
        try ConversationStore(env: h.env).ensure(id: chat, cwd: h.folder, target: h.orgB, among: h.service.allProfiles())
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), further)
    }
}
