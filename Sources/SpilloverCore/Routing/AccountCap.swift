import Foundation

/// A share of an account's limits the user does not want to go past, such as 70% of the week.
/// An account at one of its caps is not used until that window resets: Auto treats it as full,
/// and folders assigned to it stop starting chats (their open chats are paused and resumed once
/// the window resets).
public struct AccountCap: Codable, Equatable, Sendable {
    /// Percent of the 5-hour window, nil for no cap.
    public var fiveHour: Double?
    /// Percent of the weekly window, nil for no cap.
    public var sevenDay: Double?

    public init(fiveHour: Double? = nil, sevenDay: Double? = nil) {
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
    }

    public var isEmpty: Bool { fiveHour == nil && sevenDay == nil }

    public func limit(for kind: UsageWindow.Kind) -> Double? {
        switch kind {
        case .fiveHour: return fiveHour
        case .sevenDay: return sevenDay
        case .spendLimit: return nil
        }
    }

    /// The window that has reached its cap at `now` (the one that resets last, when both have),
    /// or nil.
    public func reached(in snapshot: UsageSnapshot?, now: Date = Date()) -> UsageWindow? {
        guard let snapshot else { return nil }
        return snapshot.windows
            .filter { w in limit(for: w.kind).map { w.effectivePercentage(at: now) >= $0 } ?? false }
            .max { $0.resetsAt < $1.resetsAt }
    }

    /// True when every cap set is a sensible percentage.
    var isValid: Bool {
        [fiveHour, sevenDay].allSatisfy { $0.map { $0 > 0 && $0 <= 100 } ?? true }
    }
}
