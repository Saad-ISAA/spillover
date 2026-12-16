import Foundation
#if os(macOS)
import SystemConfiguration
#endif

/// The computer Spillover runs on, as a person would name it.
public struct Computer: Encodable, Equatable, Sendable {
    /// The name given in System Settings on a Mac, else the host name.
    public let name: String
    /// `macOS` or `Linux`.
    public let system: String
    /// A macOS version, or a Linux distribution with its version.
    public let version: String

    public static func current() -> Computer {
        #if os(macOS)
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let friendly = SCDynamicStoreCopyComputerName(nil, nil) as String?
        return Computer(
            name: friendly.flatMap { $0.isEmpty ? nil : $0 } ?? hostName(), system: "macOS",
            version: "\(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : ""))
        #else
        let release = ["/etc/os-release", "/usr/lib/os-release"].lazy.compactMap { try? String(contentsOfFile: $0, encoding: .utf8) }.first
        return Computer(name: hostName(), system: "Linux", version: release.flatMap(distribution) ?? "unknown")
        #endif
    }

    private static func hostName() -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        guard gethostname(&buffer, buffer.count - 1) == 0 else { return "unknown" }
        let name = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return name.hasSuffix(".local") ? String(name.dropLast(6)) : name
    }

    /// Pure rule (tested): the distribution's own full name in an os-release file, else name and version.
    static func distribution(osRelease: String) -> String? {
        var values: [String: String] = [:]
        for line in osRelease.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            values[String(line[..<eq])] = line[line.index(after: eq)...].trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        }
        if let pretty = values["PRETTY_NAME"], !pretty.isEmpty { return pretty }
        let parts = [values["NAME"], values["VERSION_ID"]].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}
