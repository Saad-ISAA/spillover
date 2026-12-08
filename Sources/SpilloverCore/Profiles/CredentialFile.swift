import Foundation

/// Where Claude keeps a login when there is no macOS Keychain (Linux): a file named
/// `.credentials.json` in the account's config directory. The Default profile (variable unset)
/// uses `~/.claude`.
///
/// Only the file's existence and size are ever looked at. Its contents are a credential and are
/// never opened, read, copied or logged (ArchitectureTests.testCredentialFileIsNeverRead).
public enum CredentialFile {
    public static let fileName = ".credentials.json"

    /// The credential file for `profile`.
    public static func url(for profile: Profile, paths: SBPaths) -> URL {
        let dir = profile.configDir ?? paths.defaultClaudeDir.path
        return URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent(fileName)
    }

    /// True when the file exists, is a regular file and is not empty. Uses file attributes
    /// only, so nothing inside the file is read.
    public static func loginExists(at url: URL, fileManager: FileManager = .default) -> Bool {
        guard let attrs = try? fileManager.attributesOfItem(atPath: url.path),
            attrs[.type] as? FileAttributeType == .typeRegular,
            let size = attrs[.size] as? NSNumber
        else { return false }
        return size.int64Value > 0
    }
}
