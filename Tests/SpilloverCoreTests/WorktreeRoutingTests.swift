import Foundation
import XCTest

@testable import SpilloverCore

/// A folder in a git worktree with no route of its own follows its main repository's route.
/// Layouts are faked with plain files in a temporary HOME; git never runs.
final class WorktreeRoutingTests: XCTestCase {
    private struct Layout {
        let box: Sandbox
        let service: AppService
        let main: URL
        let worktree: URL
        let work: Profile
    }

    /// `<home>/repos/app` (main repository) and `<home>/orca/workspaces/app/wt` (its worktree).
    private func layout(relativeGitdir: Bool = false) throws -> Layout {
        let box = try Sandbox()
        let service = AppService(env: box.env)
        let work = try service.profiles.create(displayName: "Work")
        let main = try box.mkdir("repos/app")
        _ = try box.mkdir("repos/app/.git/worktrees/wt")
        _ = try box.write("repos/app/.git/worktrees/wt/commondir", "../..\n")
        let worktree = try box.mkdir("orca/workspaces/app/wt")
        let gitdir = relativeGitdir ? "../../../../repos/app/.git/worktrees/wt" : main.path + "/.git/worktrees/wt"
        _ = try box.write("orca/workspaces/app/wt/.git", "gitdir: \(gitdir)\n")
        _ = try box.write("repos/app/.git/worktrees/wt/gitdir", worktree.path + "/.git\n")
        try service.assign(folder: main.path, to: work.id)
        return Layout(box: box, service: service, main: main, worktree: worktree, work: work)
    }

    private func profileId(_ box: Sandbox, _ cwd: String) -> String? {
        guard case .routed(let p, _) = Resolver(env: box.env).resolve(cwd: cwd, record: false) else { return nil }
        return p.id
    }

    func testWorktreeWithoutRouteFollowsMainRepository() throws {
        let l = try layout()
        XCTAssertEqual(profileId(l.box, l.worktree.path), l.work.id)
        let explained = Resolver(env: l.box.env).explain(cwd: l.worktree.path, record: false)
        guard case .routed(_, let route) = explained.resolution else { return XCTFail("expected routed") }
        XCTAssertEqual(route.folder, l.main.path)
        XCTAssertTrue(explained.viaMainRepository)
        let row = FrontEndCommands(service: l.service).which(folder: l.worktree.path)
        XCTAssertTrue(row.resolution.viaMainRepository)
        XCTAssertEqual(row.resolution.via, l.main.path)
    }

    func testSubfolderOfWorktreeFollowsIt() throws {
        let l = try layout()
        let sub = try l.box.mkdir("orca/workspaces/app/wt/src/deep")
        XCTAssertEqual(profileId(l.box, sub.path), l.work.id)
    }

    func testWorktreesOwnRouteWins() throws {
        let l = try layout()
        let other = try l.service.profiles.create(displayName: "Other")
        try l.service.assign(folder: l.worktree.path, to: other.id)
        XCTAssertEqual(profileId(l.box, l.worktree.path + "/src"), other.id)
        XCTAssertFalse(Resolver(env: l.box.env).explain(cwd: l.worktree.path, record: false).viaMainRepository)
        XCTAssertFalse(FrontEndCommands(service: l.service).which(folder: l.worktree.path).resolution.viaMainRepository)
    }

    func testRouteInsideWorktreeWins() throws {
        let l = try layout()
        let other = try l.service.profiles.create(displayName: "Other")
        let sub = try l.box.mkdir("orca/workspaces/app/wt/docs")
        try l.service.assign(folder: sub.path, to: other.id)
        XCTAssertEqual(profileId(l.box, sub.path), other.id)
        XCTAssertEqual(profileId(l.box, l.worktree.path), l.work.id)
    }

    func testRouteAboveWorktreeGivesWayToMainRepository() throws {
        let l = try layout()
        let other = try l.service.profiles.create(displayName: "Other")
        try l.service.assign(folder: l.box.home.path + "/orca", to: other.id)
        XCTAssertEqual(profileId(l.box, l.worktree.path), l.work.id)
    }

    func testRouteAboveWorktreeStillAppliesWhenMainRepositoryHasNone() throws {
        let l = try layout()
        let other = try l.service.profiles.create(displayName: "Other")
        try l.service.unassign(folder: l.main.path)
        try l.service.assign(folder: l.box.home.path + "/orca", to: other.id)
        XCTAssertEqual(profileId(l.box, l.worktree.path), other.id)
    }

    func testRelativeGitdirWorks() throws {
        let l = try layout(relativeGitdir: true)
        XCTAssertEqual(profileId(l.box, l.worktree.path), l.work.id)
    }

    func testGarbledGitFileFallsThrough() throws {
        let l = try layout()
        for text in ["", "nonsense\n", "gitdir:\n", "gitdir: /definitely/missing/.git/worktrees/wt\n"] {
            _ = try l.box.write("orca/workspaces/app/wt/.git", text)
            XCTAssertNil(profileId(l.box, l.worktree.path), "for \(text.debugDescription)")
        }
    }

    func testGarbledCommondirFallsThrough() throws {
        let l = try layout()
        _ = try l.box.write("repos/app/.git/worktrees/wt/commondir", "../../../elsewhere\n")
        XCTAssertNil(profileId(l.box, l.worktree.path))
    }

    func testSubmoduleIsNotAWorktree() throws {
        let l = try layout()
        _ = try l.box.mkdir("repos/app/.git/modules/lib")
        _ = try l.box.write("repos/app/.git/modules/lib/commondir", "../..\n")
        let lib = try l.box.mkdir("orca/lib")
        _ = try l.box.write("orca/lib/.git", "gitdir: \(l.main.path)/.git/modules/lib\n")
        _ = try l.box.write("repos/app/.git/modules/lib/gitdir", lib.path + "/.git\n")
        XCTAssertNil(profileId(l.box, lib.path))
    }

    func testWorktreeGitdirNotPointingBackFallsThrough() throws {
        let l = try layout()
        // A copy of the worktree's .git file elsewhere: git's record names the real worktree.
        let copy = try l.box.mkdir("elsewhere")
        _ = try l.box.write("elsewhere/.git", "gitdir: \(l.main.path)/.git/worktrees/wt\n")
        XCTAssertNil(profileId(l.box, copy.path))
        // And with git's record missing, the worktree itself falls through.
        try FileManager.default.removeItem(at: l.main.appendingPathComponent(".git/worktrees/wt/gitdir"))
        XCTAssertNil(profileId(l.box, l.worktree.path))
    }

    func testRecordThroughSymlinkedParentStillMatches() throws {
        // `git worktree add <link>/wt` records the path through the link (as /tmp on macOS does).
        let l = try layout()
        let link = l.box.home.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(
            at: link, withDestinationURL: l.box.home.appendingPathComponent("orca/workspaces"))
        _ = try l.box.write("repos/app/.git/worktrees/wt/gitdir", link.path + "/app/wt/.git\n")
        XCTAssertEqual(profileId(l.box, l.worktree.path), l.work.id)
        XCTAssertEqual(profileId(l.box, link.path + "/app/wt/src"), l.work.id)
    }

    func testRecordInOtherCaseMatchesOnCaseInsensitiveDisk() throws {
        // The sandbox treats paths as case-insensitive (as APFS does by default).
        let l = try layout()
        _ = try l.box.write("repos/app/.git/worktrees/wt/gitdir", l.worktree.path.uppercased() + "/.GIT\n")
        XCTAssertEqual(profileId(l.box, l.worktree.path), l.work.id)
    }

    func testCatchAllRouteDoesNotCountAsMainRepositorys() throws {
        let l = try layout()
        let catchAll = try l.service.profiles.create(displayName: "Catch-all")
        let orca = try l.service.profiles.create(displayName: "Orca")
        try l.service.unassign(folder: l.main.path)
        try RouteStore(env: l.box.env).set(
            folder: "/", profileId: catchAll.id, knownProfileIDs: [catchAll.id, orca.id, l.work.id])
        try l.service.assign(folder: l.box.home.path + "/orca", to: orca.id)
        XCTAssertEqual(profileId(l.box, l.worktree.path), orca.id)
        XCTAssertFalse(Resolver(env: l.box.env).explain(cwd: l.worktree.path, record: false).viaMainRepository)
        // The main repository itself still gets the catch-all.
        XCTAssertEqual(profileId(l.box, l.main.path), catchAll.id)
    }

    /// ~ -> Personal, ~/work/acme -> Acme, repository ~/oss/foo with its worktree in
    /// ~/work/acme/foo-wt: the route on ~ covers the worktree too, so it is not the repository's,
    /// and the worktree keeps the nearer ~/work/acme.
    func testHomeRouteDoesNotCountAsMainRepositorys() throws {
        let box = try Sandbox()
        let service = AppService(env: box.env)
        let personal = try service.profiles.create(displayName: "Personal")
        let acme = try service.profiles.create(displayName: "Acme")
        let main = try box.mkdir("oss/foo")
        _ = try box.mkdir("oss/foo/.git/worktrees/foo-wt")
        _ = try box.write("oss/foo/.git/worktrees/foo-wt/commondir", "../..\n")
        let worktree = try box.mkdir("work/acme/foo-wt")
        _ = try box.write("work/acme/foo-wt/.git", "gitdir: \(main.path)/.git/worktrees/foo-wt\n")
        _ = try box.write("oss/foo/.git/worktrees/foo-wt/gitdir", worktree.path + "/.git\n")
        try service.assign(folder: box.home.path, to: personal.id)
        try service.assign(folder: box.home.path + "/work/acme", to: acme.id)
        XCTAssertEqual(profileId(box, worktree.path), acme.id)
        XCTAssertFalse(Resolver(env: box.env).explain(cwd: worktree.path, record: false).viaMainRepository)
        XCTAssertEqual(profileId(box, main.path), personal.id)
        // A route of the repository's own still wins over the nearer one.
        let foo = try service.profiles.create(displayName: "Foo")
        try service.assign(folder: main.path, to: foo.id)
        XCTAssertEqual(profileId(box, worktree.path), foo.id)
    }

    func testBareRepositoryNamedDotGitFollowsItsParent() throws {
        // `git init --bare /srv/p/.git`: deliberately treated like a normal repository at /srv/p.
        let box = try Sandbox()
        let service = AppService(env: box.env)
        let work = try service.profiles.create(displayName: "Work")
        let srv = try box.mkdir("srv/p")
        _ = try box.mkdir("srv/p/.git/worktrees/wt")
        _ = try box.write("srv/p/.git/worktrees/wt/commondir", "../..\n")
        let wt = try box.mkdir("wt")
        _ = try box.write("wt/.git", "gitdir: \(srv.path)/.git/worktrees/wt\n")
        _ = try box.write("srv/p/.git/worktrees/wt/gitdir", wt.path + "/.git\n")
        try service.assign(folder: srv.path, to: work.id)
        XCTAssertEqual(profileId(box, wt.path), work.id)
    }

    func testGitSymlinkedToARealWorktreeFallsThrough() throws {
        let l = try layout()
        let other = try l.box.mkdir("borrower")
        try FileManager.default.createSymbolicLink(
            at: other.appendingPathComponent(".git"), withDestinationURL: l.worktree.appendingPathComponent(".git"))
        XCTAssertNil(profileId(l.box, other.path))
        XCTAssertEqual(profileId(l.box, l.worktree.path), l.work.id)
    }

    func testGitFifoDoesNotBlock() throws {
        let box = try Sandbox()
        let folder = try box.mkdir("odd")
        XCTAssertEqual(mkfifo(folder.path + "/.git", 0o600), 0)
        XCTAssertEqual(WorktreeRule.diskProbe(folder.path + "/.git"), .file(nil))
        XCTAssertNil(WorktreeRule.find(from: folder.path))
    }

    func testOversizedGitFileIsNotRead() throws {
        let box = try Sandbox()
        _ = try box.write("big/.git", "gitdir: " + String(repeating: "a", count: 5000))
        XCTAssertEqual(WorktreeRule.diskProbe(box.home.path + "/big/.git"), .file(nil))
    }

    func testMissingMainRepositoryFallsThrough() throws {
        let l = try layout()
        try FileManager.default.removeItem(at: l.main)
        XCTAssertNil(profileId(l.box, l.worktree.path))
    }

    func testBareRepositoryFallsThrough() throws {
        let box = try Sandbox()
        let service = AppService(env: box.env)
        let work = try service.profiles.create(displayName: "Work")
        let bare = try box.mkdir("repos/app.git")
        _ = try box.mkdir("repos/app.git/worktrees/wt")
        _ = try box.write("repos/app.git/worktrees/wt/commondir", "../..\n")
        let wt = try box.mkdir("wt")
        _ = try box.write("wt/.git", "gitdir: \(bare.path)/worktrees/wt\n")
        _ = try box.write("repos/app.git/worktrees/wt/gitdir", wt.path + "/.git\n")
        try service.assign(folder: box.home.path + "/repos", to: work.id)
        XCTAssertNil(profileId(box, wt.path))
    }

    func testNormalCheckoutStopsTheSearch() {
        // A `.git` folder below an outer worktree's `.git` file: the inner checkout is its own repository.
        let probe: (String) -> WorktreeRule.Entry = { path in
            switch path {
            case "/w/inner/.git": return .directory
            case "/w/.git": return .file("gitdir: /m/.git/worktrees/w\n")
            case "/m/.git/worktrees/w/commondir": return .file("../..\n")
            case "/m/.git/worktrees/w/gitdir": return .file("/w/.git\n")
            case "/m/.git": return .directory
            default: return .missing
            }
        }
        XCTAssertNil(WorktreeRule.find(from: "/w/inner/src", probe: probe))
        XCTAssertEqual(
            WorktreeRule.find(from: "/w/src", probe: probe),
            WorktreeRule.Found(worktreeRoot: "/w", mainRepository: "/m", recordedGitFile: "/w/.git"))
    }
}
