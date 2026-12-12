import SwiftUI
import SpilloverCore

/// The screen's question: which account has room, and is any of them about to run out?
struct OverviewView: View {
    @EnvironmentObject var model: AppModel
    @State private var chartKind: UsageWindow.Kind = .sevenDay

    var body: some View {
        let current = model.finding
        let finding = current?.key == model.dismissedFinding ? nil : current
        Page(
            title: "Overview", subtitle: subtitle(finding.map { ($0.profile, $0.text, $0.tone) }),
            subtitleTone: finding?.tone ?? .neutral,
            dismissSubtitle: finding.map { f in { withAnimation(.easeOut(duration: 0.2)) { model.dismissedFinding = f.key } } }
        ) {
            EmptyView()
        } content: {
            kpiRow

            // Column count follows the number of accounts: all in one row when they fit, else
            // two per row, so no face is left alone in a row of empty cells.
            ViewThatFits(in: .horizontal) {
                faces(columns: min(max(model.profiles.count, 1), 4))
                faces(columns: min(max(model.profiles.count, 1), 2))
            }

            HStack(alignment: .top, spacing: 16) {
                pacePanel.frame(maxWidth: .infinity)
                headroomPanel.frame(width: 300)
            }
            .fixedSize(horizontal: false, vertical: true)

            tokensCard

            ResumePanel()
        }
        .onAppear { model.refreshDelegate() }
    }

    // MARK: KPI row

    private var claudeReports: [UsageReport] { model.profiles.compactMap { model.reports[$0.id] } }

    private func claudeTokens(_ days: [Date]) -> Int {
        claudeReports.map { $0.totals(on: days).total }.reduce(0, +)
    }

    private func delegatedTokens(on day: Date) -> Int {
        let key = Days.key(day)
        return model.delegateUsage.filter { $0.day == key }.map { $0.inputTokens + $0.outputTokens }.reduce(0, +)
    }

    private var kpiRow: some View {
        let now = model.now
        let loaded = !model.reports.isEmpty
        let week = Days.last(7, now: now)
        let weekTokens = claudeTokens(week)
        let before = claudeTokens(Days.previous(7, now: now))
        let accounts = claudeReports.filter { $0.totals(on: week).total > 0 }.count
        let delta: StatTile.Delta? = before > 0 && weekTokens > 0
            ? {
                let change = Double(weekTokens - before) * 100 / Double(before)
                // A change in tokens is neither good nor bad: muted, with the arrow for direction.
                return StatTile.Delta(text: "\(Fmt.percent(abs(change))) vs previous 7 days", up: change >= 0, tone: .neutral)
            }()
            : nil
        let stale = model.staleSessions.count
        let d = model.delegateState
        let setUp = !(d?.providers.isEmpty ?? true)
        return HStack(alignment: .top, spacing: 12) {
            StatTile(
                label: "Tokens today", value: loaded ? Fmt.tokens(claudeTokens([week.last ?? now])) : nil,
                sub: "all Claude accounts",
                spark: loaded ? week.map { Double(claudeTokens([$0])) } : nil)
            StatTile(
                label: "Tokens, 7 days", value: loaded ? Fmt.tokens(weekTokens) : nil,
                sub: delta == nil ? "across \(Fmt.plural(max(accounts, 1), "account"))" : nil,
                delta: delta)
            StatTile(
                label: "Running now", value: "\(model.sessions.count)",
                sub: stale > 0 ? "\(Fmt.plural(stale, "chat")) to move"
                    : (model.sessions.count == 1 ? "Claude session" : "Claude sessions"),
                subTone: stale > 0 ? .warning : .neutral, subIcon: stale > 0 ? "arrow.triangle.2.circlepath" : nil,
                action: { model.selectedSection = .sessions },
                help: "Open Sessions")
            if d == nil {
                StatTile(label: "Delegated, 7 days", value: nil)
            } else if setUp, let d {
                StatTile(
                    label: "Delegated, 7 days", value: Fmt.tokens(d.usage7Days.inputTokens + d.usage7Days.outputTokens),
                    sub: "\(Fmt.plural(d.usage7Days.requests, "request")) off your Claude limits",
                    spark: week.map { Double(delegatedTokens(on: $0)) },
                    action: {
                        model.usageTab = .delegated
                        model.selectedSection = .usage
                    },
                    help: "Open Usage, Delegated")
            } else {
                StatTile(
                    label: "Delegated, 7 days", value: "Not set up",
                    sub: "Run bounded work on other models", compact: true,
                    link: .init(title: "Set up") { model.selectedSection = .delegates })
            }
        }
    }

    // MARK: Where the tokens went

    private var tokensCard: some View {
        let days = Days.last(14, now: model.now)
        var series: [ChartSeries] = model.profiles.compactMap { p in
            guard let r = model.reports[p.id], r.totals(on: days).total > 0 else { return nil }
            return ChartSeries(id: p.id, name: p.displayName, color: Identity.series(for: p))
        }
        let delegated = days.map(delegatedTokens(on:))
        let hasDelegated = delegated.contains { $0 > 0 }
        if hasDelegated {
            series.append(ChartSeries(id: "delegated", name: "Delegated", color: SeriesInk.delegated, hatched: true))
        }
        let columns = days.enumerated().map { i, day in
            var values: [String: Int] = [:]
            for p in model.profiles { values[p.id] = model.reports[p.id]?.byDay[Days.key(day)]?.total ?? 0 }
            values["delegated"] = delegated[i]
            return StackedBars.Column(day: day, values: values)
        }
        return ChartCard(
            title: "Where the tokens went, 14 days",
            footnote: hasDelegated ? "Delegated tokens ran on other providers and did not count against Claude limits." : nil
        ) {
            Button("Usage") {
                model.usageTab = .claude
                model.selectedSection = .usage
            }
            .buttonStyle(LinkButtonStyle())
        } content: {
            if model.reports.isEmpty {
                Color.clear.frame(height: 200 + 20)
            } else if series.isEmpty {
                Text("No Claude replies on this Mac in the last 14 days.")
                    .font(TypeScale.body).foregroundStyle(Ink.muted)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                StackedBars(series: series, columns: columns, height: 200)
            }
        }
    }

    private func faces(columns: Int) -> some View {
        Grid(horizontalSpacing: 16, verticalSpacing: 16) {
            ForEach(Array(stride(from: 0, to: model.profiles.count, by: columns)), id: \.self) { start in
                GridRow {
                    ForEach(model.profiles[start..<min(start + columns, model.profiles.count)]) { p in
                        AccountFace(profile: p, selected: p.id == model.focusProfile?.id) {
                            withAnimation(.easeOut(duration: 0.2)) { model.focusedProfileId = p.id }
                        }
                        .frame(minWidth: 200)
                    }
                }
            }
        }
    }

    private func subtitle(_ finding: (profile: Profile, text: String, tone: Tone)?) -> String {
        if let finding { return finding.text }
        if let last = model.lastCapture {
            let room = model.finding == nil ? "Every account has room at its current pace. " : ""
            return "\(room)Limits last reported \(Fmt.relative(last, now: model.now))."
        }
        return "Each account's limits are checked every few minutes, the way /usage does."
    }

    // MARK: Pace

    @ViewBuilder
    private var pacePanel: some View {
        Panel(padding: 20, stretch: true) {
            if let p = model.focusProfile {
                HStack(alignment: .firstTextBaseline) {
                    Text("Pace · \(p.displayName)").font(TypeScale.section).foregroundStyle(Ink.text)
                    Spacer()
                    Segmented(options: [(.sevenDay, "This week"), (.fiveHour, "This session")], selection: $chartKind)
                }
                if let w = model.window(chartKind, for: p) {
                    if let f = model.forecast(chartKind, for: p) {
                        let (text, tone) = Outlook.sentence(f, now: model.now)
                        Text(text).font(TypeScale.body)
                            .foregroundStyle(tone == .neutral ? Ink.muted : Ink.tone(tone))
                        paceFacts(f)
                    }
                    PaceChart(window: w, points: model.history[p.id] ?? [], now: model.now, height: 210)
                    Text("Solid: used, as recorded. Dotted: an even pace to the reset. Dashed: where the current pace leads.")
                        .font(TypeScale.meta)
                        .foregroundStyle(Ink.faint)
                } else {
                    Text("No limit reading for \(p.displayName) yet. It appears after the next Claude reply in this account.")
                        .font(TypeScale.body)
                        .foregroundStyle(Ink.muted)
                        .frame(maxWidth: .infinity, minHeight: 210, alignment: .center)
                }
            }
        }
    }

    private func paceFacts(_ f: PaceForecast) -> some View {
        HStack(spacing: 0) {
            fact("Used", Fmt.percent(f.used))
            divider
            fact("Time gone", Fmt.percent(f.elapsedFraction * 100))
            divider
            fact(f.paceDelta >= 0 ? "Ahead of pace" : "Behind pace", "\(f.paceDelta >= 0 ? "+" : "−")\(Fmt.percent(abs(f.paceDelta)))",
                 tone: f.paceDelta > 10 ? .warning : .neutral)
            divider
            fact("Resets", Fmt.moment(f.resetsAt, now: model.now))
        }
        .padding(.vertical, 10)
        .background(Ink.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var divider: some View { Rectangle().fill(Ink.border).frame(width: 1, height: 30) }

    private func fact(_ label: String, _ value: String, tone: Tone = .neutral) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(TypeScale.meta).foregroundStyle(Ink.muted)
            Text(value).font(TypeScale.figure(18, .medium)).foregroundStyle(tone == .neutral ? Ink.text : Ink.tone(tone))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
    }

    // MARK: Headroom

    private var headroomPanel: some View {
        Panel(stretch: true) {
            SectionHeader(title: "Most room first", font: TypeScale.section)
            let ranked = HeadroomAdvisor.rank(profiles: model.profiles, snapshots: model.snapshots, now: model.now)
            VStack(spacing: 10) {
                ForEach(ranked, id: \.profile.id) { r in
                    HStack(spacing: 10) {
                        Monogram(profile: r.profile, size: 20)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(r.profile.displayName).font(TypeScale.body).foregroundStyle(Ink.text).lineLimit(1)
                                Spacer()
                                Text(r.peakPercentage.map(Fmt.percent) ?? "–")
                                    .font(TypeScale.body.monospacedDigit())
                                    .foregroundStyle(r.peakPercentage == nil ? Ink.faint : Ink.text)
                            }
                            MeterBar(percent: r.peakPercentage, height: 3)
                        }
                    }
                }
            }
            Text("Ranked by each account's fullest limit. Assign new work to the top one.")
                .font(TypeScale.meta)
                .foregroundStyle(Ink.faint)
        }
    }
}

/// One account as a watch face: session and week gauges, when each recovers, this week's load.
private struct AccountFace: View {
    @EnvironmentObject var model: AppModel
    let profile: Profile
    let selected: Bool
    let select: () -> Void
    @State private var hovering = false

    var body: some View {
        let five = model.window(.fiveHour, for: profile)
        let seven = model.window(.sevenDay, for: profile)
        Button(action: select) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Monogram(profile: profile, size: 22)
                    Text(profile.displayName).font(TypeScale.bodyStrong).foregroundStyle(Ink.text).lineLimit(1)
                    Spacer(minLength: 4)
                    if let tag = model.outlookTag(for: profile) {
                        Pill(text: tag.text, tone: tag.tone)
                            .help(model.urgentForecast(for: profile).map { Outlook.sentence($0.0, now: model.now).text } ?? "")
                    } else if let plan = model.statuses[profile.id]?.auth?.planLabel {
                        Pill(text: plan)
                    }
                }
                HStack(alignment: .top, spacing: 0) {
                    gauge(five, kind: .fiveHour, caption: "session").frame(maxWidth: .infinity)
                    gauge(seven, kind: .sevenDay, caption: "week").frame(maxWidth: .infinity)
                }
                HStack(alignment: .bottom) {
                    WeekStrip(report: model.reports[profile.id], now: model.now, height: 16)
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(weekTokens).font(TypeScale.figure(13, .medium)).foregroundStyle(Ink.text)
                        Text("tokens, 7d").font(TypeScale.meta).foregroundStyle(Ink.faint)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(
                Identity.tint(for: profile).opacity(hovering || selected ? 0.6 : 0.38),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        selected ? Identity.ink(for: profile).opacity(0.7) : Ink.border, lineWidth: selected ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }

    private func gauge(_ w: UsageWindow?, kind: UsageWindow.Kind, caption: String) -> some View {
        let reset = Fmt.reset(w, now: model.now, missing: model.limitsHint(for: profile))
        return VStack(spacing: 6) {
            LoadArc(
                percent: w.map { $0.effectivePercentage(at: model.now) },
                paceFraction: model.forecast(kind, for: profile)?.elapsedFraction,
                size: 64, lineWidth: 6, caption: caption)
            VStack(spacing: 0) {
                Text(reset.value)
                    .font(TypeScale.figure(14, .medium))
                    .foregroundStyle(reset.value == "–" ? Ink.faint : Ink.text)
                Text(reset.caption).font(TypeScale.meta).foregroundStyle(Ink.faint)
            }
        }
    }

    private var weekTokens: String {
        guard let r = model.reports[profile.id] else { return "–" }
        return Fmt.tokens(r.totals(on: Days.last(7, now: model.now)).total)
    }
}
