import SpilloverCore
import SwiftUI

/// The Orca bots or Herdr spaces tab of "Folders & bots", in a folder row's columns. A row's account
/// and model are its folder's own settings, through the same menus. `FolderTabState` decides what
/// is shown; opening the tab, turning it on and Refresh are the only things that ask.
struct FolderTabView: View {
    @EnvironmentObject var model: AppModel
    let tool: ConnectionReport.Tool
    @Binding var state: FolderTabState
    @Binding var on: Bool
    let ask: () -> Void
    @State private var all = false

    private var name: String { tool == .orca ? "Orca" : "Herdr" }
    private var title: String { tool == .orca ? "Orca bots" : "Herdr spaces" }
    private var noun: String { tool == .orca ? "bot" : "space" }

    var body: some View {
        // One container that stays while what it shows changes, so this asks once per opening.
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onAppear(perform: ask)
            .onDisappear { state.drop() }
    }

    @ViewBuilder private var content: some View {
        switch state.shown(on: on) {
        case .checking:
            Text("Checking \(name)…").font(TypeScale.body).foregroundStyle(Ink.muted)
        case .setUpFirst(let reason):
            HStack(spacing: 12) {
                Text("Set up \(name) first").font(TypeScale.body).foregroundStyle(Ink.muted).help(reason ?? "")
                Button("Setup › Connections") { model.selectedSection = .setup }.buttonStyle(QuietButtonStyle())
                Spacer()
            }
        case .off:
            HStack(spacing: 12) {
                Text("Shows your \(title) and the account and model each one's folder uses.")
                    .font(TypeScale.body).foregroundStyle(Ink.muted)
                Spacer()
                toggle
            }
        case .loading:
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: title, font: TypeScale.section) { toggle }
                Text("Reading \(title)…").font(TypeScale.body).foregroundStyle(Ink.muted)
            }
        case .rows(let groups):
            list(groups)
        }
    }

    private var toggle: some View {
        Toggle("Show \(title)", isOn: $on).toggleStyle(.switch).controlSize(.small).labelsHidden()
    }

    private func list(_ groups: [FolderTab.Group]) -> some View {
        let total = FolderTab.count(groups)
        let shown = all ? groups : FolderTab.first(of: groups)
        return VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: title, font: TypeScale.section) {
                HStack(spacing: 10) {
                    Text(Fmt.plural(total, noun)).font(TypeScale.meta).foregroundStyle(Ink.faint)
                    toggle
                }
            }
            if total == 0 { Text("No \(noun)s yet.").font(TypeScale.body).foregroundStyle(Ink.muted) }
            ForEach(Array(shown.enumerated()), id: \.offset) { _, group in
                VStack(alignment: .leading, spacing: 0) {
                    if let title = group.title {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(title).font(TypeScale.metaStrong).foregroundStyle(Ink.muted)
                            Text(group.note ?? "").font(TypeScale.meta).foregroundStyle(Ink.faint)
                        }
                        .padding(.top, 8)
                    }
                    ForEach(Array(group.rows.enumerated()), id: \.offset) { i, row in
                        if i > 0 { Rule() }
                        FolderTabRow(row: row, icon: tool == .orca ? "person" : "folder")
                    }
                }
            }
            if total > FolderTab.firstRows {
                Button(all ? "Show fewer" : "Show all (\(total))") { all.toggle() }.buttonStyle(LinkButtonStyle())
            }
        }
    }
}

private struct FolderTabRow: View {
    @EnvironmentObject var model: AppModel
    let row: FolderTab.Row
    let icon: String

    var body: some View {
        HStack(spacing: 12) {
            if let folder = row.folder, let p = model.assignedProfile(for: folder) {
                Monogram(profile: p, size: 22)
            } else {
                Image(systemName: icon).font(.system(size: 13)).foregroundStyle(Ink.faint).frame(width: 22)
            }
            Text(row.name).font(TypeScale.body).foregroundStyle(Ink.text).lineLimit(1)
                .help(row.note ?? row.folder.map(Fmt.shortFolder) ?? "")
            Spacer()
            if let folder = row.folder {
                FolderModelMenu(folder: folder).frame(width: 130, alignment: .trailing)
                AccountMenu(folder: folder).frame(width: 190, alignment: .trailing)
            }
        }
        .padding(.vertical, 7)
        .frame(minHeight: 36)
    }
}
