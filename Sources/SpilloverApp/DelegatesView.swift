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

    private var state: Delegates.State? { model.delegateState }

    var body: some View {
        Page(
            title: "Delegates",
            subtitle: "Hand bounded work (bulk reading, first-pass reviews, drafts, mechanical edits) to models on other providers, so it runs off your Claude limits. Claude starts them with spillover delegate."
        ) {
            Panel {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Let Claude delegate").font(TypeScale.bodyStrong).foregroundStyle(Ink.text)
                        Text("Adds a short, marked section to your global CLAUDE.md for every account; turning it off removes it. A backup is kept.")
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
            }

            gatewayPanel
            modelsPanel
            providersSection
            addPanel
            usagePanel
        }
        .onAppear { model.refreshDelegate() }
    }

    // MARK: Gateway

    private var gatewayText: String {
        guard let s = state else { return "Not installed" }
        if !s.gatewayInstalled { return "Not installed" }
        return s.gatewayRunning ? "Running on port \(s.port)" : "Stopped"
    }

    private var gatewayPanel: some View {
        let busy = model.delegateBusy
        return Panel {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Gateway").font(TypeScale.section).foregroundStyle(Ink.text)
                    Text(busy ?? gatewayText).font(TypeScale.meta).foregroundStyle(Ink.faint)
                }
                Spacer()
                if let checkResult { Pill(text: checkResult, tone: checkResult.hasPrefix("ok") ? .positive : .negative) }
                if state?.gatewayInstalled != true {
                    Button("Install") {
                        checkResult = nil
                        model.delegate(done: "Gateway installed.", busy: "Installing the gateway. This can take a few minutes.") {
                            try $0.installGateway()
                            return nil
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle()).disabled(busy != nil)
                } else {
                    Button("Start") {
                        model.delegate(done: "Gateway started.", busy: "Starting the gateway.") { _ = try $0.startGateway(); return nil }
                    }
                    .buttonStyle(QuietButtonStyle()).disabled(busy != nil || state?.gatewayRunning == true)
                    Button("Stop") {
                        checkResult = nil
                        model.delegate(done: "Gateway stopped.", busy: "Stopping the gateway.") { _ = $0.stopGateway(); return nil }
                    }
                    .buttonStyle(QuietButtonStyle()).disabled(busy != nil || state?.gatewayRunning != true)
                    Button("Check") { check() }
                        .buttonStyle(QuietButtonStyle()).disabled(busy != nil || state?.gatewayRunning != true)
                }
            }
        }
    }

    private func check() {
        checkResult = nil
        model.delegateBusy = "Checking the gateway."
        let env = model.env
        Task.detached(priority: .userInitiated) {
            let r = Delegates(env: env).checkGateway()
            await MainActor.run {
                model.delegateBusy = nil
                checkResult = r.ok ? "ok: \(r.model)" : "failed: \(r.model)"
            }
        }
    }

    // MARK: Models

    private var modelsPanel: some View {
        let models = state?.models ?? []
        let day = state?.defaultModel
        let night = state?.nightModel
        return Panel {
            Text("Models").font(TypeScale.section).foregroundStyle(Ink.text)
            HStack(spacing: 10) {
                Text("In use now").font(TypeScale.body).foregroundStyle(Ink.muted)
                Spacer()
                Text(state?.currentModel ?? "None yet").font(TypeScale.bodyStrong).foregroundStyle(Ink.text)
            }
            Rule()
            HStack(spacing: 10) {
                Text("Default model").font(TypeScale.body).foregroundStyle(Ink.text)
                Spacer()
                Dropdown(title: day ?? "Choose a model", help: "The model delegates use by day") {
                    models.isEmpty
                        ? [.note("Add a provider with models first.")]
                        : models.map { m in
                            .action(m, checked: m == day) {
                                model.delegate(done: "Default model is now \(m).") { try $0.setDefault(m); return nil }
                            }
                        }
                }
            }
            HStack(spacing: 10) {
                Text("Night model").font(TypeScale.body).foregroundStyle(Ink.text)
                Spacer()
                Dropdown(title: night ?? "Same all day", help: "The model delegates use in the night window") {
                    guard let day else { return [.note("Choose a default model first.")] }
                    var items: [DropdownItem] = [
                        .action("Same all day", checked: night == nil) {
                            model.delegate(done: "Same model all day.") { try $0.setDefault(day, clearNight: true); return nil }
                        }
                    ]
                    items += models.map { m in
                        .action(m, checked: m == night) {
                            model.delegate(done: "Night model is now \(m).") { try $0.setDefault(day, night: m); return nil }
                        }
                    }
                    return items
                }
            }
            HStack(spacing: 10) {
                Text("Night window").font(TypeScale.body).foregroundStyle(Ink.text)
                Spacer()
                Text("\(state?.nightStart ?? "17:00")\u{2013}\(state?.nightEnd ?? "03:00")")
                    .font(TypeScale.body).foregroundStyle(Ink.muted)
            }
        }
    }

    // MARK: Providers

    @ViewBuilder private var providersSection: some View {
        let providers = state?.providers ?? []
        if providers.isEmpty {
            Notice(icon: "info.circle.fill", tone: .neutral, text: "No providers yet. Add one below, or take in an existing LiteLLM gateway folder with `spillover delegate import <folder>`.")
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

    // MARK: Add

    private var addPanel: some View {
        Panel {
            Text("Add a provider").font(TypeScale.section).foregroundStyle(Ink.text)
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
    }

    // MARK: Usage

    private var usagePanel: some View {
        Panel {
            Text("Usage").font(TypeScale.section).foregroundStyle(Ink.text)
            totals("Today", state?.usageToday)
            Rule()
            totals("Last 7 days", state?.usage7Days)
        }
    }

    private func totals(_ label: String, _ t: Delegates.Totals?) -> some View {
        let requests = t?.requests ?? 0, failures = t?.failures ?? 0
        let input = t?.inputTokens ?? 0, output = t?.outputTokens ?? 0
        return HStack(spacing: 18) {
            Text(label).font(TypeScale.bodyStrong).foregroundStyle(Ink.text).frame(width: 100, alignment: .leading)
            stat("Requests", "\(requests)")
            stat("Failures", "\(failures)")
            stat("Input tokens", Fmt.tokens(input))
            stat("Output tokens", Fmt.tokens(output))
            Spacer()
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(TypeScale.bodyStrong).foregroundStyle(Ink.text)
            Text(label).font(TypeScale.meta).foregroundStyle(Ink.faint)
        }
    }
}
