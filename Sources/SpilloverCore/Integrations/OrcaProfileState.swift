import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// Orca's per-profile state database (`profiles/<id>/profile-state.db`), as Orca 1.4 lays it out:
///
/// - `profile_state_meta (key TEXT PRIMARY KEY, value TEXT)`: `revision` is the profile's revision,
///   a whole number stored as text.
/// - `profile_state_documents (domain TEXT PRIMARY KEY, payload TEXT, domain_version INTEGER,
///   revision INTEGER, updated_at INTEGER, content_hash TEXT)`: one JSON document per domain.
///   `content_hash` is the lowercase SHA-256 hex of the payload's UTF-8 bytes; a write sets the
///   changed documents' `revision` and the profile's `revision` to the profile's revision + 1, and
///   `updated_at` to the time in milliseconds. Orca refuses a profile whose hash does not match,
///   or whose document revision exceeds the profile's, as `corrupt-document`.
///
/// Only the `settings` document is read or written here, and only while Orca is stopped (the
/// caller's business). Documents Orca splits into parts (`profile_state_document_parts`) are
/// never touched: a `settings` document stored that way is refused.
public struct OrcaProfileState {
    public static let settingsDomain = "settings"

    public enum Failure: Error, Equatable, LocalizedError {
        case missing(String)
        case unreadable(String)
        case corrupt(String)
        case failed(String)

        public var errorDescription: String? {
            switch self {
            case .missing(let path): return "Orca's profile state was not found at \(path)."
            case .unreadable(let why): return "Orca's profile state could not be opened: \(why)"
            case .corrupt(let why): return "Orca's profile state is not as expected, so it was left alone: \(why)"
            case .failed(let why): return "Orca's profile state could not be changed: \(why)"
            }
        }
    }

    /// The settings document as stored.
    public struct Settings: Equatable, Sendable {
        public let payload: String
        public let revision: Int
        public let profileRevision: Int
    }

    public let database: URL
    private let now: () -> Date

    public init(database: URL, now: @escaping () -> Date = Date.init) {
        self.database = database
        self.now = now
    }

    /// SHA-256 hex of the UTF-8 bytes, as Orca computes `content_hash`.
    public static func contentHash(_ payload: String) -> String {
        SHA256.hash(data: Data(payload.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The settings document, read without changing anything.
    public func readSettings() throws -> Settings {
        let db = try open(readOnly: true)
        defer { sqlite3_close(db) }
        return try settings(db)
    }

    /// Changes the settings document in one transaction: `change` gets the payload and returns the
    /// new one (nil: no change). Returns the new profile revision, or nil when nothing changed.
    @discardableResult
    public func updateSettings(_ change: (String) throws -> String?) throws -> Int? {
        let db = try open(readOnly: false)
        defer { sqlite3_close(db) }
        try exec(db, "BEGIN IMMEDIATE")
        do {
            let current = try settings(db)
            guard let payload = try change(current.payload), payload != current.payload else {
                try exec(db, "ROLLBACK")
                return nil
            }
            guard let data = payload.data(using: .utf8),
                (try? JSONSerialization.jsonObject(with: data)) is [String: Any]
            else { throw Failure.failed("the new settings are not a JSON object") }
            let revision = current.profileRevision + 1
            let millis = Int64((now().timeIntervalSince1970 * 1000).rounded(.down))
            try run(
                db, "UPDATE profile_state_documents SET payload = ?1, revision = ?2, updated_at = ?3, content_hash = ?4 WHERE domain = ?5",
                [.text(payload), .int(Int64(revision)), .int(max(0, millis)), .text(Self.contentHash(payload)), .text(Self.settingsDomain)])
            guard sqlite3_changes(db) == 1 else { throw Failure.failed("the settings row was not updated") }
            try run(
                db, "INSERT INTO profile_state_meta (key, value) VALUES ('revision', ?1) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                [.text(String(revision))])
            try exec(db, "COMMIT")
            return revision
        } catch {
            try? exec(db, "ROLLBACK")
            throw error
        }
    }

    // MARK: SQLite

    private func settings(_ db: OpaquePointer) throws -> Settings {
        guard let metaText = try queryText(db, "SELECT value FROM profile_state_meta WHERE key = 'revision'", []),
            let profileRevision = Int(metaText), profileRevision >= 0
        else { throw Failure.corrupt("its revision is missing or not a number") }
        if try tableExists(db, "profile_state_document_parts_meta"),
            try queryText(db, "SELECT domain FROM profile_state_document_parts_meta WHERE domain = ?1", [.text(Self.settingsDomain)]) != nil
        {
            throw Failure.corrupt("its settings are stored in parts, which this version of Spillover does not change")
        }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT payload, revision, content_hash, typeof(payload) FROM profile_state_documents WHERE domain = ?1", -1, &stmt, nil) == SQLITE_OK
        else { throw Failure.unreadable(message(db)) }
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, db, [.text(Self.settingsDomain)])
        guard sqlite3_step(stmt) == SQLITE_ROW else { throw Failure.corrupt("it has no settings document") }
        guard let payloadC = sqlite3_column_text(stmt, 0), let hashC = sqlite3_column_text(stmt, 2),
            let typeC = sqlite3_column_text(stmt, 3), String(cString: typeC) == "text"
        else { throw Failure.corrupt("its settings row is incomplete") }
        let payload = String(cString: payloadC)
        let revision = Int(sqlite3_column_int64(stmt, 1))
        guard Self.contentHash(payload) == String(cString: hashC) else {
            throw Failure.corrupt("its settings do not match their content hash")
        }
        guard revision >= 1, revision <= profileRevision else {
            throw Failure.corrupt("its settings revision \(revision) does not fit the profile revision \(profileRevision)")
        }
        return Settings(payload: payload, revision: revision, profileRevision: profileRevision)
    }

    private func open(readOnly: Bool) throws -> OpaquePointer {
        guard FileManager.default.fileExists(atPath: database.path) else { throw Failure.missing(database.path) }
        var db: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE
        guard sqlite3_open_v2(database.path, &db, flags, nil) == SQLITE_OK, let db else {
            let why = db.map(message) ?? "cannot open"
            sqlite3_close(db)
            throw Failure.unreadable(why)
        }
        sqlite3_busy_timeout(db, 5000)
        return db
    }

    private enum Value {
        case text(String)
        case int(Int64)
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func bind(_ stmt: OpaquePointer?, _ db: OpaquePointer, _ values: [Value]) throws {
        for (i, value) in values.enumerated() {
            let index = Int32(i + 1)
            let rc: Int32
            switch value {
            case .text(let s): rc = sqlite3_bind_text(stmt, index, s, -1, Self.transient)
            case .int(let n): rc = sqlite3_bind_int64(stmt, index, n)
            }
            guard rc == SQLITE_OK else { throw Failure.failed(message(db)) }
        }
    }

    private func run(_ db: OpaquePointer, _ sql: String, _ values: [Value]) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw Failure.failed(message(db)) }
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, db, values)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw Failure.failed(message(db)) }
    }

    private func queryText(_ db: OpaquePointer, _ sql: String, _ values: [Value]) throws -> String? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw Failure.unreadable(message(db)) }
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, db, values)
        guard sqlite3_step(stmt) == SQLITE_ROW, let text = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: text)
    }

    private func tableExists(_ db: OpaquePointer, _ name: String) throws -> Bool {
        try queryText(db, "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?1", [.text(name)]) != nil
    }

    private func exec(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Failure.failed(message(db)) }
    }

    private func message(_ db: OpaquePointer) -> String {
        sqlite3_errmsg(db).map { String(cString: $0) } ?? "unknown error"
    }
}

/// Edits one key of a compact JSON object (no whitespace, as JavaScript's `JSON.stringify`
/// writes it) and keeps every other byte as it was: a changed value replaces only its own bytes,
/// a new key goes last as `,"key":value`, a removed key takes its comma with it.
public enum CompactJSON {
    /// The raw JSON text of `key`'s value, or nil when the object has no such key.
    public static func raw(_ key: String, in object: String) -> String? {
        (try? JSONCDocument(object))?.rawValue(forKey: key)
    }

    public static func setting(_ key: String, raw value: String, in object: String) throws -> String {
        let doc = try JSONCDocument(object)
        if doc.hasKey(key) { return doc.settingRaw(value, forKey: key) }
        let trimmed = object.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix("}"), let close = object.lastIndex(of: "}") else { throw JSONCError.notAnObject }
        let pair = JSONCDocument.quote(key) + ":" + value
        let inner = trimmed.dropFirst().dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
        return String(object[..<close]) + (inner.isEmpty ? "" : ",") + pair + String(object[close...])
    }

    public static func removing(_ key: String, from object: String) throws -> String {
        try JSONCDocument(object).removing(key: key)
    }

    /// `value` as JSON.stringify writes a string.
    public static func string(_ value: String) -> String { JSONCDocument.quote(value) }
}
