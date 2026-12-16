import SpilloverCore
import SwiftUI

/// Setup's Connections: whether Spillover reaches Herdr and Orca, on one line each. Where it looks
/// shows only when that fails or is being changed. A Herdr chat can be moved into Orca from here;
/// folders and their accounts are in Folders & bots. Everything goes through `Connections` and `ChatToOrca`.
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
            : [Field(key: "data", label: "Data folder"), Field(key: "profile", label: "Profile"), Field(key: "cli", label: "Orca command")]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(report.map { $0.reachable ? Color.green : $0.notFound ? Color.secondary : Color.red } ?? Color.secondary).frame(width: 6, height: 6)
                Text(report?.message ?? (busy ? "Checking \(name)…" : name)).font(TypeScale.body).foregroundStyle(Ink.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(report?.notFound == true ? report?.reason ?? "" : "")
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
            } else if let report, !report.reachable, !report.notFound {
                ForEach(report.settings, id: \.key) { s in
                    Text("\(s.label): \(s.value ?? (s.key == "socket" ? "default" : "not found")) (\(s.source))")
                        .font(TypeScale.meta).foregroundStyle(Ink.faint)
                }
            }
            if !movable.isEmpty {
                DisclosureGroup("Move a chat to Orca (\(movable.count))") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(movable, id: \.chat.id) { item in chatRow(item.chat, in: item.space) }
                    }
                    .padding(.top, 4)
                }
                .font(TypeScale.meta).foregroundStyle(Ink.muted)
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

    /// Herdr's Claude chats with a known folder, which are the ones Orca can continue.
    private var movable: [(space: String, chat: ConnectionReport.Chat)] {
        guard tool == .herdr, let report, report.reachable else { return [] }
        return report.spaces.flatMap { space in
            space.chats.filter { $0.kind == "claude" && $0.folder != nil }.map { (space.name, $0) }
        }
    }

    private func chatRow(_ chat: ConnectionReport.Chat, in space: String) -> some View {
        HStack(spacing: 8) {
            Text(chat.title).font(TypeScale.meta).foregroundStyle(Ink.text).lineLimit(1)
            Text([space, chat.tab, chat.state].compactMap { $0 }.joined(separator: " · "))
                .font(TypeScale.meta).foregroundStyle(Ink.faint).lineLimit(1)
            Spacer()
            Button(moving == chat.id ? "Moving…" : "Move to Orca") { move(chat.id, force: false) }
                .disabled(moving != nil)
        }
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
