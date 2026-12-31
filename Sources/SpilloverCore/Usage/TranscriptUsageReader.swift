#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// Reads the usage lines of one transcript, from an offset to its last whole line, a piece at a
/// time: transcripts reach hundreds of megabytes.
struct TranscriptUsageReader {
    /// A usage line's facts, before its strings have a place in the index.
    struct Line: Equatable {
        var id: String?
        var time: Double?
        var model: String
        var folder: String
        var input: Int
        var output: Int
        var cacheCreation: Int
        var cacheRead: Int
    }

    private static let piece = 1 << 20
    private static let marker = Array("\"usage\"".utf8)

    /// The lines, and the offset of the first byte not read as part of a whole line (a partly
    /// written last line is left for the next time). Nil when the file can't be read.
    static func read(_ path: String, from offset: Int64) -> (lines: [Line], end: Int64)? {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var lines: [Line] = []
        var end = offset
        var buffer = [UInt8](repeating: 0, count: piece)
        var held = 0  // bytes at the start of `buffer` that are the beginning of a line
        while true {
            if buffer.count - held < piece / 2 { buffer.append(contentsOf: repeatElement(0, count: buffer.count)) }
            let n = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress! + held, $0.count - held, off_t(end) + off_t(held)) }
            if n < 0 && errno == EINTR { continue }
            guard n >= 0 else { return nil }
            if n == 0 { return (lines, end) }
            let filled = held + n
            let used = buffer.withUnsafeBytes { raw in extract(UnsafeRawBufferPointer(rebasing: raw[..<filled]), into: &lines) }
            held = filled - used
            end += Int64(used)
            if used > 0, held > 0 {
                buffer.withUnsafeMutableBytes { raw in _ = memmove(raw.baseAddress!, raw.baseAddress! + used, held) }
            }
        }
    }

    /// Adds the usage lines in `raw`; returns how many bytes were whole lines.
    static func extract(_ raw: UnsafeRawBufferPointer, into lines: inout [Line]) -> Int {
        guard let base = raw.baseAddress else { return 0 }
        var start = 0
        while start < raw.count, let nl = memchr(base + start, 0x0A, raw.count - start) {
            let length = UnsafeRawPointer(nl) - (base + start)
            if length > 0, memmem(base + start, length, marker, marker.count) != nil, let line = pooled({ parse(base + start, length) }) {
                lines.append(line)
            }
            start += length + 1
        }
        return start
    }

    private static func pooled<T>(_ body: () -> T) -> T {
        #if canImport(ObjectiveC)
        return autoreleasepool(invoking: body)
        #else
        return body()
        #endif
    }

    private static func parse(_ bytes: UnsafeRawPointer, _ count: Int) -> Line? {
        let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes), count: count, deallocator: .none)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let message = obj["message"] as? [String: Any], let usage = message["usage"] as? [String: Any]
        else { return nil }
        func n(_ key: String) -> Int { (usage[key] as? NSNumber)?.intValue ?? 0 }
        let line = Line(
            id: message["id"] as? String, time: (obj["timestamp"] as? String).flatMap(seconds),
            model: (message["model"] as? String) ?? "unknown", folder: (obj["cwd"] as? String) ?? "unknown",
            input: n("input_tokens"), output: n("output_tokens"),
            cacheCreation: n("cache_creation_input_tokens"), cacheRead: n("cache_read_input_tokens"))
        return line.input + line.output + line.cacheCreation + line.cacheRead == 0 ? nil : line
    }

    /// `2026-12-30T21:40:00.123Z` as Claude Code writes it, by hand (a formatter takes longer than
    /// the rest of the line); anything else through the formatters.
    static func seconds(_ stamp: String) -> Double? {
        let u = Array(stamp.utf8)
        func number(_ from: Int, _ count: Int) -> Int? {
            var v = 0
            for b in u[from..<(from + count)] {
                guard b >= 0x30, b <= 0x39 else { return nil }
                v = v * 10 + Int(b - 0x30)
            }
            return v
        }
        if u.count == 20 || u.count == 24, u.last == 0x5A, u[4] == 0x2D, u[7] == 0x2D, u[10] == 0x54, u[13] == 0x3A, u[16] == 0x3A,
            u.count == 20 || u[19] == 0x2E,
            let y = number(0, 4), let mo = number(5, 2), let d = number(8, 2), let h = number(11, 2), let mi = number(14, 2),
            let s = number(17, 2), let ms = u.count == 24 ? number(20, 3) : 0,
            (1...12).contains(mo), (1...28).contains(d) || (d <= 31 && d > 0 && validDay(y, mo, d)), h < 24, mi < 60, s < 60
        {
            return Double(days(y, mo, d) * 86400 + h * 3600 + mi * 60 + s) + Double(ms) / 1000
        }
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return (precise.date(from: stamp) ?? ISO8601DateFormatter().date(from: stamp))?.timeIntervalSince1970
    }

    private static func validDay(_ y: Int, _ m: Int, _ d: Int) -> Bool {
        let leap = y % 4 == 0 && (y % 100 != 0 || y % 400 == 0)
        return d <= [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][m - 1]
    }

    /// Days from 1970-01-01 to a date in the Gregorian calendar.
    static func days(_ y: Int, _ m: Int, _ d: Int) -> Int {
        let y = m <= 2 ? y - 1 : y
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        return era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468
    }
}
