import AppKit
import SwiftUI
import SpilloverCore

/// Delegates > Images & video: one card per kind with its ordered models (the first that works
/// is used; one that fails moves last), a health dot each, and a Try it row that makes one and
/// shows it. Model Studio's media models come from its models list; ComfyUI's are templates.
struct DelegatesMediaTab: View {
    @EnvironmentObject var model: AppModel
    @State private var prompts: [Delegates.MediaKind: String] = [:]
    @State private var running: Delegates.MediaKind?
    @State private var results: [Delegates.MediaKind: Delegates.MediaResult] = [:]
    @State private var errors: [Delegates.MediaKind: String] = [:]
    @State private var looking = false
    @State private var checking = false

    private var state: Delegates.State? { model.delegateState }
    private var media: Delegates.MediaState { state?.media ?? Delegates.MediaState() }

    /// Where Try it saves its files.
    static let tryFolder = "Pictures/Spillover/"

    var body: some View {
        HStack(spacing: 8) {
            Text("Claude can make images and video through these models too. Each list is tried in order; a model that fails moves last.")
                .font(TypeScale.body).foregroundStyle(Ink.muted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(looking ? "Looking…" : "Look for models", action: lookAgain).buttonStyle(QuietButtonStyle())
                .help("Ask each provider which image and video models it offers")
                .disabled(looking)
            Button(checking ? "Checking…" : "Check", action: check).buttonStyle(QuietButtonStyle())
                .help("Check that each model is still offered, without making anything")
                .disabled(checking || (media.image.isEmpty && media.video.isEmpty))
        }
        if media.offered.isEmpty && media.image.isEmpty && media.video.isEmpty {
            Notice(icon: "info.circle.fill", tone: .neutral,
                   text: "No image or video models yet. Model Studio offers some; a ComfyUI server runs your own workflows.") {
                Button("Providers") { model.delegatesTab = .providers }.buttonStyle(LinkButtonStyle())
            }
        }
        card(.image)
        card(.video)
        .onAppear { if media.offered.isEmpty { lookAgain() } }
    }

    // MARK: Lists

    private func health(_ ref: String) -> Delegates.ModelHealthStatus? { media.health.first { $0.model == ref } }

    private func dot(_ ref: String) -> some View {
        let h = health(ref)
        return Circle()
            .fill(h == nil ? Ink.faint : (h!.ok ? Ink.positive : Ink.negative))
            .frame(width: 6, height: 6)
            .accessibilityLabel(h == nil ? "Not checked" : (h!.ok ? "Working" : "Failing"))
    }

    private func tip(_ ref: String) -> String {
        guard let h = health(ref) else { return "Not checked yet" }
        let time = Date(timeIntervalSince1970: h.checkedAt).formatted(date: .omitted, time: .shortened)
        return (h.ok ? "Working" : "Failed") + ", \(time)"
    }

    /// What a model does with an input image, when known: "edits" or "needs an image".
    private func inputNote(_ kind: Delegates.MediaKind, _ ref: String) -> String? {
        switch media.imageInput[ref] {
        case .needs: return kind == .image ? "edits only" : "from an image only"
        case .takes: return kind == .image ? "edits too" : "from an image too"
        default: return nil
        }
    }

    private func set(_ kind: Delegates.MediaKind, _ list: [String], _ done: String) {
        model.delegate(done: done) { try $0.setMedia(kind, list); return nil }
    }

    private func chip(_ kind: Delegates.MediaKind, _ list: [String], _ i: Int) -> some View {
        let ref = list[i]
        func moved(_ by: Int) -> [String] { var c = list; c.swapAt(i, i + by); return c }
        return HStack(spacing: 5) {
            dot(ref)
            Text(ref).font(TypeScale.body).foregroundStyle(Ink.text).lineLimit(1).truncationMode(.middle)
            if let note = inputNote(kind, ref) { Text(note).font(TypeScale.meta).foregroundStyle(Ink.faint).lineLimit(1) }
            chipButton("chevron.left", "Move \(ref) earlier", disabled: i == 0) { set(kind, moved(-1), "Order changed.") }
            chipButton("chevron.right", "Move \(ref) later", disabled: i == list.count - 1) { set(kind, moved(1), "Order changed.") }
            chipButton("xmark", "Remove \(ref)", disabled: false) { set(kind, list.filter { $0 != ref }, "\(ref) removed.") }
        }
        .padding(.leading, 8).padding(.trailing, 4).frame(height: 24)
        .background(Ink.sheet, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Ink.border))
        .help(tip(ref))
    }

    private func chipButton(_ symbol: String, _ label: String, disabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 8, weight: .bold)).foregroundStyle(Ink.muted)
                .frame(width: 14, height: 18)
        }
        .buttonStyle(.plain).disabled(disabled || model.delegateBusy != nil).opacity(disabled ? 0.3 : 1)
        .accessibilityLabel(label)
    }

    private func card(_ kind: Delegates.MediaKind) -> some View {
        let list = media.list(kind)
        let now = kind == .image ? media.currentImage : media.currentVideo
        return Panel(padding: 18) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(kind.title).font(TypeScale.section).foregroundStyle(Ink.text)
                Text(kind == .image ? "spillover delegate image \"…\"" : "spillover delegate video \"…\"")
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.faint).lineLimit(1)
                Spacer(minLength: 8)
                if let now {
                    HStack(spacing: 5) {
                        Text("Now:").foregroundStyle(Ink.muted)
                        dot(now)
                        Text(now).foregroundStyle(Ink.text).lineLimit(1)
                    }
                    .font(TypeScale.meta.weight(.medium))
                } else {
                    Text("Now: none").font(TypeScale.meta).foregroundStyle(Ink.faint)
                }
            }
            Text(editLine(kind, list)).font(TypeScale.meta).foregroundStyle(Ink.faint)
            FlowRow(spacing: 6) {
                ForEach(Array(list.indices), id: \.self) { i in chip(kind, list, i) }
                if list.isEmpty { Text("None").font(TypeScale.meta).foregroundStyle(Ink.faint).frame(height: 24) }
                Dropdown(title: "Add model", look: .chip, help: "Add a \(kind == .image ? "image" : "video") model") {
                    let free = media.offered.filter { $0.kind == kind && !list.contains($0.ref) }.map(\.ref)
                    if free.isEmpty {
                        return [.note(media.offered.isEmpty ? "Nothing found yet. Look for models, or import a workflow." : "Every model offered is in the list.")]
                    }
                    return free.map { ref in
                        .action(ref + (inputNote(kind, ref).map { " (\($0))" } ?? "")) { set(kind, list + [ref], "\(kind.title) now can use \(ref).") }
                    }
                }
            }
            Rule()
            tryRow(kind, disabled: list.isEmpty)
        }
    }

    /// Which of the list takes an input image (`--image`): the first that does is used for one.
    private func editLine(_ kind: Delegates.MediaKind, _ list: [String]) -> String {
        let taking = list.filter { media.imageInput[$0] == .needs || media.imageInput[$0] == .takes }
        let what = kind == .image ? "Edits (--image)" : "From a start image (--image)"
        return taking.isEmpty
            ? "\(what): none of these is known to take an image yet."
            : "\(what): \(taking.joined(separator: ", then ")). A run with an image uses the first of these that works."
    }

    // MARK: Try it

    private func tryRow(_ kind: Delegates.MediaKind, disabled: Bool) -> some View {
        let busy = running == kind
        let prompt = Binding(get: { prompts[kind] ?? "" }, set: { prompts[kind] = $0 })
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Try it").font(TypeScale.bodyStrong).foregroundStyle(Ink.text)
                TextField(kind == .image ? "A red paper boat on a calm lake" : "Waves rolling onto a beach at dusk", text: prompt,
                          onCommit: { generate(kind) })
                    .textFieldStyle(.spillover)
                    .disabled(busy)
                Button(busy ? "Making…" : "Generate") { generate(kind) }
                    .buttonStyle(QuietButtonStyle())
                    .disabled(disabled || busy || running != nil || prompt.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if busy {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(kind == .image ? "Making the image. This takes up to a minute or two." : "Making the video. This can take several minutes.")
                        .font(TypeScale.meta).foregroundStyle(Ink.muted)
                }
            } else if let error = errors[kind] {
                Notice(icon: "exclamationmark.triangle.fill", tone: .negative, text: error)
            } else if let r = results[kind], let path = r.paths.first {
                result(kind, r, path)
            } else {
                Text("Saved in ~/\(Self.tryFolder). Runs count in Usage like Claude's own.").font(TypeScale.meta).foregroundStyle(Ink.faint)
            }
        }
    }

    @ViewBuilder private func result(_ kind: Delegates.MediaKind, _ r: Delegates.MediaResult, _ path: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            if kind == .image, let image = NSImage(contentsOfFile: path) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: 220, maxHeight: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Ink.border))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Made with \(r.model) in \(Int(r.seconds.rounded()))s").font(TypeScale.bodyStrong).foregroundStyle(Ink.text)
                Text(Fmt.shortFolder(path)).font(TypeScale.meta).foregroundStyle(Ink.muted).lineLimit(2).truncationMode(.middle)
                    .textSelection(.enabled)
                if !r.skipped.isEmpty {
                    Text("Skipped \(Fmt.list(r.skipped.map(\.model))), which failed.").font(TypeScale.meta).foregroundStyle(Ink.faint)
                }
                HStack(spacing: 6) {
                    Button("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }.buttonStyle(QuietButtonStyle())
                    Button("Show in Finder") { model.revealInFinder(path) }.buttonStyle(QuietButtonStyle())
                }
                .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
    }

    private func generate(_ kind: Delegates.MediaKind) {
        let text = (prompts[kind] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, running == nil else { return }
        running = kind
        errors[kind] = nil
        results[kind] = nil
        let env = model.env
        Task.detached(priority: .userInitiated) {
            var req = Delegates.MediaRequest(kind: kind, prompt: text, directory: env.home.path)
            req.output = Self.tryFolder
            let outcome = Result { try Delegates(env: env).generate(req) }
            await MainActor.run {
                running = nil
                switch outcome {
                case .success(let r): results[kind] = r
                case .failure(let e): errors[kind] = e.localizedDescription
                }
                model.refreshDelegate()
            }
        }
    }

    // MARK: Looking and checking

    private func lookAgain() {
        guard !looking else { return }
        looking = true
        let env = model.env
        Task.detached(priority: .utility) {
            _ = Delegates(env: env).availableMedia()
            await MainActor.run {
                looking = false
                model.refreshDelegate()
            }
        }
    }

    private func check() {
        checking = true
        let env = model.env
        Task.detached(priority: .userInitiated) {
            let found = Delegates(env: env).checkMedia()
            await MainActor.run {
                checking = false
                let ok = found.values.filter(\.ok).count
                model.show(ok == found.count ? .success : .error, "\(ok) of \(Fmt.plural(found.count, "model")) available.")
                model.refreshDelegate()
            }
        }
    }
}

extension Delegates.MediaState {
    func list(_ kind: Delegates.MediaKind) -> [String] { kind == .image ? image : video }
}
