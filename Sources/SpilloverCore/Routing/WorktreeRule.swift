import Foundation

/// A folder inside a git worktree follows its main repository's route, so a worktree made
/// elsewhere (`~/orca/workspaces/<repo>/<wt>`) uses the account its repository uses.
///
/// The rule reads `.git` files only; it never runs git, so a launch stays fast. Anything it
/// does not recognise (a normal checkout, a bare repository, a submodule, a garbled or
/// dangling `.git` file) gives no answer, and routing carries on as before.
///
/// A bare repository is told apart by its folder's name: only a common git folder named `.git`
/// counts, and its parent is the main repository. A bare repository that is itself named `.git`
/// (`git init --bare /srv/p/.git`) therefore counts too, and its worktrees follow `/srv/p`;
/// that is deliberate, as `/srv/p` is where such a repository's work is routed.
public enum WorktreeRule {
    /// What sits at a path: nothing, a folder, or a file with its text (nil if unreadable).
    public enum Entry: Equatable, Sendable {
        case missing
        case directory
        case file(String?)
    }

    public struct Found: Equatable, Sendable {
        /// The worktree's top folder (where its `.git` file is).
        public let worktreeRoot: String
        /// The main repository's folder (the parent of the common `.git` folder).
        public let mainRepository: String
        /// Where git's own record (`<gitdir>/gitdir`) says this worktree's `.git` is, as written
        /// there (only cleaned up lexically). The caller must check it names `worktreeRoot/.git`
        /// once both are normalised (symlinks resolved, case folded where the disk ignores
        /// case), so a `.git` file copied or planted elsewhere does not borrow another
        /// repository's account.
        public let recordedGitFile: String
    }

    /// `path` is an absolute, normalised folder. `probe` says what is at a path.
    public static func find(from path: String, probe: (String) -> Entry) -> Found? {
        guard path.hasPrefix("/") else { return nil }
        var folder = path
        while true {
            switch probe(join(folder, ".git")) {
            case .directory:
                return nil  // a normal checkout (or the main repository itself)
            case .file(let text):
                guard let text else { return nil }
                return worktree(root: folder, gitFile: text, probe: probe)
            case .missing:
                if folder == "/" { return nil }
                folder = parent(folder)
            }
        }
    }

    /// Reads the files from disk.
    public static func find(from path: String) -> Found? {
        find(from: path, probe: diskProbe)
    }

    /// Never blocks: only a regular file (after following links) is read, opened without
    /// waiting, and at most 4 KiB of it; a FIFO, device or larger file reads as unreadable.
    public static func diskProbe(_ path: String) -> Entry {
        var info = stat()
        guard stat(path, &info) == 0 else { return .missing }
        let type = info.st_mode & S_IFMT
        if type == S_IFDIR { return .directory }
        guard type == S_IFREG, info.st_size <= limit else { return .file(nil) }

        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return .file(nil) }
        defer { close(fd) }
        var opened = stat()
        guard fstat(fd, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG else { return .file(nil) }
        var buffer = [UInt8](repeating: 0, count: limit + 1)
        var count = 0
        while count <= limit {
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress! + count, limit + 1 - count) }
            if n < 0 { return .file(nil) }
            if n == 0 { break }
            count += n
        }
        guard count <= limit else { return .file(nil) }
        return .file(String(bytes: buffer[..<count], encoding: .utf8))
    }

    private static let limit = 4096

    private static func worktree(root: String, gitFile: String, probe: (String) -> Entry) -> Found? {
        // `gitdir: <main>/.git/worktrees/<name>`, absolute or relative to the worktree.
        guard let line = firstLine(gitFile), line.hasPrefix("gitdir:") else { return nil }
        let raw = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty, let gitDir = clean(raw.hasPrefix("/") ? raw : join(root, raw)) else { return nil }

        // `<common>/worktrees/<name>`: anything else (a submodule's `.git/modules/...`) is not a worktree.
        let worktreesFolder = parent(gitDir)
        guard lastComponent(worktreesFolder) == "worktrees" else { return nil }

        // `commondir` names the common git folder, usually `../..`.
        guard case .file(let text?) = probe(join(gitDir, "commondir")), let common = firstLine(text), !common.isEmpty,
            let commonDir = clean(common.hasPrefix("/") ? common : join(gitDir, common))
        else { return nil }
        // It must be the folder holding `worktrees/`, and named `.git` (not a bare `<name>.git`).
        guard commonDir == parent(worktreesFolder), lastComponent(commonDir) == ".git" else { return nil }

        // Git's own record of where this worktree lives; `Found.recordedGitFile` says how to check it.
        guard case .file(let back?) = probe(join(gitDir, "gitdir")), let backLine = firstLine(back),
            let backPath = clean(backLine.hasPrefix("/") ? backLine : join(gitDir, backLine))
        else { return nil }

        let main = parent(commonDir)
        guard main != root, probe(join(main, ".git")) == .directory else { return nil }
        return Found(worktreeRoot: root, mainRepository: main, recordedGitFile: backPath)
    }

    // MARK: paths

    private static func firstLine(_ text: String) -> String? {
        text.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func join(_ folder: String, _ name: String) -> String {
        folder == "/" ? "/" + name : folder + "/" + name
    }

    private static func parent(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/"), slash != path.startIndex else { return "/" }
        return String(path[..<slash])
    }

    private static func lastComponent(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? ""
    }

    /// Lexical clean-up of an absolute path (`.`, `..`, doubled slashes); nil if it holds a NUL.
    private static func clean(_ path: String) -> String? {
        guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
        var parts: [Substring] = []
        for part in path.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": _ = parts.popLast()
            default: parts.append(part)
            }
        }
        return "/" + parts.joined(separator: "/")
    }
}
