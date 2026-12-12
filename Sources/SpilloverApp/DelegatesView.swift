import SwiftUI
import SpilloverCore

/// Delegates: bounded work handed to models on other providers, through a local gateway, so it
/// runs off the Claude limits. Keys go to an owner-only file and are never shown again.
struct DelegatesView: View {
    @EnvironmentObject var model: AppModel
    @State private var name = ""
    @State private var kind = Delegates.Kind.openai
    @State private var address = ""
    @State private var modelsText = ""
    @State private var keying: String?
    @State private var key = ""
    @State private var editing: String?
    @State private var editText = ""
    @State private var checkResult: String?
    @State private var checking = false
    @State private var adding = false
    @State private var showPreview = false

    private var state: Delegates.State? { model.delegateState }

    var body: some View {
        Page(
            title: "Delegates",
            subtitle: "Hand bounded work to models on other providers, so it runs off your Claude limits."
        ) {
            summaryRow
            routingPanel
            instructionsPanel
            providersSection
            usagePanel
        }
        .onAppear { model.refreshDelegate() }
        .task { await autoCheck() }
    }

    // MARK: Summary

    private var gatewayText: String {
        guard let s = state, s.gatewayInstalled else { return "Not installed" }
        return s.gatewayRunning ? "Running" : "Stopped"
    }

    private var gatewayTone: Tone {
        guard let s = state, s.gatewayInstalled else { return .warning }
        return s.gatewayRunning ? .positive : .negative
    }

    private var summaryRow: some View {
        let standard = state?.tiers.first { $0.tier == .standard }
        return HStack(alignment: .top, spacing: 12) {
            gatewayTile
            tile("Requests today", "\(state?.usageToday.requests ?? 0)")
            tile("Tokens, 7 days", Fmt.tokens((state?.usage7Days.inputTokens ?? 0) + (state?.usage7Days.outputTokens ?? 0)))
            tile("Model in use now", standard?.currentModel ?? state?.currentModel ?? "None yet", small: true)
        }
    }

    /// Every tile is this tall, so a long line in one never changes the row.
    private static let tileHeight: CGFloat = 120

    private func tile(_ label: String, _ value: String, small: Bool = false) -> some View {
        Panel(padding: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(label).font(TypeScale.meta).foregroundStyle(Ink.muted)
                Text(value)
                    .font(small ? TypeScale.bodyStrong : TypeScale.figure(22, .medium))
                    .foregroundStyle(Ink.text).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, minHeight: Self.tileHeight, maxHeight: Self.tileHeight, alignment: .topLeading)
        }
    }

    private var gatewayTile: some View {
        let busy = model.delegateBusy
        let running = state?.gatewayRunning == true
        let checkButton = Button(checking ? "Checking..." : "Check models") { check() }
            .buttonStyle(QuietButtonStyle()).disabled(busy != nil || checking || !running)
        let start = Button("Start") {
            model.delegate(done: "Gateway started.", busy: "Starting the gateway.") { _ = try $0.startGateway(); return nil }
        }
        .buttonStyle(QuietButtonStyle()).disabled(busy != nil || running)
        let stop = Button("Stop") {
            checkResult = nil
            model.delegate(done: "Gateway stopped.", busy: "Stopping the gateway.") { _ = $0.stopGateway(); return nil }
        }
        .buttonStyle(QuietButtonStyle()).disabled(busy != nil || !running)
        return Panel(padding: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Gateway").font(TypeScale.meta).foregroundStyle(Ink.muted)
                HStack(spacing: 6) {
                    StatusDot(tone: gatewayTone)
                    Text(busy ?? gatewayText).font(TypeScale.bodyStrong).foregroundStyle(Ink.text).lineLimit(1)
                }
                if state?.gatewayInstalled != true {
                    Button("Install") {
                        checkResult = nil
                        model.delegate(done: "Gateway installed.", busy: "Installing the gateway. This can take a few minutes.") {
                            try $0.installGateway()
                            return nil
                        }
                    }
                    .buttonStyle(QuietButtonStyle()).disabled(busy != nil)
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) { start; stop; checkButton }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) { start; stop }
                            checkButton
                        }
                    }
                }
                if let checkResult {
                    Text(checkResult).font(TypeScale.meta)
                        .foregroundStyle(checkResult.hasPrefix("Check failed") ? Ink.negative : Ink.muted)
                        .lineLimit(1).truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, minHeight: Self.tileHeight, maxHeight: Self.tileHeight, alignment: .topLeading)
        }
    }

    /// Checks every tier model (about a round trip each) off the main thread, then reads the state.
    private func check(silent: Bool = false) {
        guard !checking else { return }
        checking = true
        if !silent { checkResult = nil }
        let env = model.env
        Task.detached(priority: .userInitiated) {
            let results = Delegates(env: env).checkModels()
            await MainActor.run {
                checking = false
                checkResult = results.isEmpty ? (silent ? checkResult : "Check failed")
                    : "\(results.values.filter(\.ok).count) of \(results.count) models answering"
                model.refreshDelegate()
            }
        }
    }

    /// Once soon after the page appears if nothing was checked in the last 30 minutes, then every
    /// 30 minutes. Runs only while the gateway answers; the task ends when the view goes away.
    private func autoCheck() async {
        let half = 30.0 * 60
        func due() -> Bool {
            let last = state?.modelHealth.map(\.checkedAt).max() ?? 0
            return Date().timeIntervalSince1970 - last > half
        }
        func ready() -> Bool { state?.gatewayRunning == true && model.delegateBusy == nil && !checking }
        try? await Task.sleep(for: .seconds(3))
        if Task.isCancelled { return }
        if ready() && due() { check(silent: true) }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(half))
            if Task.isCancelled { return }
            if ready() { check(silent: true) }
        }
    }

    // MARK: Routing

    private var routingPanel: some View {
        let tiers = state?.tiers ?? []
        return Panel {
            Text("Which model does what").font(TypeScale.section).foregroundStyle(Ink.text)
            if (state?.models ?? []).isEmpty {
                Notice(icon: "info.circle.fill", tone: .neutral, text: "Add a provider with models first.")
            }
            ForEach(Array(tiers.enumerated()), id: \.element.tier) { i, t in
                if i > 0 { Rule() }
                tierRow(t)
            }
            Text("Night window: \(state?.nightStart ?? "17:00")\u{2013}\(state?.nightEnd ?? "03:00"). Night models apply inside it.")
                .font(TypeScale.meta).foregroundStyle(Ink.faint)
        }
    }

    private func health(_ m: String) -> Delegates.ModelHealthStatus? { state?.modelHealth.first { $0.model == m } }

    private func healthTip(_ m: String) -> String {
        guard let h = health(m) else { return "Not checked yet" }
        let time = Date(timeIntervalSince1970: h.checkedAt).formatted(date: .omitted, time: .shortened)
        if h.ok { return "Answering, checked \(time)" }
        let by = h.answeredBy.map { " (the gateway used \($0) instead)" } ?? ""
        return "Not answering\(by), checked \(time)"
    }

    private func healthColor(_ m: String) -> Color {
        guard let h = health(m) else { return Ink.faint }
        return h.ok ? Ink.positive : Ink.negative
    }

    private func modelChip(_ m: String, controls: (move: (Int) -> Void, remove: (() -> Void)?, first: Bool, last: Bool)?) -> some View {
        HStack(spacing: 5) {
            Circle().fill(healthColor(m)).frame(width: 6, height: 6)
            Text(m).font(TypeScale.body).foregroundStyle(Ink.text).lineLimit(1).truncationMode(.middle)
            if let c = controls {
                chipButton("chevron.left", "Move \(m) earlier", disabled: c.first) { c.move(-1) }
                chipButton("chevron.right", "Move \(m) later", disabled: c.last) { c.move(1) }
                chipButton("xmark", "Remove \(m)", disabled: c.remove == nil) { c.remove?() }
            }
        }
        .padding(.leading, 8).padding(.trailing, controls == nil ? 8 : 4).frame(height: 24)
        .background(Ink.sheet, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Ink.border))
        .help(healthTip(m))
    }

    private func chipButton(_ symbol: String, _ label: String, disabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 8, weight: .bold)).foregroundStyle(Ink.muted)
                .frame(width: 14, height: 18)
        }
        .buttonStyle(.plain).disabled(disabled || model.delegateBusy != nil).opacity(disabled ? 0.3 : 1)
        .accessibilityLabel(label)
    }

    /// One ordered list, by day or at night. `grey` shows the models without controls.
    private func modelList(_ t: Delegates.TierStatus, night: Bool) -> some View {
        let models = state?.models ?? []
        let standard = state?.tiers.first { $0.tier == .standard }
        let followsStandard = t.tier != .standard && t.models.isEmpty
        let standardDay = standard.map { $0.models.isEmpty ? ($0.model ?? state?.defaultModel).map { [$0] } ?? [] : $0.models } ?? []
        let ownDay = t.tier == .standard && t.models.isEmpty ? standardDay : t.models
        let hasOwn = t.tier == .standard || !t.models.isEmpty
        let list = night ? t.nightModels : (followsStandard ? standardDay : ownDay)
        let grey = night ? !hasOwn : followsStandard
        let mine = grey ? [] : list
        func setDay(_ l: [String], _ done: String) {
            if l.isEmpty && t.tier != .standard {
                model.delegate(done: "\(t.title) now follows Standard.") { try $0.setTier(t.tier, useStandard: true); return nil }
            } else {
                model.delegate(done: done) { try $0.setTier(t.tier, models: l); return nil }
            }
        }
        func setNight(_ l: [String], _ done: String) {
            model.delegate(done: done) {
                if l.isEmpty { try $0.setTier(t.tier, clearNight: true) } else { try $0.setTier(t.tier, night: l) }
                return nil
            }
        }
        func apply(_ l: [String], _ done: String) { night ? setNight(l, done) : setDay(l, done) }
        func moved(_ i: Int, _ by: Int) -> [String] { var c = list; c.swapAt(i, i + by); return c }
        return VStack(alignment: .leading, spacing: 4) {
            Text(night ? "At night" : "By day").font(TypeScale.meta).foregroundStyle(Ink.faint)
            FlowRow(spacing: 6) {
                ForEach(Array(list.enumerated()), id: \.offset) { i, m in
                    modelChip(m, controls: grey ? nil : (
                        move: { by in apply(moved(i, by), "Order changed for \(t.title).") },
                        remove: (!night && t.tier == .standard && list.count <= 1) ? nil : {
                            apply(list.filter { $0 != m }, "\(m) removed from \(t.title).")
                        },
                        first: i == 0, last: i == list.count - 1
                    ))
                }
                if list.isEmpty {
                    Text(night && !hasOwn ? "Give this tier its own models first" : "None")
                        .font(TypeScale.meta).foregroundStyle(Ink.faint)
                }
                if !(night && !hasOwn) {
                    Dropdown(title: "Add model", look: .chip, help: night ? "Add a model for the night window" : "Add a model") {
                        let free = models.filter { !mine.contains($0) }
                        if free.isEmpty { return [.note(models.isEmpty ? "Add a provider with models first." : "Every model is already in the list.")] }
                        return free.map { m in .action(m) { apply(mine + [m], "\(t.title) now uses \(m)\(night ? " at night" : "").") } }
                    }
                }
                if !night && t.tier != .standard && !followsStandard {
                    Button("Use Standard's models") { setDay([], "") }
                        .buttonStyle(.plain).font(TypeScale.meta.weight(.medium)).foregroundStyle(Ink.data)
                        .disabled(model.delegateBusy != nil)
                }
            }
        }
        .opacity(grey ? 0.55 : 1)
    }

    private func tierRow(_ t: Delegates.TierStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(t.title).font(TypeScale.bodyStrong).foregroundStyle(Ink.text)
                Text(t.useFor).font(TypeScale.meta).foregroundStyle(Ink.faint)
                Spacer()
                if let now = t.currentModel { Text("Now: \(now)").font(TypeScale.meta).foregroundStyle(Ink.muted) }
            }
            modelList(t, night: false)
            modelList(t, night: true)
            labeled("Or a Claude subagent") {
                Dropdown(title: t.claude.map { $0.rawValue.capitalized } ?? "None", look: .chip) {
                    var items: [DropdownItem] = [
                        .action("None", checked: t.claude == nil) {
                            model.delegate(done: "No Claude subagent for \(t.title).") { try $0.setTier(t.tier, clearClaude: true); return nil }
                        }
                    ]
                    items += Delegates.ClaudeModel.allCases.map { c in
                        .action(c.rawValue.capitalized, checked: c == t.claude) {
                            model.delegate(done: "\(t.title) can use a \(c.rawValue.capitalized) subagent.") { try $0.setTier(t.tier, claude: c); return nil }
                        }
                    }
                    return items
                }
            }
        }
    }

    private func labeled<V: View>(_ label: String, @ViewBuilder _ content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(TypeScale.meta).foregroundStyle(Ink.faint)
            content()
        }
    }

    // MARK: Let Claude delegate

    private static let frequencyHelp: [Delegates.Frequency: String] = [
        .rarely: "Only for large, clearly bounded jobs.",
        .balanced: "For bulk reading, first-pass reviews and drafts.",
        .often: "Whenever a chunk of work can be handed off.",
    ]

    private var instructionsPanel: some View {
        let frequency = state?.frequency ?? .balanced
        return Panel {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Let Claude delegate").font(TypeScale.section).foregroundStyle(Ink.text)
                    Text("Adds a short, marked section to your global CLAUDE.md for every account. Turning it off removes it; a backup is kept.")
                        .font(TypeScale.meta).foregroundStyle(Ink.faint)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { state?.instructions ?? false },
                    set: { on in
                        model.delegate(done: on ? "Claude can now delegate." : "Claude no longer gets the delegate instructions.") {
                            let d = $0
                            _ = on ? try d.enableInstructions() : try d.disableInstructions()
                            return nil
                        }
                    }
                ))
                .toggleStyle(.switch).controlSize(.small).labelsHidden()
            }
            if state?.instructionsConflict == true {
                Notice(icon: "exclamationmark.triangle.fill", tone: .warning,
                       text: "Your CLAUDE.md also has its own delegation section; keep one of them.")
            }
            HStack(spacing: 10) {
                Text("How often").font(TypeScale.body).foregroundStyle(Ink.text)
                Segmented(
                    options: [(Delegates.Frequency.rarely, "Rarely"), (.balanced, "Balanced"), (.often, "Often")],
                    selection: Binding(
                        get: { frequency },
                        set: { f in model.delegate(done: "Claude will delegate \(f.rawValue).") { try $0.setFrequency(f); return nil } }
                    )
                )
                Text(Self.frequencyHelp[frequency] ?? "").font(TypeScale.meta).foregroundStyle(Ink.faint)
                Spacer(minLength: 0)
            }
            Button {
                withAnimation(.easeOut(duration: 0.15)) { showPreview.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: showPreview ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold))
                    Text("Show what it adds")
                }
                .font(TypeScale.meta.weight(.medium)).foregroundStyle(Ink.data)
            }
            .buttonStyle(.plain)
            if showPreview {
                ScrollView {
                    Text(state?.instructionsPreview ?? "")
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.muted)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(height: 180)
                .background(Ink.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    // MARK: Providers

    @ViewBuilder private var providersSection: some View {
        let providers = state?.providers ?? []
        SectionHeader(title: "Providers", font: TypeScale.section) {
            Button(adding ? "Close" : "Add provider") { withAnimation(.easeOut(duration: 0.15)) { adding.toggle() } }
                .buttonStyle(QuietButtonStyle())
        }
        if adding { addPanel }
        if providers.isEmpty && !adding {
            Notice(icon: "info.circle.fill", tone: .neutral, text: "No providers yet. Use Add provider to connect one.")
        }
        ForEach(providers, id: \.name) { p in
            Panel(padding: 14) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.name).font(TypeScale.bodyStrong).foregroundStyle(Ink.text)
                        Text("\(p.kind == .openai ? "OpenAI-compatible" : "Anthropic-compatible") · \(p.baseURL)")
                            .font(TypeScale.meta).foregroundStyle(Ink.faint).lineLimit(1).truncationMode(.middle)
                            .textSelection(.enabled)
                        Text(p.models.isEmpty ? "No models" : p.models.joined(separator: ", "))
                            .font(TypeScale.meta).foregroundStyle(Ink.muted).textSelection(.enabled)
                    }
                    Spacer()
                    Pill(text: p.hasKey ? "Key set" : "No key", tone: p.hasKey ? .positive : .warning)
                    Button("Set key") { keying = keying == p.name ? nil : p.name; key = ""; editing = nil }
                        .buttonStyle(QuietButtonStyle())
                    Button("Models") { editing = editing == p.name ? nil : p.name; editText = p.models.joined(separator: ", "); keying = nil; key = "" }
                        .buttonStyle(QuietButtonStyle())
                    Button("Remove") {
                        model.delegate(done: "Removed \(p.name).") { try $0.removeProvider(p.name); return nil }
                    }
                    .buttonStyle(QuietButtonStyle(tone: .negative))
                }
                if keying == p.name {
                    HStack(spacing: 8) {
                        SecureField("key for \(p.name)", text: $key, onCommit: { saveKey(p.name) }).textFieldStyle(.spillover)
                        Button("Save") { saveKey(p.name) }.buttonStyle(PrimaryButtonStyle())
                            .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button("Cancel") { keying = nil; key = "" }.buttonStyle(QuietButtonStyle())
                    }
                }
                if editing == p.name {
                    HStack(spacing: 8) {
                        TextField("model-a, model-b", text: $editText, onCommit: { saveModels(p.name) }).textFieldStyle(.spillover)
                        Button("Save") { saveModels(p.name) }.buttonStyle(PrimaryButtonStyle())
                        Button("Cancel") { editing = nil }.buttonStyle(QuietButtonStyle())
                    }
                }
            }
        }
    }

    private func parse(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private func saveKey(_ provider: String) {
        let k = key
        key = ""
        keying = nil
        guard !k.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        model.delegate(done: "Key saved for \(provider).") { try $0.setKey(provider, key: k); return nil }
    }

    private func saveModels(_ provider: String) {
        let list = parse(editText)
        editing = nil
        model.delegate(done: "Models updated for \(provider).") { try $0.setModels(provider, list); return nil }
    }

    private var addPanel: some View {
        Panel {
            Text("Add a provider").font(TypeScale.bodyStrong).foregroundStyle(Ink.text)
            HStack(spacing: 8) {
                TextField("name, e.g. model-studio", text: $name).textFieldStyle(.spillover).frame(width: 180)
                Dropdown(title: kind == .openai ? "OpenAI-compatible" : "Anthropic-compatible", look: .chip) {
                    [
                        .action("OpenAI-compatible", checked: kind == .openai) { kind = .openai },
                        .action("Anthropic-compatible", checked: kind == .anthropic) { kind = .anthropic },
                    ]
                }
                TextField("https://example.com/v1", text: $address).textFieldStyle(.spillover)
            }
            HStack(spacing: 8) {
                TextField("models, comma separated", text: $modelsText, onCommit: add).textFieldStyle(.spillover)
                Button("Add", action: add).buttonStyle(PrimaryButtonStyle())
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack(spacing: 8) {
                if let preset = Delegates.presets.first {
                    Button("Use the \(preset.title) preset") {
                        kind = preset.kind
                        address = preset.baseURL
                        if name.isEmpty { name = preset.id }
                    }
                    .buttonStyle(QuietButtonStyle())
                }
                Text("Set the key after adding. It is kept in an owner-only file and never shown again.")
                    .font(TypeScale.meta).foregroundStyle(Ink.faint)
            }
        }
    }

    private func add() {
        let n = name.trimmingCharacters(in: .whitespaces), a = address.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !a.isEmpty else { return }
        let k = kind, list = parse(modelsText)
        model.delegate(done: "Added \(n). Set its key next.") { try $0.addProvider(name: n, kind: k, baseURL: a, models: list); return nil }
        name = ""
        address = ""
        modelsText = ""
        adding = false
    }

    // MARK: Usage

    private var usagePanel: some View {
        let days = state?.usageByDay ?? []
        let rows = state?.usageByModel ?? []
        let peak = max(days.map(\.requests).max() ?? 0, 1)
        return Panel {
            Text("Usage, last 7 days").font(TypeScale.section).foregroundStyle(Ink.text)
            if rows.isEmpty && (state?.usage7Days.requests ?? 0) == 0 {
                Text("No delegated requests in the last 7 days.").font(TypeScale.body).foregroundStyle(Ink.muted)
            } else {
                HStack(alignment: .bottom, spacing: 8) {
                    ForEach(days, id: \.day) { d in
                        VStack(spacing: 4) {
                            Text("\(d.requests)").font(TypeScale.meta.monospacedDigit()).foregroundStyle(Ink.muted)
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(Ink.data)
                                .frame(height: max(d.requests == 0 ? 2 : 4, 70 * CGFloat(d.requests) / CGFloat(peak)))
                                .opacity(d.requests == 0 ? 0.25 : 1)
                            Text(String(d.day.suffix(5))).font(TypeScale.meta).foregroundStyle(Ink.faint)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 110, alignment: .bottom)
                Rule()
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                    GridRow {
                        ForEach(["Model", "Requests", "Failures", "Tokens in", "Tokens out"], id: \.self) { h in
                            Text(h).font(TypeScale.metaStrong).foregroundStyle(Ink.muted)
                                .gridColumnAlignment(h == "Model" ? .leading : .trailing)
                        }
                    }
                    ForEach(rows, id: \.model) { r in
                        GridRow {
                            Text(r.model).font(TypeScale.body).foregroundStyle(Ink.text).lineLimit(1).truncationMode(.middle)
                            cell("\(r.requests)")
                            cell("\(r.failures)", tone: r.failures > 0 ? .warning : .neutral)
                            cell(Fmt.tokens(r.inputTokens))
                            cell(Fmt.tokens(r.outputTokens))
                        }
                    }
                }
            }
        }
    }

    private func cell(_ text: String, tone: Tone = .neutral) -> some View {
        Text(text).font(TypeScale.body.monospacedDigit())
            .foregroundStyle(tone == .neutral ? Ink.text : Ink.tone(tone))
    }
}

/// Items in a row that wraps onto the next line when it runs out of width.
private struct FlowRow: Layout {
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
