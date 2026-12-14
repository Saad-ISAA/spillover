import SpilloverCore
import SwiftUI

/// Setup's Connections: what Spillover uses to reach Herdr and Orca (found by itself, or chosen
/// here), a read-only check of each, and what each holds, each folder with its account. A Herdr
/// chat can be moved into Orca from here. Everything goes through `Connections` and `ChatToOrca`.
struct ConnectionsSection: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ConnectionToolRow(tool: .herdr, name: "Herdr")
            ConnectionToolRow(tool: .orca, name: "Orca")
        }
    }
}

private struct ConnectionToolRow: View {
    @EnvironmentObject var model: AppModel
    let tool: ConnectionReport.Tool
    let name: String

    @State private var report: ConnectionReport?
    @State private var busy = false
    @State private var editing = false
    @State private var edits: [String: String] = [:]
    @State private var error: String?
    @State private var moving: String?
    /// A busy chat the person asked to move: (terminal, message), asked about before forcing it.
    @State private var forceMove: (String, String)?

    private struct Field {
        let key: String
        let label: String
    }

    private var fields: [Field] {
        tool == .herdr
            ? [Field(key: "hc", label: "hc command"), Field(key: "socket", label: "Core socket")]
            : [Field(key: "data", label: "Data folder"), Field(key: "profile", label: "Profile"), Field(key: "cli", label: "orca-ide command")]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(report.map { $0.reachable ? Color.green : Color.red } ?? Color.secondary).frame(width: 6, height: 6)
                Text(report?.message ?? (busy ? "Checking \(name)…" : name)).font(TypeScale.body).foregroundStyle(Ink.text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(busy ? "Checking…" : "Check") { check() }.disabled(busy)
                Button(editing ? "Close" : "Change…") { editing.toggle() }
            }
            if let error {
                Text(error).font(TypeScale.meta).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if editing {
                ForEach(fields, id: \.key) { field in
                    let setting = report?.settings.first { $0.key == field.key }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(field.label).font(TypeScale.meta).foregroundStyle(Ink.muted)
                        TextField(
                            setting?.value ?? "Found by itself",
                            text: Binding(
                                get: { edits[field.key] ?? (setting?.source == "chosen" ? setting?.value ?? "" : "") },
                                set: { edits[field.key] = $0 })
                        )
                        .textFieldStyle(.roundedBorder)
                    }
                }
                HStack {
                    Text("Leave a field empty to let Spillover find it.").font(TypeScale.meta).foregroundStyle(Ink.faint)
                    Spacer()
                    Button("Save and check") { save() }.disabled(busy)
                }
            } else if let report {
                ForEach(report.settings, id: \.key) { s in
                    Text("\(s.label): \(s.value ?? (s.key == "socket" ? "default" : "not found")) (\(s.source))")
                        .font(TypeScale.meta).foregroundStyle(Ink.faint)
                }
            }
            if let report, report.reachable {
                ForEach(report.spaces, id: \.id) { space in
                    spaceView(space)
                }
                if !report.bots.isEmpty {
                    Text("Bots").font(TypeScale.meta).foregroundStyle(Ink.muted)
                    ForEach(report.bots, id: \.id) { bot in
                        Text("\(bot.name) · \(bot.agent)\(bot.paused ? " · paused" : "") · \(bot.chats) chat\(bot.chats == 1 ? "" : "s")\(bot.purpose.map { " · \($0)" } ?? "")")
                            .font(TypeScale.meta).foregroundStyle(Ink.faint)
                    }
                }
            }
        }
        .alert(
            "Move this chat while it works or waits?",
            isPresented: Binding(get: { forceMove != nil }, set: { if !$0 { forceMove = nil } }),
            presenting: forceMove
        ) { pending in
            Button("Move now", role: .destructive) { move(pending.0, force: true) }
            Button("Wait", role: .cancel) {}
        } message: { pending in
            Text(pending.1 + " Its turn is cut off in Herdr; in Orca it is told to continue where it left off.")
        }
        .task { check() }
    }

    @ViewBuilder
    private func spaceView(_ space: ConnectionReport.Space) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(space.name).font(TypeScale.body).foregroundStyle(Ink.text)
                if let folder = space.folder { Text(folder).font(TypeScale.meta).foregroundStyle(Ink.faint).lineLimit(1) }
                Spacer()
                if let folder = space.folder {
                    Menu(space.account?.name ?? "Choose an account") {
                        ForEach(model.profiles.filter { !$0.isDefault }, id: \.id) { profile in
                            Button(profile.displayName) { route(folder, to: profile.id) }
                        }
                        Divider()
                        Button("Auto (most room)") { route(folder, to: Profile.autoID) }
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                }
            }
            ForEach(Array(space.chats.enumerated()), id: \.offset) { _, chat in
                HStack(spacing: 8) {
                    Text(chat.title).font(TypeScale.meta).foregroundStyle(Ink.text)
                    Text([chat.tab, chat.kind, chat.state].compactMap { $0 }.joined(separator: " · "))
                        .font(TypeScale.meta).foregroundStyle(Ink.faint)
                    Spacer()
                    if tool == .herdr, chat.kind == "claude" {
                        Button(moving == chat.id ? "Moving…" : "Move to Orca") { move(chat.id, force: false) }
                            .disabled(moving != nil || chat.folder == nil)
                    }
                }
                .padding(.leading, 10)
            }
        }
        .padding(.leading, 14)
    }

    private func check() {
        let tool = self.tool
        run { connections in connections.check(tool) }
    }

    private func save() {
        let tool = self.tool, values = edits
        run { connections in
            try connections.choose(tool, values: values.mapValues { Optional($0) })
            return connections.check(tool)
        } done: {
            edits = [:]
            editing = false
        }
    }

    private func run(_ work: @escaping @Sendable (Connections) throws -> ConnectionReport, done: (() -> Void)? = nil) {
        guard !busy else { return }
        busy = true
        let env = model.env
        Task {
            let result: Result<ConnectionReport, Error> = await Task.detached(priority: .userInitiated) {
                do { return .success(try work(Connections(env: env))) } catch { return .failure(error) }
            }.value
            switch result {
            case .success(let r):
                report = r
                error = nil
                done?()
            case .failure(let failure):
                error = failure.localizedDescription
            }
            busy = false
        }
    }

    private func route(_ folder: String, to profileId: String) {
        model.assign(folder: folder, to: profileId)
        check()
    }

    private func move(_ terminal: String, force: Bool) {
        guard moving == nil else { return }
        moving = terminal
        forceMove = nil
        let env = model.env
        Task {
            let result: Result<ConnectionMoveRecord, Error> = await Task.detached(priority: .userInitiated) {
                do { return .success(try await ChatToOrca(env: env).move(terminal: terminal, force: force)) } catch { return .failure(error) }
            }.value
            switch result {
            case .success(let record) where record.status == .moved:
                model.show(
                    record.warning == nil ? .success : .info,
                    "\(record.title) now runs in Orca\(record.account.map { " on \($0)" } ?? "").\(record.warning.map { " \($0)" } ?? "")")
            case .success(let record):
                model.show(.error, record.reason ?? "The move did not finish.")
            case .failure(let failure as ChatToOrca.Failure):
                if case .busy = failure {
                    forceMove = (terminal, failure.localizedDescription)
                } else {
                    model.show(.error, failure.localizedDescription)
                }
            case .failure(let failure):
                model.show(.error, failure.localizedDescription)
            }
            moving = nil
            check()
        }
    }
}
