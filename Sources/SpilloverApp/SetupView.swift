import SwiftUI
import SpilloverCore

struct SetupView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var prefs: Preferences
    @State private var confirmUndo = false
    @State private var replaceTarget: Editor?

    var body: some View {
        Page(
            title: "Setup",
            subtitle: "Connect the tools that start Claude. Every change is backed up and can be undone here."
        ) {
            settingRow(
                "Editors",
                "Sets one user setting, claudeCode.claudeProcessWrapper, so every new Claude chat starts in the account assigned to its folder. Nothing else is touched, and a backup is kept."
            ) {
                let editors = Editor.allCases.filter { model.editorStatus[$0] != .editorNotFound }
                VStack(spacing: 0) {
                    if editors.isEmpty {
                        Text("No VS Code family editor found on this Mac.").font(TypeScale.body).foregroundStyle(Ink.muted)
                    }
                    ForEach(Array(editors.enumerated()), id: \.element) { i, editor in
                        if i > 0 { Rule() }
                        EditorRow(editor: editor, replaceTarget: $replaceTarget)
                    }
                }
                Text("After connecting, start a new Claude chat (or reload the window). Open chats keep their account.")
                    .font(TypeScale.meta)
                    .foregroundStyle(Ink.faint)
            }

            settingRow(
                "Terminals",
                "Adds a small block to ~/.zshrc that puts Spillover's claude first on your PATH, so claude in any terminal, including VS Code's, uses the folder's account."
            ) {
                switchLine("Route claude in new terminal windows", isOn: Binding(get: { model.shellConnected }, set: { model.setShell(connected: $0) }))
            }

            if Herdr(env: model.env).isFound {
                settingRow(
                    "Herdr",
                    "Herdr keeps terminals alive and can type into them. With this on, Spillover reaches chats in Herdr terminals through its hc command: it starts them again there on another account, with their history, and types the resume message. No Accessibility permission is needed for these."
                ) {
                    switchLine("Move and resume chats in Herdr terminals", isOn: Binding(
                        get: { model.autoPolicy.herdr },
                        set: { v in model.updateAutoPolicy { $0.herdr = v } }))
                    Text("New chats in Herdr terminals get an id when they start, so Spillover can find them later. Chats started before this was on keep their account until you start them again.")
                        .font(TypeScale.meta).foregroundStyle(Ink.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            settingRow(
                "Auto",
                "Folders set to Auto stay on one account until it reaches the threshold, then switch to the account with the most room (session and week limits both count). Open chats move after their current reply, with their history; one that had background work running is resumed on the new account to pick that work up again."
            ) {
                AutoSettings()
            }

            settingRow(
                "Keep Mac awake",
                "For Claude sessions that run through the night: between the times you choose, this Mac does not go to sleep, so chats keep working and chats stopped by a limit can be resumed. Only while Spillover runs; a laptop on battery still sleeps when its lid is closed."
            ) {
                AwakeSettings()
            }

            settingRow(
                "MCP logins",
                "Sign in to an MCP server once for this Mac instead of once per account. Spillover runs it through mcp-remote, keeps the sign-in in one place, and gives it to every chat on every account."
            ) {
                McpLoginsSettings()
            }

            settingRow("Limit tracking", "Each account records its limits through its Claude statusline. Your own statusline keeps working.") {
                VStack(spacing: 0) {
                    ForEach(Array(model.profiles.enumerated()), id: \.element.id) { i, p in
                        if i > 0 { Rule() }
                        HStack(spacing: 10) {
                            Monogram(profile: p, size: 20)
                            Text(p.displayName).font(TypeScale.body).foregroundStyle(Ink.text)
                            Spacer()
                            Toggle("", isOn: Binding(get: { model.statuslineOn[p.id] ?? false }, set: { model.setStatusline(p, on: $0) }))
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .labelsHidden()
                        }
                        .padding(.vertical, 8)
                    }
                }
            }

            settingRow("Preferences", "How Spillover behaves on this Mac.") {
                VStack(spacing: 0) {
                    HStack {
                        Text("Appearance").font(TypeScale.body).foregroundStyle(Ink.text)
                        Spacer()
                        Segmented(
                            options: [("system", "System"), ("light", "Light"), ("dark", "Dark")],
                            selection: $prefs.appearance)
                    }
                    .padding(.vertical, 8)
                    Rule()
                    switchLine("Open Spillover at login", isOn: Binding(
                        get: { prefs.openAtLogin },
                        set: { on in
                            do { try prefs.setOpenAtLogin(on) } catch { model.show(.error, error.localizedDescription) }
                        }))
                    .disabled(!Preferences.isBundled)
                    Rule()
                    switchLine("Notify me at 80% and 95% of a limit", isOn: $prefs.notifyNearLimit)
                        .disabled(!Preferences.isBundled)
                    Rule()
                    switchLine("Show the fullest limit next to the menu bar icon", isOn: $prefs.showPercentInMenuBar)
                    Rule()
                    switchLine("Keep Spillover in the Dock when its window is closed", isOn: $prefs.alwaysInDock)
                }
                if !Preferences.isBundled {
                    Text("Login item and notifications need the app bundle (scripts/build-app.sh).")
                        .font(TypeScale.meta)
                        .foregroundStyle(Ink.faint)
                }
            }

            settingRow("Helpers", "Small programs Spillover runs in place of claude.") {
                HStack(spacing: 6) {
                    StatusDot(tone: model.launcherInstalled ? .positive : .neutral)
                    Text(model.launcherInstalled ? "Installed in ~/.spillover/bin" : "Installed automatically when you connect something")
                        .font(TypeScale.body)
                        .foregroundStyle(Ink.text)
                }
                Text("Emergency switch: set SPILLOVER_BYPASS=1 to run Claude without any routing.")
                    .font(TypeScale.meta)
                    .foregroundStyle(Ink.faint)
            }

            settingRow(
                "Undo everything",
                "Restores your editor settings and ~/.zshrc, turns off limit tracking and removes the helpers. Accounts, their logins and folder assignments are kept."
            ) {
                Button("Undo all changes…") { confirmUndo = true }
                    .buttonStyle(QuietButtonStyle(tone: .negative))
            }
        }
        .confirmationDialog("Undo every change Spillover made?", isPresented: $confirmUndo, titleVisibility: .visible) {
            Button("Undo all changes", role: .destructive) { model.uninstallEverything() }
        } message: {
            Text("Editor settings and ~/.zshrc go back to how they were. Accounts and folder assignments stay.")
        }
        .confirmationDialog(
            "Replace the existing wrapper?", isPresented: Binding(get: { replaceTarget != nil }, set: { if !$0 { replaceTarget = nil } }),
            titleVisibility: .visible
        ) {
            Button("Replace (restored when you disconnect)", role: .destructive) {
                if let e = replaceTarget { model.connect(editor: e, force: true) }
                replaceTarget = nil
            }
        } message: {
            Text("Another tool already set claudeCode.claudeProcessWrapper. Spillover will remember it and put it back if you disconnect.")
        }
    }

    /// A settings row: title and description on the left, the controls on the right.
    private func settingRow<C: View>(_ title: String, _ detail: String, @ViewBuilder controls: () -> C) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 32) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(TypeScale.section).foregroundStyle(Ink.text)
                    Text(detail).font(TypeScale.meta).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                }
                .frame(width: 260, alignment: .leading)
                VStack(alignment: .leading, spacing: 10) { controls() }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Ink.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .padding(.bottom, 24)
            Rule()
        }
    }

    private func switchLine(_ label: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(label).font(TypeScale.body).foregroundStyle(Ink.text)
            Spacer()
            Toggle("", isOn: isOn).toggleStyle(.switch).controlSize(.small).labelsHidden()
        }
        .padding(.vertical, 8)
    }
}

private struct EditorRow: View {
    @EnvironmentObject var model: AppModel
    let editor: Editor
    @Binding var replaceTarget: Editor?

    @ViewBuilder
    private var contractLine: some View {
        if let c = model.contracts[editor] {
            switch c.finding {
            case .extensionNotFound:
                Text("Claude extension not installed").font(TypeScale.meta).foregroundStyle(Ink.faint)
            case .wrapperSettingMissing:
                Text("Claude \(c.extensionVersion ?? "") no longer offers the wrapper setting: routing stops")
                    .font(TypeScale.meta).foregroundStyle(Ink.negative)
            default:
                Text("Claude \(c.extensionVersion ?? "") · open chats can move")
                    .font(TypeScale.meta).foregroundStyle(Ink.faint)
            }
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            AppIconView(editor: editor, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(editor.displayName).font(TypeScale.body).foregroundStyle(Ink.text)
                contractLine
            }
            Spacer()
            switch model.editorStatus[editor] ?? .notInstalled {
            case .installed:
                Pill(text: "Connected", tone: .positive)
                Button("Disconnect") { model.disconnect(editor: editor) }.buttonStyle(QuietButtonStyle())
            case .notInstalled:
                Button("Connect") { model.connect(editor: editor) }.buttonStyle(PrimaryButtonStyle())
            case .otherWrapper(let value):
                Pill(text: "Another wrapper set", tone: .warning).help(value)
                Button("Replace…") { replaceTarget = editor }.buttonStyle(QuietButtonStyle())
            case .editorNotFound:
                Text("Not found").font(TypeScale.meta).foregroundStyle(Ink.faint)
            }
        }
        .padding(.vertical, 8)
    }
}

private struct AutoSettings: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let order = model.autoOrder
        VStack(alignment: .leading, spacing: 0) {
            Text("Order when accounts have equal room").font(TypeScale.metaStrong).foregroundStyle(Ink.muted).padding(.bottom, 4)
            ForEach(Array(order.enumerated()), id: \.element.id) { i, p in
                if i > 0 { Rule() }
                HStack(spacing: 10) {
                    Text("\(i + 1)").font(TypeScale.figure(11)).foregroundStyle(Ink.faint).frame(width: 14)
                    Monogram(profile: p, size: 20)
                    Text(p.displayName).font(TypeScale.body).foregroundStyle(Ink.text)
                    Spacer()
                    if model.autoPolicy.unavailable.contains(p.id) {
                        Pill(text: "Not logged in, skipped", tone: .warning)
                    } else if let peak = model.snapshots[p.id]?.peakPercentage(at: model.now) {
                        Text(Fmt.percent(peak)).font(TypeScale.meta.monospacedDigit())
                            .foregroundStyle(model.autoPolicy.isOutOfRoom(model.snapshots[p.id], now: model.now) ? Ink.warning : Ink.faint)
                    }
                    IconButton(systemName: "chevron.up", help: "Prefer \(p.displayName) earlier") { move(i, by: -1) }
                        .disabled(i == 0)
                    IconButton(systemName: "chevron.down", help: "Prefer \(p.displayName) later") { move(i, by: 1) }
                        .disabled(i == order.count - 1)
                }
                .padding(.vertical, 4)
            }
        }
        Rule()
        HStack {
            Text("Move on when an account reaches").font(TypeScale.body).foregroundStyle(Ink.text)
            Spacer()
            Segmented(
                options: [(80, "80%"), (90, "90%"), (95, "95%")],
                selection: Binding(
                    get: { Int(model.autoPolicy.threshold) },
                    set: { v in model.updateAutoPolicy { $0.threshold = Double(v) } }))
        }
        Text("When picking the next account, Auto also skips one forecast to run out within \(Int(model.autoPolicy.runOutMinutes)) minutes.")
            .font(TypeScale.meta).foregroundStyle(Ink.faint)
        HStack {
            Text("Move open chats automatically").font(TypeScale.body).foregroundStyle(Ink.text)
            Spacer()
            Toggle("", isOn: Binding(
                get: { model.autoPolicy.moveOpenChats },
                set: { v in model.updateAutoPolicy { $0.moveOpenChats = v } }))
            .toggleStyle(.switch).controlSize(.small).labelsHidden()
        }
        Text("A moved chat stays in its panel; its next message runs on the new account.")
            .font(TypeScale.meta).foregroundStyle(Ink.faint)
            .fixedSize(horizontal: false, vertical: true)
        Rule()
        HStack {
            Text("Resume chats automatically").font(TypeScale.body).foregroundStyle(Ink.text)
            Spacer()
            Toggle("", isOn: Binding(
                get: { model.autoPolicy.resumeChats },
                set: { model.setResumeChats($0) }))
            .toggleStyle(.switch).controlSize(.small).labelsHidden()
        }
        Text("In every folder: a minute after a chat's usage limit resets (or, in an Auto folder, once another account has room), and right after Auto moves a chat with background work, Spillover types \"please resume all work\" into that chat in its VS Code window (or in its Herdr terminal, with Herdr on). The chat restarts its own subagents and background tasks. It only types into an idle chat with an empty message box, and waits until you have left the keyboard for a moment.")
            .font(TypeScale.meta).foregroundStyle(Ink.faint)
            .fixedSize(horizontal: false, vertical: true)
        if model.autoPolicy.resumeChats && !model.accessibilityAllowed {
            HStack(spacing: 8) {
                Text("Needs permission to type into VS Code: System Settings → Privacy & Security → Accessibility → Spillover. If Spillover is already listed and on, remove it with – and allow it again: macOS ties the permission to each build of the app.")
                    .font(TypeScale.meta).foregroundStyle(Ink.tone(.warning))
                    .fixedSize(horizontal: false, vertical: true)
                Button("Allow…") { ChatSender.requestPermission() }.buttonStyle(QuietButtonStyle(tone: .warning))
            }
        }
    }

    private func move(_ index: Int, by delta: Int) {
        var ids = model.autoOrder.map(\.id)
        let j = index + delta
        guard ids.indices.contains(j) else { return }
        ids.swapAt(index, j)
        model.updateAutoPolicy { $0.order = ids }
    }
}

private struct AwakeSettings: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            line("Keep this Mac awake", isOn: Binding(get: { model.awake.enabled }, set: { v in model.updateAwake { $0.enabled = v } }))
            HStack(spacing: 8) {
                Text("From").font(TypeScale.body).foregroundStyle(Ink.muted)
                DatePicker("", selection: time(\.startMinute), displayedComponents: .hourAndMinute).labelsHidden()
                Text("to").font(TypeScale.body).foregroundStyle(Ink.muted)
                DatePicker("", selection: time(\.endMinute), displayedComponents: .hourAndMinute).labelsHidden()
                Spacer()
            }
            .disabled(!model.awake.enabled)
            Text("Every day. The same start and end keep it awake all day.")
                .font(TypeScale.meta).foregroundStyle(Ink.faint)
            line("Keep the screen on too", isOn: Binding(get: { model.awake.keepScreenOn }, set: { v in model.updateAwake { $0.keepScreenOn = v } }))
                .disabled(!model.awake.enabled)
            if let status = model.awakeStatus {
                Text(status).font(TypeScale.meta).foregroundStyle(model.keepingAwake ? Ink.tone(.positive) : Ink.muted)
            }
        }
    }

    private func line(_ label: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(label).font(TypeScale.body).foregroundStyle(Ink.text)
            Spacer()
            Toggle("", isOn: isOn).toggleStyle(.switch).controlSize(.small).labelsHidden()
        }
    }

    /// A time of day for the picker, stored as minutes after midnight.
    private func time(_ key: WritableKeyPath<AwakeSchedule, Int>) -> Binding<Date> {
        Binding(
            get: { Calendar.current.date(byAdding: .minute, value: model.awake[keyPath: key], to: Calendar.current.startOfDay(for: Date())) ?? Date() },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                model.updateAwake { $0[keyPath: key] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0) }
            })
    }
}

private struct McpLoginsSettings: View {
    @EnvironmentObject var model: AppModel
    @State private var name = ""
    @State private var url = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(model.mcpLogins, id: \.name) { s in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.name).font(TypeScale.body).foregroundStyle(Ink.text)
                        Text(s.address).font(TypeScale.meta).foregroundStyle(Ink.faint).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    if s.signedIn {
                        Pill(text: "Signed in", tone: .positive)
                        Button("Sign out") { model.mcp { try $0.logout(s.name) } }.buttonStyle(QuietButtonStyle())
                    } else {
                        Button("Sign in") { model.mcpSignIn(s.name) }.buttonStyle(PrimaryButtonStyle())
                    }
                    Button("Remove") { model.mcp { try $0.remove(s.name, forget: true) } }.buttonStyle(QuietButtonStyle(tone: .negative))
                }
            }
            if !model.mcpCandidates.isEmpty {
                Text("In your normal setup").font(TypeScale.metaStrong).foregroundStyle(Ink.muted)
                ForEach(model.mcpCandidates, id: \.name) { c in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(c.name).font(TypeScale.body).foregroundStyle(Ink.text)
                            Text(c.address).font(TypeScale.meta).foregroundStyle(Ink.faint).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button("Use for every account") {
                            model.mcp(done: "\(c.name) now signs in once for every account. Sign it in next.") { _ = try $0.share(c.name) }
                        }.buttonStyle(QuietButtonStyle())
                    }
                }
            }
            HStack(spacing: 8) {
                TextField("name", text: $name).textFieldStyle(.spillover).frame(width: 110)
                TextField("https://example.com/mcp", text: $url).textFieldStyle(.spillover)
                Button("Add") {
                    let n = name.trimmingCharacters(in: .whitespaces), u = url.trimmingCharacters(in: .whitespaces)
                    model.mcp(done: "Added \(n). Sign it in next.") { _ = try $0.add(name: n, url: u) }
                    name = ""
                    url = ""
                }
                .buttonStyle(QuietButtonStyle())
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || url.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text("Needs Node.js. Chats already open get a new sign-in when they start again.")
                .font(TypeScale.meta).foregroundStyle(Ink.faint)
        }
    }
}
