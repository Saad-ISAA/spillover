import SwiftUI
import SpilloverCore

// The widget kit shared by Overview, Usage and Delegates: stat tiles, chart cards, stacked day
// bars, sparklines, ranked bars, a share bar, page tabs and the filter row. Marks follow the
// dataviz rules: thin, 4px rounded data ends on a square baseline, a 2px surface gap between
// stacked segments, a recessive grid with one y-axis, text in text inks (never a series colour),
// and a hover readout on every chart.

// MARK: Days

/// Local calendar days and the key the session logs and the delegate ledger use (yyyy-MM-dd).
enum Days {
    private static let gregorian: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c
    }()

    static func key(_ date: Date) -> String {
        let c = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// The last `n` days, oldest first, each at the start of its day; the last one is today.
    static func last(_ n: Int, now: Date) -> [Date] {
        let today = gregorian.startOfDay(for: now)
        return (0..<max(n, 0)).reversed().compactMap { gregorian.date(byAdding: .day, value: -$0, to: today) }
    }

    /// The start of the first of the last `n` days.
    static func start(_ n: Int, now: Date) -> Date {
        last(n, now: now).first ?? gregorian.startOfDay(for: now)
    }

    /// The `n` days before the last `n` (for "vs previous 7 days").
    static func previous(_ n: Int, now: Date) -> [Date] {
        Array(last(2 * n, now: now).prefix(n))
    }
}

extension UsageReport {
    /// Session-log totals for the given days.
    func totals(on days: [Date]) -> TokenTotals {
        var out = TokenTotals()
        for d in days {
            guard let t = byDay[Days.key(d)] else { continue }
            out.input += t.input
            out.output += t.output
            out.cacheCreation += t.cacheCreation
            out.cacheRead += t.cacheRead
            out.messages += t.messages
        }
        return out
    }
}

// MARK: Series

/// One series in a chart: an account, a delegate model, or "Delegated".
struct ChartSeries: Identifiable, Equatable {
    let id: String
    let name: String
    let color: Color
    /// Drawn with a 45° hatch so it never relies on colour alone (Delegated beside accounts).
    var hatched = false
}

/// Delegate models get colours by a fixed order (all-time tokens, then name), so a model keeps
/// its colour whatever the range or filter. The ninth and later fold into "Other".
enum DelegateSeries {
    static let otherID = "\u{0}other"

    static func order(_ rows: [Delegates.UsageRow]) -> [String] {
        var tokens: [String: Int] = [:]
        for r in rows { tokens[r.model, default: 0] += r.inputTokens + r.outputTokens }
        return tokens.keys.sorted { (tokens[$0]!, $1) > (tokens[$1]!, $0) }
    }

    /// The series a model is drawn as: its own slot, or Other.
    static func id(for model: String, order: [String]) -> String {
        guard let i = order.firstIndex(of: model), i < SeriesInk.modelSlots else { return otherID }
        return model
    }

    /// The series for the models present in `rows`, in palette order, Other last.
    static func series(for rows: [Delegates.UsageRow], order: [String]) -> [ChartSeries] {
        let present = Set(rows.filter { $0.inputTokens + $0.outputTokens > 0 || $0.requests > 0 }.map(\.model))
        var out: [ChartSeries] = []
        for (i, m) in order.enumerated() where i < SeriesInk.modelSlots && present.contains(m) {
            out.append(ChartSeries(id: m, name: m, color: SeriesInk.model(slot: i)))
        }
        if present.contains(where: { id(for: $0, order: order) == otherID }) {
            out.append(ChartSeries(id: otherID, name: "Other", color: SeriesInk.other))
        }
        return out
    }

    static func color(for model: String, order: [String]) -> Color {
        guard let i = order.firstIndex(of: model) else { return SeriesInk.other }
        return SeriesInk.model(slot: i)
    }
}

/// A filled key that mirrors the mark: a small rounded block, hatched when the series is.
struct SeriesSwatch: View {
    let series: ChartSeries
    var size: CGFloat = 10

    var body: some View {
        Canvas { ctx, s in
            let rect = CGRect(origin: .zero, size: s)
            let shape = Path(roundedRect: rect, cornerRadius: 2.5)
            ctx.fill(shape, with: .color(series.color))
            if series.hatched { Hatch.draw(in: &ctx, rect: rect, clip: shape) }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

enum Hatch {
    /// Thin 45° lines in the hatch ink, clipped to `clip`.
    static func draw(in ctx: inout GraphicsContext, rect: CGRect, clip: Path) {
        var c = ctx
        c.clip(to: clip)
        var lines = Path()
        var t = -rect.height
        while t < rect.width {
            lines.move(to: CGPoint(x: rect.minX + t, y: rect.maxY))
            lines.addLine(to: CGPoint(x: rect.minX + t + rect.height, y: rect.minY))
            t += 4
        }
        c.stroke(lines, with: .color(SeriesInk.hatch), lineWidth: 1)
    }
}

/// A legend for two or more series: key then name, wrapping onto more lines when needed.
struct ChartLegend: View {
    let series: [ChartSeries]

    var body: some View {
        FlowRow(spacing: 14) {
            ForEach(series) { s in
                HStack(spacing: 6) {
                    SeriesSwatch(series: s)
                    Text(s.name).font(TypeScale.meta).foregroundStyle(Ink.muted).lineLimit(1)
                }
            }
        }
    }
}

// MARK: Number formats for axes

enum AxisFormat {
    /// Clean compact ticks: 0, 500, 1K, 1.5K, 20K, 1M.
    static func compact(_ v: Int) -> String {
        func trim(_ x: Double, _ unit: String) -> String {
            let s = x >= 10 || x.rounded() == x ? String(format: "%.0f", x) : String(format: "%.1f", x)
            return s + unit
        }
        let d = Double(v)
        if v >= 1_000_000_000 { return trim(d / 1e9, "B") }
        if v >= 1_000_000 { return trim(d / 1e6, "M") }
        if v >= 1_000 { return trim(d / 1e3, "K") }
        return "\(v)"
    }

    /// A step of 1, 2, 2.5 or 5 × 10ⁿ that splits `max` into about `count` parts.
    static func niceStep(_ max: Double, count: Int = 4) -> Double {
        guard max > 0 else { return 1 }
        let raw = max / Double(count)
        let mag = pow(10, floor(log10(raw)))
        for m in [1, 2, 2.5, 5, 10] where raw <= m * mag { return Swift.max(1, m * mag) }
        return 10 * mag
    }
}

// MARK: Stat tile

/// A label, one value, an optional sub-line (or a delta against an earlier period) and an
/// optional sparkline pinned to the bottom. Every tile is the same height and long text truncates,
/// so tiles in a row always line up. A nil value shows a blank placeholder of the same size.
struct StatTile: View {
    struct Delta {
        let text: String
        let up: Bool
        let tone: Tone
    }

    struct Link {
        let title: String
        let action: () -> Void
    }

    let label: String
    let value: String?
    var sub: String?
    /// A sub-line that reports a state (chats to move) wears its status colour and an icon.
    var subTone: Tone = .neutral
    var subIcon: String?
    var delta: Delta?
    /// Status only (failed requests): the value takes the tone and carries `icon`.
    var tone: Tone = .neutral
    var icon: String?
    /// False keeps the value in text ink and lets only the icon carry the tone (a status dot).
    var tintsValue = true
    /// For a long value such as a model name.
    var compact = false
    var spark: [Double]?
    var link: Link?
    var action: (() -> Void)?
    var help: String?

    static let height: CGFloat = 118
    @State private var hovering = false

    var body: some View {
        if let action {
            Button(action: action) { tile }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .help(help ?? "")
        } else {
            tile.help(help ?? "")
        }
    }

    private var tile: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(label).font(TypeScale.meta).foregroundStyle(Ink.muted).lineLimit(1)
                Spacer(minLength: 0)
                if action != nil {
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Ink.faint).opacity(hovering ? 1 : 0.6)
                }
            }
            valueView
            subLine
            Spacer(minLength: 0)
            if let spark, spark.count > 1 {
                Sparkline(values: spark).frame(height: 20)
            }
        }
        .padding(14)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height, alignment: .topLeading)
        .background(hovering ? Ink.raised : Ink.sheet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Ink.border))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var valueView: some View {
        if let value {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if let icon {
                    Image(systemName: icon).font(.system(size: compact ? 12 : 15, weight: .semibold))
                        .foregroundStyle(Ink.tone(tone))
                }
                Text(value)
                    .font(compact
                          ? .system(size: 15, weight: .semibold)
                          : .system(size: 24, weight: .semibold, design: .rounded))
                    .foregroundStyle(tone == .neutral || !tintsValue ? Ink.text : Ink.tone(tone))
                    .lineLimit(1).truncationMode(.middle)
            }
            .frame(height: 30, alignment: .leading)
        } else {
            RoundedRectangle(cornerRadius: 5).fill(Ink.raised).frame(width: 72, height: 22)
                .padding(.vertical, 4)
                .accessibilityLabel("Loading")
        }
    }

    @ViewBuilder private var subLine: some View {
        if delta != nil || sub != nil || link != nil {
            HStack(spacing: 6) {
                if let delta {
                    HStack(spacing: 2) {
                        Image(systemName: delta.up ? "arrow.up" : "arrow.down").font(.system(size: 9, weight: .bold))
                        Text(delta.text)
                    }
                    .font(TypeScale.meta.weight(.medium))
                    .foregroundStyle(delta.tone == .neutral ? Ink.muted : Ink.tone(delta.tone))
                    .fixedSize()
                }
                if let sub {
                    HStack(spacing: 4) {
                        if let subIcon { Image(systemName: subIcon).font(.system(size: 9, weight: .bold)) }
                        Text(sub).lineLimit(1).truncationMode(.tail)
                    }
                    .font(subTone == .neutral ? TypeScale.meta : TypeScale.meta.weight(.medium))
                    .foregroundStyle(subTone == .neutral ? Ink.faint : Ink.tone(subTone))
                }
                if let link {
                    if sub != nil || delta != nil { Spacer(minLength: 4) }
                    Button(link.title, action: link.action).buttonStyle(LinkButtonStyle()).fixedSize()
                }
            }
        }
    }
}

// MARK: Sparkline

/// A tiny single-series line in the data hue, no axes, with a 12% wash under it and a dot on the
/// latest value.
struct Sparkline: View {
    let values: [Double]
    var color: Color = Ink.data
    var area = true

    var body: some View {
        Canvas { ctx, size in
            guard values.count > 1 else { return }
            let top = max(values.max() ?? 0, 1)
            let inset: CGFloat = 2.5
            let h = size.height - 2 * inset, w = size.width - 2 * inset
            let pts = values.enumerated().map { i, v in
                CGPoint(x: inset + w * CGFloat(i) / CGFloat(values.count - 1), y: inset + h * (1 - CGFloat(v / top)))
            }
            var line = Path()
            line.addLines(pts)
            if area {
                var fill = line
                fill.addLine(to: CGPoint(x: pts.last!.x, y: size.height))
                fill.addLine(to: CGPoint(x: pts.first!.x, y: size.height))
                fill.closeSubpath()
                ctx.fill(fill, with: .color(color.opacity(0.12)))
            }
            ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            let end = pts.last!
            ctx.fill(Path(ellipseIn: CGRect(x: end.x - 2.5, y: end.y - 2.5, width: 5, height: 5)), with: .color(color))
        }
        .accessibilityHidden(true)
    }
}

// MARK: Chart card

/// A chart in a panel: a title, an optional trailing control or link, the chart, an optional
/// muted footnote.
struct ChartCard<Trailing: View, Content: View>: View {
    let title: String
    var footnote: String?
    var stretch = false
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    var body: some View {
        Panel(padding: 20, stretch: stretch) {
            SectionHeader(title: title, font: TypeScale.section) { trailing }
            content
            if let footnote {
                Text(footnote).font(TypeScale.meta).foregroundStyle(Ink.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension ChartCard where Trailing == EmptyView {
    init(title: String, footnote: String? = nil, stretch: Bool = false, @ViewBuilder content: () -> Content) {
        self.init(title: title, footnote: footnote, stretch: stretch, trailing: { EmptyView() }, content: content)
    }
}

// MARK: Stacked bars

/// Day columns stacked by series (bottom to top in `series` order), a legend for two or more
/// series, a y-axis on the right, and a per-column readout on hover: the date, each series and the
/// total. Today's column is named "Today" under the axis. One series is plain bars in its colour.
struct StackedBars: View {
    struct Column: Identifiable {
        let day: Date
        let values: [String: Int]
        var id: Date { day }
        var total: Int { values.values.reduce(0, +) }
    }

    let series: [ChartSeries]
    let columns: [Column]
    /// The plot's height; with `fills`, its least height, growing to fill the card.
    var height: CGFloat = 200
    var fills = false
    var unit = "tokens"
    var format: (Int) -> String = Fmt.tokens

    @State private var hover: Int?

    private static let axisWidth: CGFloat = 40
    private static let axisBand: CGFloat = 20
    private static let gap: CGFloat = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if series.count >= 2 { ChartLegend(series: series) }
            GeometryReader { geo in
                let plotW = max(geo.size.width - Self.axisWidth, 10)
                let band = plotW / CGFloat(max(columns.count, 1))
                let plotHeight = max(geo.size.height - Self.axisBand, 40)
                ZStack(alignment: .topLeading) {
                    canvas(plotW: plotW, height: plotHeight)
                    Color.clear
                        .frame(width: plotW, height: plotHeight)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let p):
                                let i = Int(p.x / band)
                                hover = (0..<columns.count).contains(i) ? i : nil
                            case .ended:
                                hover = nil
                            }
                        }
                    if let hover, columns.indices.contains(hover) {
                        tooltip(columns[hover])
                            .fixedSize()
                            .alignmentGuide(.leading) { d in
                                let left = band * CGFloat(hover), right = left + band
                                return hover < columns.count / 2 ? -(right + 6) : -(left - 6) + d.width
                            }
                            .alignmentGuide(.top) { _ in -4 }
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(minHeight: height + Self.axisBand, maxHeight: fills ? .infinity : height + Self.axisBand)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary)
    }

    private var summary: String {
        let total = columns.map(\.total).reduce(0, +)
        let names = series.count >= 2 ? " across \(Fmt.list(series.map(\.name)))" : ""
        return "\(format(total)) \(unit) over \(columns.count) days\(names). Today: \(format(columns.last?.total ?? 0))."
    }

    private var scale: (top: Double, step: Double) {
        let peak = Double(columns.map(\.total).max() ?? 0)
        let step = AxisFormat.niceStep(peak)
        return (max(step, ceil(peak / step) * step), step)
    }

    private func canvas(plotW: CGFloat, height: CGFloat) -> some View {
        let (top, step) = scale
        let n = columns.count
        let hovered = hover
        return Canvas { ctx, size in
            // The plot sits under an 8pt headroom, so the top tick's label is never clipped.
            let headroom: CGFloat = 8
            let plotH = height - headroom
            let baseline = height
            let band = plotW / CGFloat(max(n, 1))
            // Hover wash behind the hovered column.
            if let hovered {
                let r = CGRect(x: band * CGFloat(hovered) + 1, y: 0, width: band - 2, height: baseline)
                ctx.fill(Path(roundedRect: r, cornerRadius: 4), with: .color(Ink.active.opacity(0.7)))
            }
            // Grid and y-axis labels.
            var tick = 0.0
            while tick <= top + 0.5 {
                let y = baseline - plotH * CGFloat(tick / top)
                var line = Path()
                line.move(to: CGPoint(x: 0, y: y))
                line.addLine(to: CGPoint(x: plotW, y: y))
                ctx.stroke(line, with: .color(tick == 0 ? Ink.border : Ink.rule), lineWidth: 1)
                ctx.draw(
                    Text(AxisFormat.compact(Int(tick))).font(.system(size: 9).monospacedDigit()).foregroundColor(Ink.faint),
                    at: CGPoint(x: plotW + 6, y: y), anchor: .leading)
                tick += step
            }
            // Bars.
            let barW = min(24, max(3, band * 0.62))
            for (i, col) in columns.enumerated() {
                let x = band * CGFloat(i) + (band - barW) / 2
                let parts = series.compactMap { s -> (ChartSeries, CGFloat)? in
                    let v = col.values[s.id] ?? 0
                    return v > 0 ? (s, plotH * CGFloat(Double(v) / top)) : nil
                }
                var base = baseline
                for (j, part) in parts.enumerated() {
                    let isTop = j == parts.count - 1
                    let h = isTop ? max(part.1, 1) : max(part.1 - Self.gap, 0.5)
                    let rect = CGRect(x: x, y: base - h, width: barW, height: h)
                    let r = isTop ? min(4, h / 2, barW / 2) : 0
                    let path = Path(
                        roundedRect: rect,
                        cornerRadii: RectangleCornerRadii(topLeading: r, bottomLeading: 0, bottomTrailing: 0, topTrailing: r))
                    ctx.fill(path, with: .color(part.0.color))
                    if part.0.hatched { Hatch.draw(in: &ctx, rect: rect, clip: path) }
                    base -= part.1
                }
            }
            // Day labels: today, then every `stride` days back from it.
            let stride = n > 14 ? 5 : (n > 7 ? 2 : 1)
            for (i, col) in columns.enumerated() {
                let back = n - 1 - i
                guard back == 0 || (back % stride == 0 && back >= stride) else { continue }
                let isToday = back == 0
                let text = isToday ? "Today" : dayLabel(col.day, short: n <= 7)
                ctx.draw(
                    Text(text).font(.system(size: 9, weight: isToday ? .semibold : .regular))
                        .foregroundColor(isToday ? Ink.muted : Ink.faint),
                    at: CGPoint(x: band * (CGFloat(i) + 0.5), y: baseline + 11), anchor: .center)
            }
        }
        .frame(width: plotW + Self.axisWidth, height: height + Self.axisBand)
    }

    private func dayLabel(_ d: Date, short: Bool) -> String {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate(short ? "EEE" : "dMMM")
        return f.string(from: d)
    }

    private func tooltip(_ col: Column) -> some View {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEdMMM")
        let shown = series.reversed().filter { (col.values[$0.id] ?? 0) > 0 }
        return VStack(alignment: .leading, spacing: 5) {
            Text(f.string(from: col.day)).font(TypeScale.metaStrong).foregroundStyle(Ink.muted)
            if shown.isEmpty {
                Text("No \(unit)").font(TypeScale.meta).foregroundStyle(Ink.faint)
            }
            ForEach(shown) { s in
                HStack(spacing: 6) {
                    Capsule().fill(s.color).frame(width: 10, height: 3)
                    Text(format(col.values[s.id] ?? 0)).font(TypeScale.bodyStrong.monospacedDigit()).foregroundStyle(Ink.text)
                    Text(s.name).font(TypeScale.meta).foregroundStyle(Ink.muted).lineLimit(1)
                }
            }
            if shown.count >= 2 {
                Rule()
                HStack(spacing: 6) {
                    Text(format(col.total)).font(TypeScale.bodyStrong.monospacedDigit()).foregroundStyle(Ink.text)
                    Text("total").font(TypeScale.meta).foregroundStyle(Ink.muted)
                }
            }
        }
        .padding(10)
        .frame(minWidth: 120, alignment: .leading)
        .background(Ink.sheet, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Ink.border))
    }
}

// MARK: Ranked bars

/// A ranked list: name, value and a thin proportional bar in the entity's colour, with optional
/// secondary text. Six rows, then "Show all".
struct RankedBars: View {
    struct Row: Identifiable {
        let id: String
        let label: String
        var detail: String?
        let value: Int
        var color: Color = Ink.data
        var hatched = false
    }

    let rows: [Row]
    var format: (Int) -> String = Fmt.tokens
    var limit = 6
    @State private var showAll = false

    var body: some View {
        let top = max(1, rows.map(\.value).max() ?? 1)
        let shown = showAll ? rows : Array(rows.prefix(limit))
        VStack(alignment: .leading, spacing: 10) {
            ForEach(shown) { row in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(row.label).font(TypeScale.body).foregroundStyle(Ink.text).lineLimit(1).truncationMode(.middle)
                        if let detail = row.detail {
                            Text(detail).font(TypeScale.meta).foregroundStyle(Ink.faint).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 8)
                        Text(format(row.value)).font(TypeScale.body.monospacedDigit()).foregroundStyle(Ink.text)
                    }
                    GeometryReader { geo in
                        let w = max(4, geo.size.width * CGFloat(row.value) / CGFloat(top))
                        ZStack(alignment: .leading) {
                            Capsule().fill(row.color).frame(width: w, height: 4)
                            if row.hatched {
                                Canvas { ctx, s in
                                    let rect = CGRect(origin: .zero, size: s)
                                    Hatch.draw(in: &ctx, rect: rect, clip: Path(roundedRect: rect, cornerRadius: 2))
                                }
                                .frame(width: w, height: 4)
                            }
                        }
                    }
                    .frame(height: 4)
                }
                .accessibilityElement(children: .combine)
            }
            if rows.count > limit {
                Button(showAll ? "Show fewer" : "Show all \(rows.count)") {
                    withAnimation(.easeOut(duration: 0.15)) { showAll.toggle() }
                }
                .buttonStyle(LinkButtonStyle())
            }
        }
    }
}

// MARK: Share bar

/// One whole split into parts: a thin 100% bar with a 2px gap between parts, and a legend with
/// each part's share below.
struct ShareBar: View {
    let parts: [(series: ChartSeries, value: Int)]

    var body: some View {
        let shown = parts.filter { $0.value > 0 }
        let total = max(1, shown.map(\.value).reduce(0, +))
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geo in
                let gaps = CGFloat(max(shown.count - 1, 0)) * 2
                let usable = max(geo.size.width - gaps, 0)
                HStack(spacing: 2) {
                    ForEach(shown, id: \.series.id) { p in
                        SeriesSwatchBar(series: p.series)
                            .frame(width: usable * CGFloat(p.value) / CGFloat(total))
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 8)
            FlowRow(spacing: 14) {
                ForEach(shown, id: \.series.id) { p in
                    HStack(spacing: 6) {
                        SeriesSwatch(series: p.series)
                        Text(p.series.name).font(TypeScale.meta).foregroundStyle(Ink.muted).lineLimit(1)
                        Text(Fmt.percent(Double(p.value) * 100 / Double(total)))
                            .font(TypeScale.meta.weight(.semibold).monospacedDigit()).foregroundStyle(Ink.text)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shown.map { "\($0.series.name) \(Fmt.percent(Double($0.value) * 100 / Double(total)))" }.joined(separator: ", "))
    }
}

private struct SeriesSwatchBar: View {
    let series: ChartSeries

    var body: some View {
        Canvas { ctx, s in
            let rect = CGRect(origin: .zero, size: s)
            let shape = Path(rect)
            ctx.fill(shape, with: .color(series.color))
            if series.hatched { Hatch.draw(in: &ctx, rect: rect, clip: shape) }
        }
    }
}

// MARK: Page tabs and the filter row

/// Page-level tabs: words in a row with an underline under the chosen one, over a hairline.
struct PageTabs<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    @Namespace private var marker

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 22) {
                ForEach(options, id: \.value) { option in
                    let chosen = option.value == selection
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { selection = option.value }
                    } label: {
                        VStack(spacing: 7) {
                            Text(option.title)
                                .font(TypeScale.body.weight(chosen ? .semibold : .regular))
                                .foregroundStyle(chosen ? Ink.text : Ink.muted)
                                .fixedSize()
                            ZStack {
                                Rectangle().fill(.clear).frame(height: 2)
                                if chosen {
                                    Capsule().fill(Ink.text).frame(height: 2)
                                        .matchedGeometryEffect(id: "tab", in: marker)
                                }
                            }
                        }
                        .fixedSize()
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(chosen ? [.isSelected, .isButton] : .isButton)
                }
                Spacer(minLength: 0)
            }
            Rule()
        }
    }
}

/// The one row of filters above the charts: scope on the left, range on the right.
struct FilterRow<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            leading
            Spacer(minLength: 12)
            trailing
        }
    }
}

/// The range shared by every chart on a page: 7, 14 or 30 days.
struct RangeControl: View {
    @Binding var days: Int

    var body: some View {
        Segmented(options: [(7, "7 days"), (14, "14 days"), (30, "30 days")], selection: $days)
    }
}

// MARK: Layout

/// Items in a row that wraps onto the next line when it runs out of width.
struct FlowRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let laid = arrange(bounds.width, subviews)
        for (i, f) in laid.frames.enumerated() {
            subviews[i].place(at: CGPoint(x: bounds.minX + f.minX, y: bounds.minY + f.minY), proposal: ProposedViewSize(f.size))
        }
    }

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(ProposedViewSize(width: width.isFinite ? width : nil, height: nil))
            if x > 0 && x + s.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: s))
            x += s.width + spacing; rowH = max(rowH, s.height); maxX = max(maxX, x - spacing)
        }
        return (frames, CGSize(width: maxX, height: y + rowH))
    }
}
