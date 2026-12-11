import SwiftUI
import SpilloverCore

/// MCP servers that sign in once for this Mac: every chat on every account gets them. One server
/// can be listed more than once, each entry with its own sign-in.
struct McpView: View {
    @EnvironmentObject var model: AppModel
    @State private var name = ""
    @State private var url = ""
    @State private var renaming: String?
    @State private var newName = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        Page(
            title: "MCP servers",
            subtitle: "Sign in to an MCP server once for this Mac instead of once per account. Every chat on every account gets the servers signed in here. Add a server again under another name to use a second account on it."
        ) {
            Panel {
                Text("Add a server").font(TypeScale.section).foregroundStyle(Ink.text)
                HStack(spacing: 8) {
                    TextField("name, e.g. cloudflare-work", text: $name).textFieldStyle(.spillover).frame(width: 200)
                        .focused($nameFocused)
                    TextField("https://example.com/mcp", text: $url, onCommit: add).textFieldStyle(.spillover)
                    Button("Add", action: add).buttonStyle(PrimaryButtonStyle())
                        .disabled(trimmed(name).isEmpty || trimmed(url).isEmpty)
                }
                Text("The name becomes the start of its tools' names (mcp__name__…). Needs Node.js. Open chats get a newly signed-in server when they start again.")
                    .font(TypeScale.meta).foregroundStyle(Ink.faint)
            }

            if model.mcpLogins.isEmpty {
                Notice(icon: "info.circle.fill", tone: .neutral, text: "No servers sign in through Spillover yet. Add one above, or use one from your normal setup below.")
            }

            ForEach(model.mcpLogins, id: \.name) { s in
                Panel(padding: 14) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            if renaming == s.name {
                                TextField("name", text: $newName, onCommit: { rename(s) }).textFieldStyle(.spillover).frame(maxWidth: 240)
                            } else {
                                Text(s.name).font(TypeScale.bodyStrong).foregroundStyle(Ink.text)
                            }
                            Text("\(s.address) · sign-in returns on port \(s.port)")
                                .font(TypeScale.meta).foregroundStyle(Ink.faint).lineLimit(1).truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                        Spacer()
                        Pill(text: s.signedIn ? "Signed in" : "Not signed in", tone: s.signedIn ? .positive : .warning)
                        if s.signedIn {
                            Button("Sign out") { model.mcp(done: "Signed \(s.name) out.") { try $0.logout(s.name) } }
                                .buttonStyle(QuietButtonStyle())
                        } else {
                            Button("Sign in") { model.mcpSignIn(s.name) }.buttonStyle(PrimaryButtonStyle())
                        }
                        if renaming == s.name {
                            Button("Save") { rename(s) }.buttonStyle(QuietButtonStyle())
                        } else {
                            Button("Rename") { renaming = s.name; newName = s.name }.buttonStyle(QuietButtonStyle())
                        }
                        Button("Another sign-in") { another(s) }.buttonStyle(QuietButtonStyle())
                            .help("Add this server again with another account")
                        Button("Remove") { model.mcp(done: "Removed \(s.name).") { try $0.remove(s.name, forget: true) } }
                            .buttonStyle(QuietButtonStyle(tone: .negative))
                    }
                }
            }

            if !model.mcpCandidates.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("In your normal setup (signed in per account today)").font(TypeScale.metaStrong).foregroundStyle(Ink.muted)
                    ForEach(model.mcpCandidates, id: \.name) { c in
                        Panel(padding: 12) {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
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
                }
            }
        }
        .onAppear { model.refreshMcpLogins() }
    }

    private func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }

    private func add() {
        let n = trimmed(name), u = trimmed(url)
        guard !n.isEmpty, !u.isEmpty else { return }
        model.mcp(done: "Added \(n). Sign it in next.") { _ = try $0.add(name: n, url: u) }
        name = ""
        url = ""
    }

    /// Same address, a new entry: another account on the same server.
    private func another(_ s: McpLogins.Status) {
        let used = Set(model.mcpLogins.map(\.name))
        var i = 2
        while used.contains("\(s.name)-\(i)") { i += 1 }
        name = "\(s.name)-\(i)"
        url = s.address
        nameFocused = true
    }

    private func rename(_ s: McpLogins.Status) {
        let n = trimmed(newName)
        renaming = nil
        guard !n.isEmpty, n != s.name else { return }
        model.mcp(done: "Renamed to \(n).") { try $0.rename(s.name, to: n) }
    }
}
