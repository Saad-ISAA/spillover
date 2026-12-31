import SwiftUI
import SpilloverCore

struct FoldersView: View {
    @EnvironmentObject var model: AppModel
    @State private var probePath = ""
    @State private var tabs: [ConnectionReport.Tool: FolderTabState] = [:]
    /// Off until the person turns a tab on.
    @AppStorage("orcaTabOn") private var orcaOn = false
    @AppStorage("herdrTabOn") private var herdrOn = false

    var body: some View {
        Page(
            title: "Folders & bots",
            subtitle: "A folder's account and model also apply to everything inside it."
        ) {
            if let tool = model.foldersTab.tool {
                Button("Refresh") { ask(tool) }.buttonStyle(QuietButtonStyle()).disabled(tabs[tool]?.waiting ?? false)
            } else {
                AssignFolderMenu(bordered: true)
            }
        } content: {
            Color.clear.frame(height: 0).onAppear { model.refreshMcpLogins() }
            PageTabs(options: FoldersTab.allCases.map { ($0, $0.title) }, selection: $model.foldersTab)
            if let tool = model.foldersTab.tool {
                FolderTabView(tool: tool, state: state(tool), on: isOn(tool), ask: { ask(tool) }).id(tool)
            } else {
                foldersTab
            }
        }
    }

    // MARK: Orca bots and Herdr spaces

    private func state(_ tool: ConnectionReport.Tool) -> Binding<FolderTabState> {
        Binding(get: { tabs[tool] ?? FolderTabState() }, set: { tabs[tool] = $0 })
    }

    private func isOn(_ tool: ConnectionReport.Tool) -> Binding<Bool> {
        Binding(
            get: { tool == .orca ? orcaOn : herdrOn },
            set: { on in
                if tool == .orca { orcaOn = on } else { herdrOn = on }
                if on { ask(tool, on: true) } else { tabs[tool]?.drop() }
            })
    }

    /// Runs the tab's one command: the list when it is on, else only whether the tool is set up.
    private func ask(_ tool: ConnectionReport.Tool, on chosen: Bool? = nil) {
        let on = chosen ?? (tool == .orca ? orcaOn : herdrOn)
        let number = tabs[tool, default: FolderTabState()].ask()
        let env = model.env
        Task {
            let answer = await Task.detached(priority: .userInitiated) { Connections(env: env).tab(tool, on: on) }.value
            tabs[tool]?.take(answer, asked: number)
        }
    }

    // MARK: Folders

    @ViewBuilder private var foldersTab: some View {
        HStack(spacing: 8) {
            Text("Folders without an assignment use").font(TypeScale.body).foregroundStyle(Ink.muted)
            UnassignedMenu()
            Spacer()
        }
        if let problem = model.routesProblem {
            Notice(icon: "exclamationmark.octagon.fill", tone: .negative,
                   text: "Folder assignments cannot be read: \(problem) Claude refuses to start in any folder until this is fixed, so no session silently uses the wrong account.") {
                Button("Health") { model.selectedSection = .health }.buttonStyle(LinkButtonStyle())
            }
        }

        if let problem = model.folderModelsProblem {
            Notice(icon: "exclamationmark.octagon.fill", tone: .negative,
                   text: "The folders' models cannot be read: \(problem). Every folder runs Claude as usual until folder-models.json is fixed or removed.")
        }

        if let problem = model.folderServersProblem {
            Notice(icon: "exclamationmark.triangle.fill", tone: .warning,
                   text: "The file that says which tool servers folders leave out can't be used: \(problem). Chats start with every tool server until folder-servers.json is fixed or removed.")
        }

        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Assigned", font: TypeScale.section) {
                Text(Fmt.plural(model.ownFolders.count, "folder")).font(TypeScale.meta).foregroundStyle(Ink.faint)
            }
            if model.ownFolders.isEmpty {
                Text("Nothing assigned yet. Every folder uses the choice above.")
                    .font(TypeScale.body)
                    .foregroundStyle(Ink.muted)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 12)
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Ink.border, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            }
            VStack(spacing: 0) {
                ForEach(Array(model.ownFolders.enumerated()), id: \.element) { i, folder in
                    if i > 0 { Rule() }
                    FolderRow(path: folder, assigned: model.exactRoute(for: folder) != nil)
                }
            }
        }

        let recent = model.recentFolders.filter { !model.ownFolders.contains($0.path) }
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "Recently opened in VS Code", font: TypeScale.section)
                VStack(spacing: 0) {
                    ForEach(Array(recent.prefix(15).enumerated()), id: \.element.path) { i, entry in
                        if i > 0 { Rule() }
                        FolderRow(path: entry.path, assigned: false)
                    }
                }
            }
        }

        Panel(padding: 20) {
            Text("Which account will Claude use here?").font(TypeScale.section).foregroundStyle(Ink.text)
            HStack {
                TextField("Folder path", text: $probePath).textFieldStyle(.spillover)
                Button("Choose…") { if let p = model.chooseFolder() { probePath = p } }
                    .buttonStyle(QuietButtonStyle())
            }
            if !probePath.isEmpty {
                ResolutionText(resolution: model.resolution(for: probePath))
                if probePath.hasPrefix("/") || probePath.hasPrefix("~") {
                    HStack(spacing: 8) {
                        FolderModelMenu(folder: probePath)
                        Text(FolderModels(env: model.env).report(for: probePath).summary).font(TypeScale.meta).foregroundStyle(Ink.muted)
                    }
                }
            }
        }

        Text("Switching a folder also moves the chats open in it: each waits for its current reply\(model.autoPolicy.resumeChats ? "" : " and background tasks"), then continues on the new account with its history. Switching a folder to Auto keeps it on the account it uses now until that account is full. A folder's model applies to chats started from then on: \(FolderModels.runningChats.prefix(1).lowercased() + FolderModels.runningChats.dropFirst()) A tier sends the folder's chats to other model providers, and runs on its Claude model while delegating is paused.")
            .font(TypeScale.meta)
            .foregroundStyle(Ink.faint)
    }
}

private struct FolderRow: View {
    @EnvironmentObject var model: AppModel
    let path: String
    let assigned: Bool

    /// Under a folder on Auto with some accounts only: which ones, and what is wrong with them.
    private var limitLine: (text: String, warn: Bool, help: String)? {
        guard model.exactRoute(for: path)?.autoAccounts != nil, let limit = Resolver(env: model.env).autoAccounts(cwd: path) else { return nil }
        let only = "Only \(limit.accounts.map(\.name).joined(separator: ", "))"
        let help = ([only] + limit.notes).joined(separator: "\n")
        let ignored = limit.accounts.count - limit.usable.count
        if limit.usable.isEmpty { return ("\(only) · none can be used", true, help) }
        if limit.allFull {
            return ("\(only) · all full\(limit.roomAt.map { ", room \(Fmt.moment($0, now: model.now))" } ?? "")", true, help)
        }
        return (ignored > 0 ? "\(only) · \(ignored) ignored" : only, ignored > 0, help)
    }

    var body: some View {
        HStack(spacing: 12) {
            if let p = model.assignedProfile(for: path) {
                Monogram(profile: p, size: 22)
            } else {
                Image(systemName: "folder").font(.system(size: 13)).foregroundStyle(Ink.faint).frame(width: 22)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(Fmt.folderName(path)).font(TypeScale.body).foregroundStyle(Ink.text).lineLimit(1)
                Text(Fmt.parentFolder(path))
                    .font(TypeScale.meta)
                    .foregroundStyle(Ink.faint)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let limit = limitLine {
                    Text(limit.text).font(TypeScale.meta).foregroundStyle(limit.warn ? Ink.warning : Ink.muted).lineLimit(1).help(limit.help)
                }
            }
            Spacer()
            OpenIn(folder: path)
            if let p = model.assignedProfile(for: path) { AccountUsage(profile: p) } else { Color.clear.frame(width: 150, height: 1) }
            VStack(alignment: .trailing, spacing: 4) {
                FolderModelMenu(folder: path)
                McpFolderMenu(folder: path)
            }
            .frame(width: 130, alignment: .trailing)
            // A fixed column, so the usage meters line up from row to row.
            AccountMenu(folder: path).frame(width: 190, alignment: .trailing)
            Dropdown(title: "More", look: .icon("ellipsis")) {
                var items: [DropdownItem] = [
                    .action("Open in VS Code") { model.openInVSCode(path) },
                    .action("Show in Finder") { model.revealInFinder(path) },
                ]
                if let p = model.assignedProfile(for: path) {
                    items.append(.action("Open Terminal here as \(p.displayName)") { model.openShell(p, in: path) })
                }
                if assigned {
                    items.append(.divider)
                    items.append(.action("Remove assignment") { model.unassign(folder: path) })
                }
                return items
            }
        }
        .padding(.vertical, 9)
    }
}

struct ResolutionText: View {
    @EnvironmentObject var model: AppModel
    let resolution: Resolution

    var body: some View {
        switch resolution {
        case .unrouted:
            Notice(icon: "person.crop.circle", tone: .neutral, text: "No assignment: your normal login (\(model.defaultName)).")
        case .routed(let p, let route):
            Notice(icon: "checkmark.circle.fill", tone: .positive, text: "\(p.displayName), via \(Fmt.shortFolder(route.folder)).")
        case .refused(let refusal):
            Notice(icon: "xmark.octagon.fill", tone: .negative, text: "Claude would refuse to start: \(refusal.message)")
        }
    }
}

/// The editors a folder is open in right now (from its running Claude chats).
private struct OpenIn: View {
    @EnvironmentObject var model: AppModel
    let folder: String

    var body: some View {
        let editors = model.editors(openIn: folder)
        HStack(spacing: 3) {
            ForEach(editors, id: \.self) { e in
                AppIconView(editor: e, size: 16).help("Open in \(e.shortName)")
            }
        }
        .frame(width: 40, alignment: .trailing)
    }
}

/// An account's session and weekly use, small: two thin meters with their percentages.
struct AccountUsage: View {
    @EnvironmentObject var model: AppModel
    let profile: Profile

    var body: some View {
        let s = model.snapshots[profile.id]
        HStack(spacing: 10) {
            meter("5h", s?.window(.fiveHour))
            meter("7d", s?.window(.sevenDay))
        }
        .frame(width: 150)
        .help("\(profile.displayName): session and weekly limits used")
    }

    private func meter(_ label: String, _ w: UsageWindow?) -> some View {
        let pct = w?.effectivePercentage(at: model.now)
        let capped = w.flatMap { model.autoPolicy.caps[profile.id]?.limit(for: $0.kind) }.map { pct ?? 0 >= $0 } ?? false
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 3) {
                Text(label).foregroundStyle(Ink.faint)
                Text(pct.map(Fmt.percent) ?? "–").foregroundStyle(capped ? Ink.tone(.warning) : Ink.muted)
            }
            .font(TypeScale.meta.monospacedDigit())
            MeterBar(percent: pct, height: 3)
        }
        .frame(width: 70, alignment: .leading)
    }
}

/// What folders without an assignment use: the normal login, Auto, or an account.
private struct UnassignedMenu: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let current = model.autoPolicy.unassigned
        let name: String = {
            guard let current else { return "Your normal login (\(model.defaultName))" }
            if current == Profile.autoID { return "Auto (most room)" }
            return model.profile(id: current)?.displayName ?? "Your normal login (\(model.defaultName))"
        }()
        Dropdown(title: name, look: .chip, help: "Applies to every folder you have not assigned") {
            var items: [DropdownItem] = [
                .action("Your normal login (\(model.defaultName))", checked: current == nil) { model.setUnassigned(nil) },
                .action("Auto (most room)", checked: current == Profile.autoID) { model.setUnassigned(Profile.autoID) },
                .divider,
            ]
            items += model.profiles.filter { !$0.isDefault }.map { p in
                .action(p.displayName, checked: current == p.id) { model.setUnassigned(p.id) }
            }
            return items
        }
    }
}

/// The Folders page without its scroll view, for offscreen renders (`SPILLOVER_DEMO_RENDER`).
struct FoldersRendering: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("Folders without an assignment use").font(TypeScale.body).foregroundStyle(Ink.muted)
                UnassignedMenu()
                Spacer()
            }
            VStack(spacing: 0) {
                ForEach(Array(model.routes.enumerated()), id: \.element.id) { i, route in
                    if i > 0 { Rule() }
                    FolderRow(path: route.folder, assigned: true)
                }
            }
        }
    }
}

/// Which MCP servers a folder's chats get: a checkmark per server, applied as soon as it is chosen.
private struct McpFolderMenu: View {
    @EnvironmentObject var model: AppModel
    let folder: String

    var body: some View {
        let servers = model.mcpLogins
        if !servers.isEmpty {
            let entry = model.mcpFolders.first { $0.folder == folder }
            let on = Set(entry?.on ?? [])
            let count = servers.filter { on.contains($0.name) }.count
            let title = count == servers.count ? "MCP: All" : count == 0 ? "MCP: none" : "MCP: \(count) of \(servers.count)"
            Dropdown(title: title, look: .chip, help: "Choose which MCP servers chats in this folder get") {
                var items: [DropdownItem] = servers.map { s in
                    .action(s.name, checked: on.contains(s.name)) {
                        var next = on
                        if next.contains(s.name) { next.remove(s.name) } else { next.insert(s.name) }
                        let names = servers.map(\.name).filter { next.contains($0) }
                        model.mcp { try $0.chooseFolder(folder, servers: names) }
                    }
                }
                if entry?.custom == true {
                    items.append(.divider)
                    items.append(.action("Use defaults") { model.mcp { try $0.setFolder(folder, on: [], off: []) } })
                }
                if let own = entry?.alsoOwn { items += [.divider, .note(ToolServers.ownToo(own))] }
                return items
            }
        }
    }
}

/// What a folder's chats run on. A tier sends them to other providers, so it is asked about first.
struct FolderModelMenu: View {
    @EnvironmentObject var model: AppModel
    let folder: String
    @State private var asking: FolderModels.Option?

    var body: some View {
        let store = FolderModels(env: model.env)
        let report = store.report(for: folder)
        let here = PathNormalizer.normalize(folder, caseInsensitive: model.env.caseInsensitivePaths, home: model.env.home.path)?.display
        let own = report.setOn != nil && report.setOn == here
        let current = FolderModel(id: report.setting) ?? .usual
        let name = current == .usual ? "as usual" : current.title.replacingOccurrences(of: "Claude ", with: "")
        let isTier: Bool = { if case .tier = current { return own } else { return false } }()
        let accounts = TierAccounts(rawValue: report.accounts ?? "own") ?? .own
        VStack(alignment: .trailing, spacing: 4) {
        Dropdown(title: "Model: \(name)", look: .chip, help: "\(report.summary). Applies to this folder and the folders below it.\(report.opsBot ? " " + FolderModels.opsBotNote : "")") {
            let choices = FolderModels.offered(store.choices(), for: report)
            @MainActor func item(_ c: FolderModels.Option) -> DropdownItem {
                .action(c.warning == nil ? c.title : "\(c.title) (other providers)…", checked: own && c.id == report.setting) {
                    if c.warning == nil { model.setModel(FolderModel(id: c.id), folder: folder) } else { asking = c }
                }
            }
            var items = choices.filter { $0.warning == nil }.map(item)
            let tiers = choices.filter { $0.warning != nil }.map(item)
            if !tiers.isEmpty { items += [.divider] + tiers }
            if own { items += [.divider, .action("Follow the folders above") { model.setModel(nil, folder: folder) }] }
            return items
        }
        .confirmationDialog(
            "Run this folder on the \(asking?.title ?? "tier")?",
            isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), titleVisibility: .visible, presenting: asking
        ) { c in
            Button("Send chats to other providers") { model.setModel(FolderModel(id: c.id), folder: folder) }
            Button("Cancel", role: .cancel) {}
        } message: { c in
            Text("\(folder)\n\n\(c.warning ?? "")")
        }
        // Which of the owner's Claude accounts the tier's chats may start on.
        if isTier {
            Dropdown(
                title: accounts == .own ? "Accounts: folder's own" : accounts == .any ? "Accounts: any" : "Accounts: off", look: .chip,
                help: accounts.title + (report.account.map { ". Now: \($0)." } ?? ".")
            ) {
                TierAccounts.allCases.map { a -> DropdownItem in
                    .action(a.title, checked: a == accounts) { model.setAccounts(a, folder: folder) }
                }
            }
            if accounts == .any {
                Text(FolderModels.anyAccountNote).font(TypeScale.meta).foregroundStyle(Ink.faint)
            }
        }
        }
    }
}
