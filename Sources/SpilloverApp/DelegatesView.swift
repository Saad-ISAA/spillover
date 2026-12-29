import AppKit
import SwiftUI
import SpilloverCore

/// Delegates: bounded work handed to models on other providers, through a local gateway, so it
/// runs off the Claude limits. Keys go to an owner-only file and are never shown again.
/// A status strip over four tabs: Routing, Providers, Claude's instructions and Gateway. Usage of
/// the delegates lives on the Usage page.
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
    @State private var checkingModel: String?
    @State private var adding = false
    @State private var nightStart = ""
    @State private var nightEnd = ""
    @State private var gateway: Delegates.GatewayStatus?
    @State private var gatewayVersion: String?
    @State private var logText = ""
    @State private var importing: (server: String, file: String)?
    @State private var templateName = ""
    @State private var templateKind = Delegates.MediaKind.image

    private var state: Delegates.State? { model.delegateState }

    var body: some View {
        Page(
            title: "Delegates",
            subtitle: "Hand bounded work to models on other providers, so it runs off your Claude limits."
        ) {
            headerActions
        } content: {
            statusStrip
            PageTabs(options: DelegatesTab.allCases.map { ($0, $0.title) }, selection: $model.delegatesTab)
            switch model.delegatesTab {
            case .routing: routingTab
            case .media: DelegatesMediaTab()
            case .providers: providersTab
            case .instructions: instructionsTab
            case .gateway: gatewayTab
            }
        }
        .onAppear {
            model.refreshDelegate()
            loadGateway()
        }
        .onChange(of: state) { _, _ in loadGateway() }
        .task { await autoCheck() }
    }

    // MARK: Header and status strip

    private var gatewayText: String {
        guard let s = state, s.gatewayInstalled else { return "Not installed" }
        return s.gatewayRunning ? "Running" : "Stopped"
    }

    private var gatewayTone: Tone {
        guard let s = state, s.gatewayInstalled else { return .warning }
        return s.gatewayRunning ? .positive : .negative
    }

    private var running: Bool { state?.gatewayRunning == true }

    @ViewBuilder private var headerActions: some View {
        let busy = model.delegateBusy
        HStack(spacing: 6) {
            StatusDot(tone: gatewayTone)
            Text(busy == nil ? gatewayText : "Working…").font(TypeScale.meta.weight(.medium)).foregroundStyle(Ink.text)
        }
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(Ink.wash(gatewayTone), in: Capsule())
        .help(busy ?? "Gateway \(gatewayText.lowercased())")
        if state?.gatewayInstalled != true {
            Button("Install", action: install).buttonStyle(QuietButtonStyle()).disabled(busy != nil || state == nil)
        } else if running {
            Button("Stop", action: stop).buttonStyle(QuietButtonStyle()).disabled(busy != nil)
        } else {
            Button("Start", action: start).buttonStyle(QuietButtonStyle()).disabled(busy != nil)
        }
        Button(checking ? "Checking…" : "Check models") { check() }
            .buttonStyle(QuietButtonStyle()).disabled(busy != nil || checking || !running)
    }

    private func install() {
        checkResult = nil
        model.delegate(done: "Gateway installed.", busy: "Installing the gateway. This can take a few minutes.") {
            try $0.setUpGateway()
            return nil
        }
    }

    private func start() {
        model.delegate(done: "Gateway started.", busy: "Starting the gateway.") { _ = try $0.startGateway(); return nil }
    }

    private func stop() {
        checkResult = nil
        model.delegate(done: "Gateway stopped.", busy: "Stopping the gateway.") { _ = $0.stopGateway(); return nil }
    }

    private func restart() {
        checkResult = nil
        model.delegate(done: "Gateway restarted.", busy: "Restarting the gateway.") {
            try $0.restartGateway()
            return nil
        }
    }

    /// The models any tier can use, in tier order, each once.
    private var tierModels: [String] {
        var seen: [String] = []
        for t in state?.tiers ?? [] {
            for m in t.models + t.nightModels + [t.currentModel].compactMap({ $0 }) where !seen.contains(m) { seen.append(m) }
        }
        return seen
    }

    private var lastCheckLine: String? {
        if let checkResult { return checkResult }
        guard let last = state?.modelHealth.map(\.checkedAt).max(), last > 0 else { return nil }
        return "Checked \(Fmt.relative(Date(timeIntervalSince1970: last), now: model.now))"
    }

    private var statusStrip: some View {
        let models = state?.models ?? []
        let working = models.filter { health($0)?.ok == true }
        let failing = models.filter { health($0)?.ok == false }
        let unchecked = models.count - working.count - failing.count
        let standard = state?.tiers.first { $0.tier == .standard }
        let today = state?.usageToday
        return HStack(alignment: .top, spacing: 12) {
            StatTile(
                label: "Gateway", value: state == nil ? nil : (model.delegateBusy == nil ? gatewayText : "Working…"),
                sub: model.delegateBusy ?? ([running ? "port \(state?.port ?? Delegates.port)" : nil, lastCheckLine]
                    .compactMap { $0 }.joined(separator: " · ")),
                tone: gatewayTone, icon: "circle.fill", tintsValue: false, compact: true)
            StatTile(
                label: "Working models", value: state == nil ? nil : (models.isEmpty ? "None" : "\(working.count) of \(models.count)"),
                sub: checking && checkingModel == nil ? "Checking \(models.count) models…"
                    : !failing.isEmpty ? "\(Fmt.list(failing)) not answering"
                    : (unchecked > 0 ? "\(unchecked) not checked yet" : (models.isEmpty ? "add a provider first" : "all answering")),
                subTone: failing.isEmpty ? .neutral : .negative, subIcon: failing.isEmpty ? nil : "exclamationmark.triangle.fill")
            StatTile(
                label: "Requests today", value: today.map { "\($0.requests)" },
                sub: (today?.failures ?? 0) > 0 ? "\(today?.failures ?? 0) failed" : nil,
                link: .init(title: "See usage") {
                    model.usageTab = .delegated
                    model.selectedSection = .usage
                })
            StatTile(
                label: "Model in use now", value: state == nil ? nil : (standard?.currentModel ?? state?.currentModel ?? "None yet"),
                sub: "Standard tier", compact: true)
        }
    }

    /// Checks every model the gateway serves (six at a time) off the main thread, then reads the state.
    private func check(_ only: [String]? = nil, silent: Bool = false) {
        guard !checking else { return }
        checking = true
        checkingModel = only?.first
        if !silent { checkResult = nil }
        let env = model.env
        Task.detached(priority: .userInitiated) {
            let results = Delegates(env: env).checkModels(only)
            await MainActor.run {
                checking = false
                checkingModel = nil
                if only == nil {
                    checkResult = results.isEmpty ? (silent ? checkResult : "Check failed")
                        : "\(results.values.filter(\.ok).count) of \(results.count) models answering"
                }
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

    // MARK: Health

    private func health(_ m: String) -> Delegates.ModelHealthStatus? { state?.modelHealth.first { $0.model == m } }

    private func modelChip(_ m: String, controls: (move: (Int) -> Void, remove: (() -> Void)?, first: Bool, last: Bool)?) -> some View {
        HStack(spacing: 5) {
            ModelHealthDot(state: state, model: m)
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
        .help(ModelHealthDot.tip(state: state, model: m))
    }

    private func chipButton(_ symbol: String, _ label: String, disabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 8, weight: .bold)).foregroundStyle(Ink.muted)
                .frame(width: 14, height: 18)
        }
        .buttonStyle(.plain).disabled(disabled || model.delegateBusy != nil).opacity(disabled ? 0.3 : 1)
        .accessibilityLabel(label)
    }

    // MARK: Routing

    @ViewBuilder private var routingTab: some View {
        Text("Each kind of work tries its models in order, by day and inside the night window. A model that does not answer is skipped for the next one.")
            .font(TypeScale.body).foregroundStyle(Ink.muted)
            .fixedSize(horizontal: false, vertical: true)
        if (state?.models ?? []).isEmpty {
            Notice(icon: "info.circle.fill", tone: .neutral, text: "Add a provider with models first.") {
                Button("Providers") { model.delegatesTab = .providers }.buttonStyle(LinkButtonStyle())
            }
        }
        claudeAccountsPanel
        ForEach(state?.tiers ?? [], id: \.tier) { t in tierCard(t) }
        nightWindow
    }

    /// The owner's signed-in Claude accounts: each off until switched on, used first while under its cap.
    private var claudeAccountsPanel: some View {
        let accounts = state?.claudeAccounts ?? []
        return Panel(padding: 18) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Claude accounts").font(TypeScale.section).foregroundStyle(Ink.text)
                Text("Switched-on accounts take delegated runs first, on the tier's Claude model (Quick: Haiku, Standard and Heavy: Sonnet), the one with the most limit left. Past its cap, or with its limit not known, an account is skipped and runs go to the providers.")
                    .font(TypeScale.meta).foregroundStyle(Ink.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if accounts.isEmpty {
                Text("No account is signed in to Claude yet.").font(TypeScale.body).foregroundStyle(Ink.muted)
            }
            ForEach(accounts, id: \.id) { a in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.name).font(TypeScale.bodyStrong).foregroundStyle(Ink.text).lineLimit(1)
                        Text(accountLine(a)).font(TypeScale.meta).foregroundStyle(a.on && !a.available ? Ink.muted : Ink.faint).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Dropdown(title: "Cap \(Int(a.cap.rounded()))%", look: .chip, help: "Stop using this account past this much of its limit") {
                        [50, 60, 70, 80, 90].map { pct -> DropdownItem in
                            .action("\(pct)%", checked: Int(a.cap.rounded()) == pct) {
                                model.delegate(done: "\(a.name) is used up to \(pct)% of its limit.") {
                                    try $0.claudeAccounts.setCap(a.id, percent: Double(pct))
                                    return nil
                                }
                            }
                        }
                    }
                    Toggle(isOn: Binding(
                        get: { a.on },
                        set: { on in
                            model.delegate(done: on ? "Delegated runs may use \(a.name)." : "Delegated runs no longer use \(a.name).") {
                                try $0.claudeAccounts.set(a.id, on: on)
                                return nil
                            }
                        }
                    )) {
                        Text("Use \(a.name) for delegated runs")
                    }
                    .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                    .disabled(model.delegateBusy != nil)
                }
            }
        }
    }

    private func accountLine(_ a: Delegates.ClaudeAccounts.Status) -> String {
        let used = a.used.map { "\(Int($0.rounded()))% used" } ?? "Limit not known"
        let runs = a.runs7Days == 0 ? "no runs this week" : "\(a.runs7Days) run\(a.runs7Days == 1 ? "" : "s") this week"
        if !a.on { return "Off · \(used) · \(runs)" }
        return (a.available ? "Available" : a.why) + " · \(runs)"
    }

    private func standardDay() -> [String] {
        guard let standard = state?.tiers.first(where: { $0.tier == .standard }) else { return [] }
        return standard.models.isEmpty ? (standard.model ?? state?.defaultModel).map { [$0] } ?? [] : standard.models
    }

    private func followsStandard(_ t: Delegates.TierStatus) -> Bool { t.tier != .standard && t.models.isEmpty }

    /// One ordered list, by day or at night. Greyed, without controls, when it is inherited.
    private func modelList(_ t: Delegates.TierStatus, night: Bool) -> some View {
        let models = state?.models ?? []
        let follows = followsStandard(t)
        let standardDay = self.standardDay()
        let hasOwn = !follows
        let list = night ? t.nightModels : (follows || t.tier == .standard && t.models.isEmpty ? standardDay : t.models)
        let grey = night ? !hasOwn : follows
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
        return VStack(alignment: .leading, spacing: 6) {
            Text(night ? "At night" : "By day").font(TypeScale.metaStrong).foregroundStyle(Ink.muted)
            FlowRow(spacing: 6) {
                ForEach(Array(list.enumerated()), id: \.offset) { i, m in
                    modelChip(m, controls: grey ? nil : (
                        move: { by in apply(moved(i, by), "Order changed for \(t.title).") },
                        remove: (!night && t.tier == .standard && list.count <= 1) ? nil : {
                            apply(list.filter { $0 != m }, "\(m) removed from \(t.title).")
                        },
                        first: i == 0, last: i == list.count - 1
                    ))
                    .opacity(grey ? 0.55 : 1)
                }
                if list.isEmpty {
                    Text(night && !hasOwn ? "Uses Standard's night models" : (night ? "Same as by day" : "None"))
                        .font(TypeScale.meta).foregroundStyle(Ink.faint).frame(height: 24)
                }
                if !grey {
                    Dropdown(title: "Add model", look: .chip, help: night ? "Add a model for the night window" : "Add a model") {
                        let free = models.filter { !mine.contains($0) }
                        if free.isEmpty { return [.note(models.isEmpty ? "Add a provider with models first." : "Every model is already in the list.")] }
                        return free.map { m in .action(m) { apply(mine + [m], "\(t.title) now uses \(m)\(night ? " at night" : "").") } }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func tierCard(_ t: Delegates.TierStatus) -> some View {
        let follows = followsStandard(t)
        return Panel(padding: 18) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(t.title).font(TypeScale.section).foregroundStyle(Ink.text)
                Text(t.useFor).font(TypeScale.meta).foregroundStyle(Ink.faint).lineLimit(1)
                Spacer(minLength: 8)
                if let now = t.currentModel {
                    HStack(spacing: 5) {
                        Text("Now:").foregroundStyle(Ink.muted)
                        ModelHealthDot(state: state, model: now)
                        Text(now).foregroundStyle(Ink.text).lineLimit(1)
                    }
                    .font(TypeScale.meta.weight(.medium))
                } else {
                    Text("Now: none").font(TypeScale.meta).foregroundStyle(Ink.faint)
                }
            }
            if t.tier != .standard {
                Toggle(isOn: Binding(
                    get: { follows },
                    set: { on in
                        if on {
                            model.delegate(done: "\(t.title) now follows Standard.") { try $0.setTier(t.tier, useStandard: true); return nil }
                        } else {
                            let own = standardDay()
                            guard !own.isEmpty else { return }
                            model.delegate(done: "\(t.title) has its own models now.") { try $0.setTier(t.tier, models: own); return nil }
                        }
                    }
                )) {
                    Text("Use Standard's models").font(TypeScale.body).foregroundStyle(Ink.text)
                }
                .toggleStyle(.switch).controlSize(.mini)
                .disabled(model.delegateBusy != nil)
            }
            HStack(alignment: .top, spacing: 20) {
                modelList(t, night: false)
                Rectangle().fill(Ink.rule).frame(width: 1)
                modelList(t, night: true)
            }
            .fixedSize(horizontal: false, vertical: true)
            Rule()
            HStack(spacing: 10) {
                Text("Or a Claude subagent").font(TypeScale.body).foregroundStyle(Ink.muted)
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
                Text("Runs on your Claude limits.").font(TypeScale.meta).foregroundStyle(Ink.faint)
                Spacer(minLength: 0)
            }
        }
    }

    private var nightWindow: some View {
        let start = state?.nightStart ?? "17:00", end = state?.nightEnd ?? "03:00"
        let first = standardDay().first
        let changed = (nightStart.isEmpty ? start : nightStart) != start || (nightEnd.isEmpty ? end : nightEnd) != end
        return Panel(padding: 18) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Night window").font(TypeScale.bodyStrong).foregroundStyle(Ink.text)
                    Text("At-night models apply inside it, by this Mac's clock.").font(TypeScale.meta).foregroundStyle(Ink.faint)
                }
                Spacer()
                if first != nil {
                    TextField("17:00", text: Binding(get: { nightStart.isEmpty ? start : nightStart }, set: { nightStart = $0 }))
                        .textFieldStyle(.spillover).frame(width: 64).multilineTextAlignment(.center)
                    Text("to").font(TypeScale.body).foregroundStyle(Ink.muted)
                    TextField("03:00", text: Binding(get: { nightEnd.isEmpty ? end : nightEnd }, set: { nightEnd = $0 }))
                        .textFieldStyle(.spillover).frame(width: 64).multilineTextAlignment(.center)
                    Button("Save") { saveWindow() }.buttonStyle(QuietButtonStyle())
                        .disabled(!changed || model.delegateBusy != nil)
                } else {
                    Text("\(start)\u{2013}\(end)").font(TypeScale.body.monospacedDigit()).foregroundStyle(Ink.text)
                }
            }
        }
    }

    private func saveWindow() {
        guard let first = standardDay().first else { return }
        let s = nightStart.isEmpty ? (state?.nightStart ?? "17:00") : nightStart
        let e = nightEnd.isEmpty ? (state?.nightEnd ?? "03:00") : nightEnd
        model.delegate(done: "Night window is now \(s)\u{2013}\(e).") {
            try $0.setDefault(first, nightStart: s, nightEnd: e)
            return nil
        }
        nightStart = ""
        nightEnd = ""
    }

    // MARK: Providers

    @ViewBuilder private var providersTab: some View {
        let providers = state?.providers ?? []
        HStack(spacing: 8) {
            Text("Each provider is an address, a key and the models it serves.").font(TypeScale.body).foregroundStyle(Ink.muted)
            Spacer()
            Button("Import from a folder…", action: importFolder).buttonStyle(QuietButtonStyle())
                .help("Read providers, models and keys from an existing setup folder")
                .disabled(model.delegateBusy != nil)
            Button(adding ? "Close" : "Add provider") { withAnimation(.easeOut(duration: 0.15)) { adding.toggle() } }
                .buttonStyle(QuietButtonStyle())
        }
        if adding { addPanel }
        if providers.isEmpty && !adding {
            Notice(icon: "info.circle.fill", tone: .neutral, text: "No providers yet. Add one, or import an existing setup.") {
                Button("Add provider") { adding = true }.buttonStyle(LinkButtonStyle())
            }
        }
        ForEach(providers, id: \.name) { p in
            if p.kind == .comfyui { serverCard(p) } else { providerCard(p) }
        }
    }

    /// A ComfyUI server: an address, the workflow templates that run on it (no key, no chat models)
    /// and every model file it has, with what delegates can do with it.
    private func serverCard(_ p: Delegates.ProviderStatus) -> some View {
        let templates = state?.media.templates.filter { $0.provider == p.name } ?? []
        let models = state?.media.comfyModels.filter { $0.provider == p.name } ?? []
        return Panel(padding: 16) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(p.name).font(TypeScale.bodyStrong).foregroundStyle(Ink.text)
                        Pill(text: "Images & video")
                    }
                    Text("ComfyUI server · \(p.baseURL)")
                        .font(TypeScale.meta).foregroundStyle(Ink.faint).lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Spacer()
                Button("Check") {
                    model.delegate(busy: "Checking \(p.name).") { d in
                        guard d.checkServer(p.name) else { throw Delegates.MediaError("\(p.name) did not answer at \(p.baseURL).") }
                        if !templates.isEmpty { d.checkMedia(templates.map(\.ref)) }
                        let found = d.refreshComfyModels(p.name)
                        return "\(p.name) answers: \(Fmt.plural(found.count, "model")), \(found.filter { $0.status == .usable }.count) usable."
                    }
                }
                .buttonStyle(QuietButtonStyle())
                Button("Import workflow…") { chooseWorkflow(for: p.name) }.buttonStyle(QuietButtonStyle())
                Button("Remove") {
                    model.delegate(done: "Removed \(p.name).") { try $0.removeProvider(p.name); return nil }
                }
                .buttonStyle(QuietButtonStyle(tone: .negative))
            }
            FlowRow(spacing: 6) {
                ForEach(templates, id: \.name) { t in
                    HStack(spacing: 6) {
                        Text(t.name).font(TypeScale.body).foregroundStyle(Ink.text).lineLimit(1)
                        Text(t.placeholders.contains("image") ? (t.kind == .image ? "image edit" : "video from image") : t.kind.rawValue)
                            .font(TypeScale.meta).foregroundStyle(Ink.faint)
                    }
                    .padding(.horizontal, 8).frame(height: 24)
                    .background(Ink.sheet, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Ink.border))
                    .help("Placeholders: " + (t.placeholders.isEmpty ? "none" : t.placeholders.joined(separator: ", ")))
                }
                if templates.isEmpty {
                    Text("No workflow templates yet. Export a workflow from ComfyUI with Export (API), then import it.")
                        .font(TypeScale.meta).foregroundStyle(Ink.faint)
                }
            }
            if !models.isEmpty {
                Rule()
                Text("Models on this server. Delegates run only the ticked ones; the rest are never loaded.")
                    .font(TypeScale.meta.weight(.medium)).foregroundStyle(Ink.muted)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(models, id: \.file) { m in modelRow(p.name, m) }
                }
            }
            if let i = importing, i.server == p.name {
                HStack(spacing: 8) {
                    Text(Fmt.shortFolder(i.file)).font(TypeScale.meta).foregroundStyle(Ink.muted).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: 200, alignment: .leading)
                    TextField("template name", text: $templateName, onCommit: saveWorkflow).textFieldStyle(.spillover).frame(width: 180)
                    Segmented(options: [(Delegates.MediaKind.image, "Image"), (.video, "Video")], selection: $templateKind)
                    Button("Save", action: saveWorkflow).buttonStyle(PrimaryButtonStyle())
                        .disabled(templateName.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Cancel") { importing = nil }.buttonStyle(QuietButtonStyle())
                }
                Text("Put {{prompt}} where the text goes; {{width}}, {{height}}, {{seed}}, {{frames}}, {{seconds}} and {{image}} are filled in too.")
                    .font(TypeScale.meta).foregroundStyle(Ink.faint)
            }
        }
    }

    /// One model file: whether delegates may run it (ticked by the person), its status, and the
    /// workflow that runs it (or an Import button for the server's own one).
    private func modelRow(_ server: String, _ m: Delegates.ComfyModel) -> some View {
        let (label, tone): (String, Tone) = {
            if !m.allowed { return ("On the server, not used", .neutral) }
            switch m.status {
            case .usable: return ("Usable · \(m.kind?.rawValue ?? "")", .positive)
            case .importable: return ("Workflow available · \(m.kind?.rawValue ?? "")", .neutral)
            case .unused: return ("Not used by delegates · \(m.family ?? "other")", .neutral)
            case .none: return ("No workflow yet", .warning)
            }
        }()
        let allowed = Binding(
            get: { m.allowed },
            set: { on in
                model.delegate(done: on ? "Delegates may now run \(m.file)." : "Delegates no longer run \(m.file).") {
                    try $0.setAllowed(server, allow: on ? [m.file] : [], disallow: on ? [] : [m.file])
                    return nil
                }
            })
        return HStack(spacing: 8) {
            Toggle("", isOn: allowed).toggleStyle(.checkbox).labelsHidden()
                .help(m.allowed ? "Delegates may run this model" : "Tick to let delegates run this model")
            Text(m.file).font(TypeScale.body).foregroundStyle(m.allowed ? Ink.text : Ink.muted).lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled)
            Pill(text: label, tone: tone)
            Text(m.status == .usable ? m.templates.joined(separator: ", ") : m.official.first ?? "")
                .font(TypeScale.meta).foregroundStyle(Ink.faint).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 8)
            if m.status == .importable, let official = m.official.first {
                Button("Import") {
                    model.delegate(busy: "Importing \(official).") { d in
                        let r = try d.importOfficialWorkflow(server: server, template: official, model: m.file)
                        return "Saved \(r.template.ref). Add it under Images & video." + (r.notes.isEmpty ? "" : " " + r.notes.joined(separator: " "))
                    }
                }
                .buttonStyle(QuietButtonStyle())
                .help("Turn \(official), from \(server)'s own library, into a template for \(m.file)")
            }
        }
    }

    private func chooseWorkflow(for server: String) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.json]
        panel.prompt = "Choose"
        panel.message = "Choose a workflow exported from ComfyUI with Export (API)."
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importing = (server, url.path)
        templateName = url.deletingPathExtension().lastPathComponent.lowercased()
            .map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "-" }.reduce("") { $0 + String($1) }
        templateKind = templateName.contains("video") ? .video : .image
    }

    private func saveWorkflow() {
        guard let i = importing else { return }
        let name = templateName.trimmingCharacters(in: .whitespaces), kind = templateKind
        importing = nil
        model.delegate { d in
            let info = try d.importWorkflow(from: URL(fileURLWithPath: i.file), name: name, kind: kind, server: i.server)
            return "Saved \(info.ref). Add it under Images & video."
                + (info.placeholders.contains("prompt") ? "" : " It has no {{prompt}}, so every run makes the same thing.")
        }
    }

    private func providerCard(_ p: Delegates.ProviderStatus) -> some View {
        Panel(padding: 16) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(p.name).font(TypeScale.bodyStrong).foregroundStyle(Ink.text)
                        Pill(text: p.hasKey ? "Key set" : "No key", tone: p.hasKey ? .positive : .warning)
                    }
                    Text("\(p.kind == .openai ? "OpenAI-compatible" : "Anthropic-compatible") · \(p.baseURL)")
                        .font(TypeScale.meta).foregroundStyle(Ink.faint).lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Spacer()
                Button("Set key") { keying = keying == p.name ? nil : p.name; key = ""; editing = nil }
                    .buttonStyle(QuietButtonStyle())
                Button("Edit models") { editing = editing == p.name ? nil : p.name; editText = p.models.joined(separator: ", "); keying = nil; key = "" }
                    .buttonStyle(QuietButtonStyle())
                Button("Remove") {
                    model.delegate(done: "Removed \(p.name).") { try $0.removeProvider(p.name); return nil }
                }
                .buttonStyle(QuietButtonStyle(tone: .negative))
            }
            FlowRow(spacing: 6) {
                ForEach(p.models, id: \.self) { m in modelChip(m, controls: nil) }
                if p.models.isEmpty { Text("No models").font(TypeScale.meta).foregroundStyle(Ink.faint) }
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

    private func importFolder() {
        guard let folder = model.chooseFolder() else { return }
        model.delegate(busy: "Importing providers.") { d in
            let r = try d.importExisting(from: URL(fileURLWithPath: folder, isDirectory: true))
            if r.providers.isEmpty { return "No providers found in \(Fmt.shortFolder(folder))." }
            return "Imported \(Fmt.plural(r.providers.count, "provider")) and \(Fmt.plural(r.models, "model"))"
                + (r.keys.isEmpty ? "." : ", with keys for \(Fmt.list(r.keys)).")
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
                Dropdown(title: kind == .openai ? "OpenAI-compatible" : kind == .anthropic ? "Anthropic-compatible" : "ComfyUI server", look: .chip) {
                    [
                        .action("OpenAI-compatible", checked: kind == .openai) { kind = .openai },
                        .action("Anthropic-compatible", checked: kind == .anthropic) { kind = .anthropic },
                        .action("ComfyUI server", checked: kind == .comfyui) { kind = .comfyui },
                    ]
                }
                TextField(kind == .comfyui ? "http://host:8188" : "https://example.com/v1", text: $address).textFieldStyle(.spillover)
            }
            HStack(spacing: 8) {
                if kind == .comfyui {
                    Text("Images and video from your own workflows. Import them after adding.").font(TypeScale.meta).foregroundStyle(Ink.faint)
                    Spacer()
                } else {
                    TextField("models, comma separated", text: $modelsText, onCommit: add).textFieldStyle(.spillover)
                }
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
        let k = kind, list = k == .comfyui ? [] : parse(modelsText)
        model.delegate(done: k == .comfyui ? "Added \(n). Import a workflow next." : "Added \(n). Set its key next.") { try $0.addProvider(name: n, kind: k, baseURL: a, models: list); return nil }
        name = ""
        address = ""
        modelsText = ""
        adding = false
    }

    // MARK: Claude's instructions

    private static let frequencyHelp: [Delegates.Frequency: String] = [
        .rarely: "Only for large, clearly bounded jobs.",
        .balanced: "For bulk reading, first-pass reviews and drafts.",
        .often: "Whenever a chunk of work can be handed off.",
    ]

    @ViewBuilder private var instructionsTab: some View {
        let frequency = state?.frequency ?? .balanced
        Panel(padding: 18) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Let Claude delegate").font(TypeScale.section).foregroundStyle(Ink.text)
                    Text("Adds a short, marked section to your global CLAUDE.md for every account. Turning it off removes it; a backup is kept.")
                        .font(TypeScale.meta).foregroundStyle(Ink.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Toggle("Let Claude delegate", isOn: Binding(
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
            Rule()
            HStack(alignment: .center, spacing: 10) {
                Text("How often").font(TypeScale.body).foregroundStyle(Ink.text)
                Segmented(
                    options: [(Delegates.Frequency.rarely, "Rarely"), (.balanced, "Balanced"), (.often, "Often")],
                    selection: Binding(
                        get: { frequency },
                        set: { f in model.delegate(done: "Claude will delegate \(f.rawValue).") { try $0.setFrequency(f); return nil } }
                    )
                )
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 4) {
                ForEach([Delegates.Frequency.rarely, .balanced, .often], id: \.self) { f in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(f.rawValue.capitalized).font(TypeScale.meta.weight(f == frequency ? .semibold : .regular))
                            .foregroundStyle(f == frequency ? Ink.text : Ink.muted)
                            .frame(width: 64, alignment: .leading)
                        Text(Self.frequencyHelp[f] ?? "").font(TypeScale.meta)
                            .foregroundStyle(f == frequency ? Ink.text : Ink.faint)
                    }
                }
            }
        }
        Panel(padding: 18) {
            SectionHeader(title: "What it adds", font: TypeScale.section) {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(state?.instructionsPreview ?? "", forType: .string)
                    model.show(.success, "Copied the delegate section.")
                }
                .buttonStyle(QuietButtonStyle())
                .disabled((state?.instructionsPreview ?? "").isEmpty)
            }
            ScrollView {
                Text(state?.instructionsPreview ?? "")
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.muted)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .frame(height: 300)
            .background(Ink.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    // MARK: Gateway

    private func loadGateway() {
        let env = model.env
        Task.detached(priority: .utility) {
            let d = Delegates(env: env)
            let status = d.gatewayStatus()
            let log = d.logTail(40)
            let version = d.config().litellmVersion
            await MainActor.run {
                gateway = status
                logText = log
                gatewayVersion = version
            }
        }
    }

    @ViewBuilder private var gatewayTab: some View {
        let busy = model.delegateBusy
        let installed = state?.gatewayInstalled == true
        Panel(padding: 18) {
            SectionHeader(title: "Gateway", font: TypeScale.section) {
                HStack(spacing: 6) {
                    Button("Install", action: install).buttonStyle(QuietButtonStyle()).disabled(busy != nil || installed)
                    Button("Start", action: start).buttonStyle(QuietButtonStyle()).disabled(busy != nil || !installed || running)
                    Button("Stop", action: stop).buttonStyle(QuietButtonStyle()).disabled(busy != nil || !running)
                    Button("Restart", action: restart).buttonStyle(QuietButtonStyle()).disabled(busy != nil || !running)
                }
            }
            Text("A local gateway on this Mac passes delegated requests to the providers, with the keys kept out of the chat.")
                .font(TypeScale.meta).foregroundStyle(Ink.faint)
            HStack(spacing: 0) {
                fact("Installed", installed ? (gatewayVersion.map { "LiteLLM \($0)" } ?? "Yes") : "No",
                     tone: installed ? .neutral : .warning)
                fact("Answering", busy != nil ? "Working…" : (gateway?.answering == true ? "Yes" : "No"),
                     tone: gateway?.answering == true ? .positive : .negative)
                fact("Port", "\(gateway?.port ?? state?.port ?? Delegates.port)")
                fact("Process", gateway?.pid.map { "pid \($0)" } ?? "–")
                fact("Up for", gateway?.startedAt.map { Delegates.span(model.now.timeIntervalSince1970 - $0) } ?? "–")
                fact("Kept up by", gateway?.service ?? "Nothing", tone: gateway == nil || gateway?.service != nil ? .neutral : .warning)
            }
            .padding(.vertical, 10)
            .background(Ink.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            if let note = gateway?.serviceNote {
                Text(note).font(TypeScale.meta).foregroundStyle(Ink.muted)
            }
            if let last = gateway?.lastRestart {
                Text("Last restart \(Fmt.relative(Date(timeIntervalSince1970: last.at), now: model.now)): \(last.reason)")
                    .font(TypeScale.meta).foregroundStyle(Ink.muted)
            }
            if let busy {
                Text(busy).font(TypeScale.meta).foregroundStyle(Ink.muted)
            }
        }
        healthTable
        Panel(padding: 18) {
            SectionHeader(title: "Log, last 40 lines", font: TypeScale.section) {
                Button("Refresh") { loadGateway() }.buttonStyle(QuietButtonStyle())
            }
            ScrollView {
                Text(logText.isEmpty ? "The log is empty." : logText)
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(logText.isEmpty ? Ink.faint : Ink.muted)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .frame(height: 220)
            .background(Ink.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private func fact(_ label: String, _ value: String, tone: Tone = .neutral) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(TypeScale.meta).foregroundStyle(Ink.muted)
            HStack(spacing: 5) {
                if tone != .neutral { StatusDot(tone: tone) }
                Text(value).font(TypeScale.bodyStrong).foregroundStyle(Ink.text).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
    }

    private var healthTable: some View {
        let models = state?.models ?? []
        let providers = state?.providers ?? []
        return Panel(padding: 18) {
            SectionHeader(title: "Model health", font: TypeScale.section) {
                Button(checking && checkingModel == nil ? "Checking…" : "Check all") { check() }
                    .buttonStyle(QuietButtonStyle())
                    .disabled(model.delegateBusy != nil || checking || !running)
            }
            if models.isEmpty {
                Text("No models yet. Add a provider first.").font(TypeScale.body).foregroundStyle(Ink.muted)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                    GridRow {
                        ForEach(["Model", "Provider", "Checked", "Result", "Answered by", ""], id: \.self) { h in
                            Text(h).font(TypeScale.metaStrong).foregroundStyle(Ink.muted)
                        }
                    }
                    ForEach(models, id: \.self) { m in
                        let h = health(m)
                        GridRow {
                            Text(m).font(TypeScale.body).foregroundStyle(Ink.text).lineLimit(1).truncationMode(.middle)
                            Text(providers.first { $0.models.contains(m) }?.name ?? "–").font(TypeScale.body).foregroundStyle(Ink.muted)
                            Text(h.map { Fmt.moment(Date(timeIntervalSince1970: $0.checkedAt), now: model.now) } ?? "Never")
                                .font(TypeScale.body.monospacedDigit()).foregroundStyle(h == nil ? Ink.faint : Ink.muted)
                            HStack(spacing: 5) {
                                ModelHealthDot(state: state, model: m)
                                Text(h == nil ? "Not checked" : (h!.ok ? "Answering" : (h!.notServed != nil ? "Not in the gateway" : "Not answering")))
                                    .font(TypeScale.body).foregroundStyle(Ink.text)
                            }
                            Text(h?.answeredBy ?? "–").font(TypeScale.body).foregroundStyle(h?.answeredBy == nil ? Ink.faint : Ink.text)
                            Button(checkingModel == m ? "Checking…" : "Check") { check([m]) }
                                .buttonStyle(QuietButtonStyle())
                                .disabled(model.delegateBusy != nil || checking || !running)
                                .gridColumnAlignment(.trailing)
                        }
                    }
                }
            }
        }
    }
}

/// A model's last check as a dot: answering, not answering, or not checked yet (with a tooltip).
struct ModelHealthDot: View {
    let state: Delegates.State?
    let model: String

    var body: some View {
        let h = state?.modelHealth.first { $0.model == model }
        Circle()
            .fill(h == nil ? Ink.faint : (h!.ok ? Ink.positive : Ink.negative))
            .frame(width: 6, height: 6)
            .help(Self.tip(state: state, model: model))
            .accessibilityLabel(h == nil ? "Not checked" : (h!.ok ? "Answering" : "Not answering"))
    }

    static func tip(state: Delegates.State?, model: String) -> String {
        guard let h = state?.modelHealth.first(where: { $0.model == model }) else { return "Not checked yet" }
        let time = Date(timeIntervalSince1970: h.checkedAt).formatted(date: .omitted, time: .shortened)
        if h.ok { return "Answering, checked \(time)" }
        if let why = h.notServed { return "\(why.prefix(1).uppercased())\(why.dropFirst()), checked \(time)" }
        let by = h.answeredBy.map { " (the gateway used \($0) instead)" } ?? ""
        return "Not answering\(by), checked \(time)"
    }
}
