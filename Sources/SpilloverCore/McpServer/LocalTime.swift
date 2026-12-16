import Foundation

/// How the tools show a time: the computer's local time with its zone, `2026-12-16 19:33 +03`. A
/// model reads it as it is, and JavaScript's `Date.parse` (the Orca plugin) reads it too.
enum LocalTime {
    static func text(_ date: Date, zone: TimeZone) -> String { formatter("yyyy-MM-dd HH:mm x", zone).string(from: date) }

    /// The zone alone at `date`, such as `+03`.
    static func zoneText(_ zone: TimeZone, at date: Date) -> String { formatter("x", zone).string(from: date) }

    /// A time as `text` writes it (without a zone: local), an ISO 8601 time, or a local date.
    static func date(_ text: String, zone: TimeZone) -> Date? {
        if let d = ISO8601DateFormatter().date(from: text) { return d }
        for format in ["yyyy-MM-dd HH:mm x", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            if let d = formatter(format, zone).date(from: text) { return d }
        }
        return nil
    }

    /// `text` with every ISO 8601 UTC time in it made local, as a message or JSON text can carry
    /// one. One that is part of a path or a name stays.
    static func localizing(_ text: String, zone: TimeZone) -> String {
        var out = text
        while let r = out.range(
            of: #"(?<![\w/.-])\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z(?![\w/-])"#, options: .regularExpression)
        {
            let whole = out[r].replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
            // A day that does not exist: leave the rest as it is.
            guard let date = ISO8601DateFormatter().date(from: whole) else { break }
            out.replaceSubrange(r, with: self.text(date, zone: zone))
        }
        return out
    }

    private static func formatter(_ format: String, _ zone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = zone
        f.isLenient = false
        f.dateFormat = format
        return f
    }
}
