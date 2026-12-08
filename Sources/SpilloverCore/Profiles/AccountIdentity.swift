#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// Which Claude login an account holds right now, as a stable fingerprint that is not a secret:
/// a hash of the account and organization ids Claude keeps in the account's state file
/// (`oauthAccount`). Usage readings carry it, so a reading taken while an account held another
/// login (after a `/login` there, say) is never shown as this login's; two accounts with the same
/// fingerprint hold the same login. No token or credential is read.
public enum AccountIdentity {
    /// The fingerprint of the login in `profile`'s state file, or nil when it has none.
    public static func current(_ profile: Profile, env: SBEnvironment) -> String? {
        let file = AccountUsageFetcher(env: env).stateFile(for: profile)
        guard let data = try? Data(contentsOf: file) else { return nil }
        return fingerprint(stateFile: data)
    }

    /// Pure rule (tested): hash of `oauthAccount.accountUuid` and `organizationUuid`.
    static func fingerprint(stateFile data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let account = obj["oauthAccount"] as? [String: Any],
            let user = account["accountUuid"] as? String, !user.isEmpty
        else { return nil }
        let org = account["organizationUuid"] as? String ?? ""
        let digest = SHA256.hash(data: Data("\(user)|\(org)".utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
