import Foundation

/// Token totals from the local session logs for one account, shaped for display: a day-by-day
/// series (oldest first, days without replies included as zero), the models and folders that
/// used the most, and the estimated cost when prices are configured.
public struct UsageSummary: Encodable, Sendable {
    public struct Totals: Encodable, Sendable {
        public let total: Int
        public let input: Int
        public let output: Int
        public let cacheCreation: Int
        public let cacheRead: Int
        public let messages: Int

        public init(_ t: TokenTotals) {
            total = t.total
            input = t.input
            output = t.output
            cacheCreation = t.cacheCreation
            cacheRead = t.cacheRead
            messages = t.messages
        }
    }

    public struct Day: Encodable, Sendable {
        /// Local calendar day, yyyy-MM-dd.
        public let date: String
        public let tokens: Int
    }

    public struct Share: Encodable, Sendable {
        public let name: String
        public let tokens: Int
    }

    public let profileId: String
    public let days: Int
    public let total: Totals
    public let byDay: [Day]
    /// The last seven days (for small weekly strips), oldest first.
    public let week: [Day]
    public let byModel: [Share]
    public let byFolder: [Share]
    public let costUSD: Double?
    public let unpricedModels: [String]

    public init(profileId: String, report: UsageReport, days: Int, pricesConfigured: Bool, now: Date = Date()) {
        self.profileId = profileId
        self.days = days
        total = Totals(report.total)
        byDay = Self.series(report, days: days, now: now)
        week = Self.series(report, days: 7, now: now)
        byModel = report.byModel.map { Share(name: $0.key, tokens: $0.value.total) }.sorted { $0.tokens > $1.tokens }
        byFolder = report.byProject.map { Share(name: $0.key, tokens: $0.value.total) }.sorted { $0.tokens > $1.tokens }
        costUSD = pricesConfigured && report.pricedCostUSD > 0 ? report.pricedCostUSD : nil
        unpricedModels = report.unpricedModels.sorted()
    }

    /// One entry per local day, oldest first, ending today.
    public static func series(_ report: UsageReport, days: Int, now: Date) -> [Day] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let today = cal.startOfDay(for: now)
        return (0..<max(days, 1)).reversed().compactMap { back -> Day? in
            guard let day = cal.date(byAdding: .day, value: -back, to: today) else { return nil }
            let c = cal.dateComponents([.year, .month, .day], from: day)
            let key = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
            return Day(date: key, tokens: report.byDay[key]?.total ?? 0)
        }
    }
}
