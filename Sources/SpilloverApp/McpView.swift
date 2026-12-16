import SwiftUI
import SpilloverCore

/// MCP servers set up once for this Mac: every chat on every account gets them. An entry signs in,
/// or takes a token. One server can be listed more than once, each with its own.
struct McpView: View {
    @EnvironmentObject var model: AppModel
    @State private var name = ""
    @State private var url = ""
    @State private var token = ""
    @State private var moving: String?
    @State private var moveName = ""
    @State private var renaming: String?
    @State private var newName = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        Page(
            title: "MCP servers",
            subtitle: "Set up an MCP server once for this Mac instead of once per account. Every chat on every account gets the servers ready here. Add a server again under another name to use a second account on it. Choose which folders get a server on the Folders & bots page."
        ) {
            Panel {
                Text("Add a server").font(TypeScale.section).foregroundStyle(Ink.text)
                HStack(spacing: 8) {
                    TextField("name, e.g. cloudflare-work", text: $name).textFieldStyle(.spillover).frame(width: 200)
                        .focused($nameFocused)
                    TextField("https://example.com/mcp", text: $url, onCommit: add).textFieldStyle(.spillover)
                    SecureField("token (optional)", text: $token, onCommit: add).textFieldStyle(.spillover).frame(width: 180)
                    Button("Add", action: add).buttonStyle(PrimaryButtonStyle())
                        .disabled(trimmed(name).isEmpty || trimmed(url).isEmpty)
                }
                Text("The name becomes the start of its tools' names (mcp__name__…). Leave the token empty for a server you sign in to (needs Node.js). A token is kept in an owner-only file and never shown again. Open chats get a new server when they start again.")
                    .font(TypeScale.meta).foregroundStyle(Ink.faint)
            }

            if model.mcpLogins.isEmpty {
                Notice(icon: "info.circle.fill", tone: .neutral, text: "No servers are set up in Spillover yet. Add one above, or move one in from your accounts below.")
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
                            Text(s.token ? "\(s.address) · token" : "\(s.address) · sign-in returns on port \(s.port)")
                                .font(TypeScale.meta).foregroundStyle(Ink.faint).lineLimit(1).truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                        Spacer()
                        Dropdown(title: s.everywhere ? "Every folder" : "Only chosen folders", look: .chip,
                                 help: "Choose which folders get \(s.name). Pick the folders on the Folders & bots page.") {
                            [
                                .action("Every folder", checked: s.everywhere) {
                                    model.mcp(done: "\(s.name) now goes to every folder.") { try $0.setEverywhere(s.name, true) }
                                },
                                .action("Only chosen folders", checked: !s.everywhere) {
                                    model.mcp(done: "\(s.name) now goes only to the folders you choose.") { try $0.setEverywhere(s.name, false) }
                                },
                            ]
                        }
                        Pill(text: s.token ? "Token" : s.signedIn ? "Signed in" : "Not signed in", tone: s.signedIn ? .positive : .warning)
                        if s.token {
                            EmptyView()
                        } else if s.signedIn {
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
                        Button(s.token ? "Another token" : "Another sign-in") { another(s) }.buttonStyle(QuietButtonStyle())
                            .help("Add this server again with another account")
                        Button("Remove") { model.mcp(done: "Removed \(s.name).") { try $0.remove(s.name, forget: true) } }
                            .buttonStyle(QuietButtonStyle(tone: .negative))
                    }
                }
            }

            if !model.mcpCandidates.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("In your accounts' settings (set up per account or per folder today)").font(TypeScale.metaStrong).foregroundStyle(Ink.muted)
                    ForEach(model.mcpCandidates, id: \.id) { c in
                        Panel(padding: 12) {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    if moving == c.id {
                                        TextField("name for every account", text: $moveName, onCommit: { moveIn(c) })
                                            .textFieldStyle(.spillover).frame(maxWidth: 240)
                                    } else {
                                        Text(c.token ? "\(c.name) · token" : c.name).font(TypeScale.body).foregroundStyle(Ink.text)
                                    }
                                    Text(c.address).font(TypeScale.meta).foregroundStyle(Ink.faint).lineLimit(1).truncationMode(.middle)
                                    ForEach(c.places, id: \.self) { p in
                                        Text(p).font(TypeScale.meta).foregroundStyle(Ink.faint).lineLimit(1).truncationMode(.middle)
                                    }
                                }
                                Spacer()
                                if moving == c.id {
                                    Button("Move in") { moveIn(c) }.buttonStyle(PrimaryButtonStyle())
                                } else {
                                    Button("Use for every account") { moving = c.id; moveName = c.name }.buttonStyle(QuietButtonStyle())
                                }
                            }
                        }
                    }
                }
            }

            Panel {
                Text("Spillover's own server").font(TypeScale.section).foregroundStyle(Ink.text)
                Text(ownServerInstalled
                    ? "Installed: every account's chats can ask Spillover which account they are on, what is left and when it runs out (read-only)."
                    : "Not installed: chats can't ask Spillover about accounts and limits yet. In Terminal: spillover mcp-server install")
                    .font(TypeScale.body).foregroundStyle(Ink.text)
                Text(opsBotName.map { "Ops bot: \($0). Only this bot can move chats or change settings through it." }
                    ?? "No ops bot: no bot can change anything through it.")
                    .font(TypeScale.meta).foregroundStyle(Ink.faint)
            }
        }
        .onAppear { model.refreshMcpLogins() }
    }

    /// Every account's chats get Spillover's read-only server.
    private var ownServerInstalled: Bool { McpLogins(env: model.env).ownServer() != nil }
    /// The one bot set to get the act tools.
    private var opsBotName: String? { OpsBot(env: model.env).current()?.name }

    private func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }

    private func add() {
        let n = trimmed(name), u = trimmed(url)
        guard !n.isEmpty, !u.isEmpty else { return }
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        model.mcp(done: t.isEmpty ? "Added \(n). Sign it in next." : "Added \(n) with its token.") {
            _ = try $0.add(name: n, url: u, token: t.isEmpty ? nil : t)
        }
        name = ""
        url = ""
        token = ""
    }

    private func moveIn(_ c: McpLogins.Candidate) {
        let n = trimmed(moveName).isEmpty ? c.name : trimmed(moveName)
        moving = nil
        model.mcp(done: c.token ? "\(n) is now given to every account." : "\(n) now signs in once for every account. Sign it in next.") {
            _ = try $0.share(c.id, as: n)
        }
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
