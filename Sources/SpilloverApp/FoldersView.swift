import SwiftUI
import SpilloverCore

struct FoldersView: View {
    @EnvironmentObject var model: AppModel
    @State private var probePath = ""

    var body: some View {
        Page(
            title: "Folders",
            subtitle: "A folder's account also applies to everything inside it."
        ) {
            AssignFolderMenu(bordered: true)
        } content: {
            Color.clear.frame(height: 0).onAppear { model.refreshMcpLogins() }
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

            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "Assigned", font: TypeScale.section) {
                    Text(Fmt.plural(model.routes.count, "folder")).font(TypeScale.meta).foregroundStyle(Ink.faint)
                }
                if model.routes.isEmpty {
                    Text("Nothing assigned yet. Every folder uses the choice above.")
                        .font(TypeScale.body)
                        .foregroundStyle(Ink.muted)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, 12)
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Ink.border, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                }
                VStack(spacing: 0) {
                    ForEach(Array(model.routes.enumerated()), id: \.element.id) { i, route in
                        if i > 0 { Rule() }
                        FolderRow(path: route.folder, assigned: true)
                    }
                }
            }

            let recent = model.recentFolders.filter { r in !model.routes.contains { $0.folder == r.path } }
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
                }
            }

            Text("Switching a folder also moves the chats open in it: each waits for its current reply\(model.autoPolicy.resumeChats ? "" : " and background tasks"), then continues on the new account with its history. Switching a folder to Auto keeps it on the account it uses now until that account is full.")
                .font(TypeScale.meta)
                .foregroundStyle(Ink.faint)
        }
    }
}

private struct FolderRow: View {
    @EnvironmentObject var model: AppModel
    let path: String
    let assigned: Bool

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
            }
            Spacer()
            OpenIn(folder: path)
            if let p = model.assignedProfile(for: path) { AccountUsage(profile: p) } else { Color.clear.frame(width: 150, height: 1) }
            McpFolderMenu(folder: path).frame(width: 110, alignment: .trailing)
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
                return items
            }
        }
    }
}
