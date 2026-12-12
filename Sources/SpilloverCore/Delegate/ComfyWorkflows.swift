import Foundation

/// A ComfyUI server's models and its own workflow library, so templates need not be written by hand:
///
/// - `refreshComfyModels` reads each server's model files live (`/api/models/diffusion_models`
///   and `checkpoints`) and which of the server's official workflows (`/templates/index.json`,
///   `/templates/<name>.json`) load each one. What a model is for comes from those workflows (the
///   library's own category), never from its file name.
/// - `importOfficialWorkflow` turns one of those workflows, saved in the editor's format, into an
///   API-format template with the usual `{{prompt}}`-style placeholders (`ComfyEditor`).
///
/// Everything a server sends is untrusted: node types must be ones its `/object_info` lists, names
/// are checked, and nothing in a workflow is run here.
extension Delegates {
    /// A model file on a ComfyUI server, and whether delegates can use it.
    public struct ComfyModel: Codable, Equatable, Sendable {
        public enum Status: String, Codable, Sendable {
            /// A template runs it.
            case usable
            /// The server's library has an image or video workflow for it, not imported yet.
            case importable
            /// Its workflows make something else (music, 3D, ...).
            case unused
            /// No workflow in the library loads it.
            case none
        }

        public let file: String
        /// `diffusion_models` or `checkpoints`.
        public let folder: String
        public let provider: String
        public let status: Status
        /// What it makes, from the workflow that runs it (usable and importable only).
        public let kind: MediaKind?
        /// Usable: the templates that run it.
        public let templates: [String]
        /// The library's workflows that load it (or a copy at another precision), best first.
        public let official: [String]
        /// The library's category of the first of them: image, video, audio, 3d, ...
        public let family: String?
        /// Whether the person lets delegates run it. One that is not is only listed: never
        /// picked, checked or run.
        public let allowed: Bool
    }

    /// What `importOfficialWorkflow` saved.
    public struct OfficialImport: Encodable, Equatable, Sendable {
        public let template: WorkflowInfo
        /// The model file it runs.
        public let model: String
        /// What was changed to fit the server, in plain words.
        public let notes: [String]
    }

    /// What the last look at a server found: its files and its library's model references.
    struct ComfyServerFacts: Codable, Equatable {
        struct File: Codable, Equatable {
            let file: String
            let folder: String
        }

        var files: [File] = []
        /// A fingerprint of the library index the references come from.
        var indexKey: String?
        /// Model file name -> workflows that load it.
        var refs: [String: [String]] = [:]
        /// Workflow -> its library category.
        var families: [String: String] = [:]
        var checkedAt: Double = 0
    }

    static let modelFolders = ["diffusion_models", "checkpoints"]

    var comfyModelsFile: URL { folder.appendingPathComponent("comfy-models.json") }

    func loadComfyFacts() -> [String: ComfyServerFacts] {
        guard let data = try? Data(contentsOf: comfyModelsFile) else { return [:] }
        return (try? JSONDecoder().decode([String: ComfyServerFacts].self, from: data)) ?? [:]
    }

    /// The models of every ComfyUI server as last seen, with their status from the templates now.
    public func comfyModels() -> [ComfyModel] { comfyModels(config: load(), facts: loadComfyFacts()) }

    func comfyModels(config: Config, facts: [String: ComfyServerFacts]) -> [ComfyModel] {
        let templates = workflows()
        var files: [String: Set<String>] = [:]
        for t in templates { files[t.name] = Set(Self.modelFiles(in: template(t.name)?["workflow"] ?? [:])) }
        return config.providers.filter { $0.kind == .comfyui }.flatMap { p in
            Self.comfyRows(
                provider: p.name, facts: facts[p.name] ?? ComfyServerFacts(), templates: templates.filter { $0.provider == p.name }, files: files,
                allowed: allowedFiles(p))
        }
    }

    static func comfyRows(
        provider: String, facts: ComfyServerFacts, templates: [WorkflowInfo], files: [String: Set<String>], allowed: Set<String>
    ) -> [ComfyModel] {
        let stems = Dictionary(grouping: facts.refs.keys, by: modelStem)
        return facts.files.map { f in
            let mine = templates.filter { files[$0.name]?.contains(f.file) ?? false }
            // Workflows that load this file, then ones that load the same weights at another precision.
            var official = facts.refs[f.file] ?? []
            for other in (stems[modelStem(f.file)] ?? []).sorted() where other != f.file { official += facts.refs[other] ?? [] }
            official = unique(official).sorted { rank($0, facts) < rank($1, facts) }
            let family = official.first.flatMap { facts.families[$0] }
            let media = official.first { MediaKind(rawValue: facts.families[$0] ?? "") != nil }
            let status: ComfyModel.Status = !mine.isEmpty ? .usable : media != nil ? .importable : official.isEmpty ? .none : .unused
            return ComfyModel(
                file: f.file, folder: f.folder, provider: provider, status: status,
                kind: mine.first?.kind ?? media.flatMap { MediaKind(rawValue: facts.families[$0] ?? "") },
                templates: mine.map(\.name), official: Array(official.prefix(8)), family: family, allowed: allowed.contains(f.file))
        }
    }

    /// Image and video workflows first, then the plain ones (`image_<model>` before variants).
    private static func rank(_ name: String, _ facts: ComfyServerFacts) -> (Int, Int, Int, String) {
        let family = facts.families[name] ?? ""
        return (MediaKind(rawValue: family) == nil ? 1 : 0, name.lowercased().hasPrefix(family + "_") ? 0 : 1, name.count, name)
    }

    /// Reads each ComfyUI server's model files live, and which library workflows load them (the
    /// library is read again only when its index changed). A server that does not answer keeps
    /// what was last seen.
    @discardableResult
    public func refreshComfyModels(_ server: String? = nil) -> [ComfyModel] {
        let config = load()
        var facts = loadComfyFacts()
        for p in config.providers where p.kind == .comfyui && (server == nil || p.name == server) {
            let base = Self.trimmedBase(p.baseURL)
            var seen = facts[p.name] ?? ComfyServerFacts()
            var files: [ComfyServerFacts.File] = []
            var answered = false
            for folder in Self.modelFolders {
                guard let reply = try? http("GET", base + "/api/models/" + folder, timeout: 30), reply.status == 200,
                    let names = try? JSONSerialization.jsonObject(with: Data(reply.body.utf8)) as? [Any]
                else { continue }
                answered = true
                files += names.compactMap { $0 as? String }.filter { Self.isSafeFileName($0) && Self.isModelFile($0) }
                    .sorted().map { ComfyServerFacts.File(file: $0, folder: folder) }
            }
            guard answered else { continue }
            seen.files = files
            if let reply = try? http("GET", base + "/templates/index.json", timeout: 60), reply.status == 200 {
                let key = Self.fingerprint(reply.body)
                if key != seen.indexKey, let library = Self.library(reply.body) {
                    (seen.refs, seen.families) = readLibrary(base, library)
                    seen.indexKey = key
                }
            }
            seen.checkedAt = Date().timeIntervalSince1970
            facts[p.name] = seen
        }
        for name in facts.keys where !config.providers.contains(where: { $0.name == name && $0.kind == .comfyui }) { facts[name] = nil }
        try? SafeFS.ensureDir(folder)
        if let data = try? JSONEncoder().encode(facts) { try? SafeFS.writeAtomic(data, to: comfyModelsFile) }
        let rows = comfyModels(config: config, facts: facts)
        return server.map { s in rows.filter { $0.provider == s } } ?? rows
    }

    /// The library's workflows and their categories, from `/templates/index.json`.
    static func library(_ body: String) -> [(name: String, family: String)]? {
        // An index is a few hundred kB; a server's answer is untrusted, so it is capped, and so is
        // the number of workflows read from it (each one is fetched).
        guard body.utf8.count <= 4 << 20,
            let cats = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [Any]
        else { return nil }
        var out: [(String, String)] = []
        for case let cat as [String: Any] in cats {
            let family = (cat["type"] as? String ?? "").lowercased()
            for case let t as [String: Any] in cat["templates"] as? [Any] ?? [] {
                guard let name = t["name"] as? String, isTemplateName(name) else { continue }
                out.append((name, family.allSatisfy { $0.isLetter || $0.isNumber } ? family : ""))
            }
        }
        return Array(out.prefix(1500))
    }

    /// Fetches every workflow of a library in one curl run (several at a time, each at most 8 MB)
    /// and notes which model files each loads.
    private func readLibrary(_ base: String, _ library: [(name: String, family: String)]) -> ([String: [String]], [String: String]) {
        guard let curl = tool("curl"), !library.isEmpty else { return ([:], [:]) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("spillover-library-\(UUID().uuidString.prefix(8))")
        guard (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else { return ([:], [:]) }
        defer { try? FileManager.default.removeItem(at: dir) }
        var args = ["-sS", "-f", "--parallel", "--parallel-max", "6", "-m", "180", "--max-filesize", String(8 << 20), "--proto", "=http,https"]
        for (i, t) in library.enumerated() {
            args += ["-o", dir.appendingPathComponent("\(i).json").path, "--url", base + "/templates/" + Self.pathEscaped(t.name) + ".json"]
        }
        _ = runner.run(curl, args, env: nil, timeout: 200)
        var refs: [String: [String]] = [:]
        var families: [String: String] = [:]
        for (i, t) in library.enumerated() {
            families[t.name] = t.family
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("\(i).json")), data.count <= 8 << 20,
                let obj = try? JSONSerialization.jsonObject(with: data)
            else { continue }
            for file in Self.modelFiles(in: obj) { refs[file, default: []].append(t.name) }
        }
        for k in refs.keys { refs[k] = Self.unique(refs[k]!) }
        return (refs, families)
    }

    /// The model file names a workflow mentions (download addresses included, by their last part).
    static func modelFiles(in value: Any) -> [String] {
        var found = Set<String>()
        func walk(_ v: Any) {
            switch v {
            case let s as String:
                guard isModelFile(s.split(separator: "?").first.map(String.init) ?? s) else { return }
                let last = String((s.split(separator: "?").first ?? Substring(s)).split(separator: "/").last ?? Substring(s))
                if isSafeFileName(last) { found.insert(last) }
            case let d as [String: Any]: d.values.forEach(walk)
            case let a as [Any]: a.forEach(walk)
            default: break
            }
        }
        walk(value)
        return found.sorted()
    }

    /// A model file's name without its precision or quantisation (`fp8`, `bf16`, `int8`, ...), to
    /// find the same weights saved another way.
    static func modelStem(_ file: String) -> String {
        let drop: Set<String> = [
            "fp4", "fp8", "fp16", "bf16", "fp32", "nvfp4", "mxfp4", "int4", "int8", "e4m3fn", "e5m2", "fast", "scaled", "mixed",
            "fp8mixed", "fp8scaled", "convrot", "awq", "gguf",
        ]
        let stem = ((file as NSString).deletingPathExtension).lowercased()
            .replacingOccurrences(of: "[-_.]q[0-9]+(_[a-z0-9]{1,2})*$", with: "", options: .regularExpression)
        return stem.split { $0 == "_" || $0 == "-" }.map(String.init).filter { !drop.contains($0) }
            .joined(separator: "_")
    }

    /// A workflow name from a library: letters, digits, `_`, `-` and `.`, no folders.
    static func isTemplateName(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 120 && !s.hasPrefix(".") && !s.contains("..")
            && s.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) && $0.isASCII || "_-.".unicodeScalars.contains($0) }
    }

    /// A template name for a library workflow: lowercase, `-` between words.
    static func localName(_ official: String) -> String {
        String(official.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" })
    }

    static func trimmedBase(_ s: String) -> String { s.hasSuffix("/") ? String(s.dropLast()) : s }

    /// FNV-1a, to tell whether a library index changed.
    static func fingerprint(_ s: String) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 {
            h ^= UInt64(b)
            h = h &* 0x100_0000_01b3
        }
        return String(h, radix: 16)
    }

    /// The ComfyUI provider named (or at the address given), or the only one.
    func comfyServer(_ server: String?, config: Config) throws -> Provider {
        let servers = config.providers.filter { $0.kind == .comfyui }
        let provider: Provider? = server.map { s in servers.first { $0.name == s || Self.trimmedBase($0.baseURL) == Self.trimmedBase(s) } }
            ?? (servers.count == 1 ? servers[0] : nil)
        guard let provider else {
            throw MediaError(
                server == nil && servers.count > 1
                    ? "Say which ComfyUI server runs it: --server " + servers.map(\.name).joined(separator: "|")
                    : "No ComfyUI server \(server.map { "'\($0)'" } ?? "yet"). Add one: spillover delegate provider add <name> comfyui <url>")
        }
        return provider
    }

    /// Takes in one of a server's own library workflows as a template. It is converted from the
    /// editor's format with the server's `/object_info`, pointed at the model files the server has,
    /// and given placeholders. `model` picks the model when the workflow offers several; `fast`
    /// turns on the workflow's own speed-up switch (a LoRA), when it has one.
    @discardableResult
    public func importOfficialWorkflow(
        server: String?, template official: String, name: String? = nil, kind: MediaKind? = nil, model: String? = nil, fast: Bool = false
    ) throws -> OfficialImport {
        guard Self.isTemplateName(official) else { throw MediaError("'\(official)' is not a workflow name from a ComfyUI library.") }
        let local = name ?? Self.localName(official)
        guard McpLogins.isName(local) else { throw DelegateError.badName(local) }
        if let model, !(Self.isSafeFileName(model) && Self.isModelFile(model)) { throw MediaError("'\(model)' is not a model file name.") }
        let p = try comfyServer(server, config: load())
        let base = Self.trimmedBase(p.baseURL)
        let index = try? http("GET", base + "/templates/index.json", timeout: 60)
        let family = index.flatMap { $0.status == 200 ? Self.library($0.body) : nil }?.first { $0.name == official }?.family
        let k: MediaKind
        if let family, !family.isEmpty {
            guard let fk = MediaKind(rawValue: family) else {
                throw MediaError("'\(official)' is a \(family) workflow; delegates make only images and video.")
            }
            if let kind, kind != fk { throw MediaError("'\(official)' makes \(fk == .image ? "images" : "video"), not \(kind == .image ? "images" : "video").") }
            k = fk
        } else if let kind {
            k = kind
        } else {
            throw MediaError("'\(official)' is not in \(p.name)'s workflow library. Say what it makes: --kind image|video")
        }
        let reply = try http("GET", base + "/templates/" + Self.pathEscaped(official) + ".json", timeout: 60)
        guard reply.status == 200, reply.body.utf8.count <= 8 << 20, let editor = Self.object(reply.body) else {
            throw MediaError("\(p.name) has no workflow named '\(official)' (HTTP \(reply.status)).")
        }
        let infoReply = try http("GET", base + "/object_info", timeout: 120)
        guard infoReply.status == 200, let objectInfo = Self.object(infoReply.body) else {
            throw MediaError("\(p.name) did not list its nodes (HTTP \(infoReply.status)).")
        }
        let c = try ComfyEditor.convert(editor, objectInfo: objectInfo, kind: k, model: model, fast: fast)
        var out: [String: Any] = ["kind": k.rawValue, "provider": p.name, "workflow": c.graph, "source": ["template": official, "model": c.model]]
        if let fps = c.fps { out["fps"] = fps }
        if let frames = c.frames { out["frames"] = frames }
        if !c.defaults.isEmpty { out["defaults"] = c.defaults }
        try keepAllowedList(p)
        try SafeFS.ensureDir(workflowsFolder)
        let written = try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])
        try SafeFS.writeAtomic(written, to: workflowsFolder.appendingPathComponent(local + ".json"))
        let info = WorkflowInfo(name: local, kind: k, provider: p.name, placeholders: Self.placeholders(in: c.graph))
        var notes = c.notes
        if !allowedFiles(load().providers.first { $0.name == p.name } ?? p).contains(c.model) {
            notes.append("\(c.model) is not allowed yet, so delegates won't run it. Allow it: spillover delegate media allow \(p.name) \(c.model)")
        }
        return OfficialImport(template: info, model: c.model, notes: notes)
    }

    /// Writes down a server's allowed files before a new template could widen the list a server
    /// that never had one takes from its templates.
    func keepAllowedList(_ p: Provider) throws {
        guard p.allowed == nil else { return }
        let files = allowedFiles(p).sorted()
        try change { config in
            if let i = config.providers.firstIndex(where: { $0.name == p.name }), config.providers[i].allowed == nil {
                config.providers[i].allowed = files
            }
        }
    }
}

/// ComfyUI's editor format (what `/templates/<name>.json` serves) to the API format a template
/// holds, with the server's `/object_info` saying which inputs are widgets and in what order.
///
/// It expands subgraphs (their inner nodes get `outer:inner` ids, as ComfyUI's own export does),
/// follows reroutes, passes bypassed nodes through and leaves muted ones out, drops notes, folds
/// primitive and switch nodes into the values they give, and keeps only the one output (and what it
/// needs) that runs the chosen model. Model files the server has under another precision replace
/// the workflow's. Then it marks the placeholders: `{{prompt}}`, `{{negative}}`, `{{seed}}`,
/// `{{width}}`, `{{height}}`, `{{frames}}` and `{{image}}` (one input image; others are left out).
///
/// Limits: a dynamic input whose choice brings several widgets of its own takes their defaults; a
/// workflow that needs a node the server lacks, or a model file it lacks, is refused.
enum ComfyEditor {
    struct Converted {
        var graph: [String: Any]
        var model: String
        var fps: Double?
        var frames: [String: Any]?
        var defaults: [String: Any]
        var notes: [String]
    }

    typealias Graph = [String: [String: Any]]
    typealias MediaError = Delegates.MediaError

    /// Editor-only nodes: never sent to the server.
    static let editorOnly: Set<String> = ["Note", "MarkdownNote", "Reroute", "PrimitiveNode"]
    static let primitives: Set<String> = ["PrimitiveInt", "PrimitiveFloat", "PrimitiveString", "PrimitiveStringMultiline", "PrimitiveBoolean"]
    static let controls: Set<String> = ["fixed", "increment", "decrement", "randomize"]
    static let widgetTypes: Set<String> = ["INT", "FLOAT", "STRING", "BOOLEAN", "COMBO", "COMFY_DYNAMICCOMBO_V3"]
    static let mainModelInputs: Set<String> = ["unet_name", "ckpt_name"]
    static let frameInputs: Set<String> = ["length", "frames", "num_frames", "video_length", "frame_count"]

    struct Link {
        let origin: Int
        let slot: Int
    }

    final class Scope {
        let nodes: [Int: [String: Any]]
        let order: [Int]
        let links: [Int: Link]
        let prefix: String
        let definition: [String: Any]?
        let parent: Scope?
        let instance: [String: Any]?
        /// Values an instance holds for its subgraph's widget inputs (older editors keep them there).
        let promoted: [String: Any]
        let depth: Int

        init(_ graph: [String: Any], prefix: String, parent: Scope?, instance: [String: Any]?, depth: Int) {
            var nodes: [Int: [String: Any]] = [:]
            for case let n as [String: Any] in graph["nodes"] as? [Any] ?? [] {
                if let id = ComfyEditor.int(n["id"]) { nodes[id] = n }
            }
            self.nodes = nodes
            order = nodes.keys.sorted()
            links = ComfyEditor.links(graph["links"])
            self.prefix = prefix
            definition = parent == nil ? nil : graph
            self.parent = parent
            self.instance = instance
            promoted = instance.map { ComfyEditor.promoted(graph, $0) } ?? [:]
            self.depth = depth
        }
    }

    enum Source {
        case link(String, Int)
        case value(Any)
        case none
    }

    static func convert(_ editor: [String: Any], objectInfo: [String: Any], kind: Delegates.MediaKind, model: String?, fast: Bool) throws
        -> Converted
    {
        guard editor["nodes"] is [Any] else {
            throw MediaError("This is not a workflow in ComfyUI's editor format.")
        }
        do {
            return try Converter(editor, objectInfo, kind: kind, model: model, fast: fast, bypassed: false).run()
        } catch let e as MediaError where e.retry && hasBypassed(editor) {
            // The model asked for may sit on a branch the workflow ships switched off.
            return try Converter(editor, objectInfo, kind: kind, model: model, fast: fast, bypassed: true).run()
        }
    }

    static func hasBypassed(_ editor: [String: Any]) -> Bool {
        var all = editor["nodes"] as? [Any] ?? []
        for case let s as [String: Any] in (editor["definitions"] as? [String: Any])?["subgraphs"] as? [Any] ?? [] { all += s["nodes"] as? [Any] ?? [] }
        return all.contains { int(($0 as? [String: Any])?["mode"]) == 4 }
    }

    final class Converter {
        let editor: [String: Any]
        let info: [String: Any]
        let kind: Delegates.MediaKind
        let model: String?
        let fast: Bool
        let bypassed: Bool
        var subgraphs: [String: [String: Any]] = [:]
        var graph: Graph = [:]
        var notes: [String] = []
        var switchedOn = 0

        init(_ editor: [String: Any], _ info: [String: Any], kind: Delegates.MediaKind, model: String?, fast: Bool, bypassed: Bool) {
            self.editor = editor
            self.info = info
            self.kind = kind
            self.model = model
            self.fast = fast
            self.bypassed = bypassed
            for case let s as [String: Any] in (editor["definitions"] as? [String: Any])?["subgraphs"] as? [Any] ?? [] {
                if let id = s["id"] as? String { subgraphs[id] = s }
            }
        }

        func spec(_ type: String) -> [String: Any] { info[type] as? [String: Any] ?? [:] }

        func run() throws -> Converted {
            try expand(Scope(editor, prefix: "", parent: nil, instance: nil, depth: 0))
            simplify()
            let (output, mains) = try chooseOutput()
            keepOnly(output)
            var chosen = ""
            for (id, input, file) in mains {
                setInput(id, input, file)
                if chosen.isEmpty { chosen = file }
            }
            try fitModelFiles()
            try oneInputImage(output)
            keepOnly(output)
            var defaults: [String: Any] = [:]
            markPrompts(&defaults)
            let (fps, frames) = markSizesSeedsAndFrames(&defaults)
            keepOnly(output)  // what only fed a placeholder now
            for (id, n) in graph where ComfyEditor.isSaver(n["class_type"] as? String ?? "", spec(n["class_type"] as? String ?? ""), kind) {
                if inputs(id)["filename_prefix"] != nil { setInput(id, "filename_prefix", kind == .image ? "spillover" : "video/spillover") }
            }
            if fast { notes.append(switchedOn > 0 ? "Turned on the workflow's speed-up LoRA." : "The workflow has no speed-up switch; it runs as it comes.") }
            if bypassed { notes.append("Uses a part of the workflow that ships switched off.") }
            if !Delegates.placeholders(in: graph).contains("prompt") { notes.append("Found no prompt to fill in; every run makes the same thing.") }
            guard graph.count <= 2000 else { throw MediaError("The workflow is too large.") }
            return Converted(graph: graph, model: chosen, fps: fps, frames: frames, defaults: defaults, notes: notes)
        }

        // MARK: Expanding

        func expand(_ scope: Scope) throws {
            for id in scope.order {
                let node = scope.nodes[id]!
                guard let type = node["type"] as? String else { continue }
                let mode = ComfyEditor.int(node["mode"]) ?? 0
                if ComfyEditor.editorOnly.contains(type) || mode == 2 || (mode == 4 && !bypassed) { continue }
                if let def = subgraphs[type] {
                    try expand(try inner(scope, id, node, def))
                    continue
                }
                guard ComfyEditor.isClassName(type), info[type] is [String: Any] else {
                    throw MediaError("The workflow needs the node '\(ComfyEditor.shown(type))', which this server doesn't have.")
                }
                guard graph.count < 2000 else { throw MediaError("The workflow is too large.") }
                var inputs = ComfyEditor.widgets(node["widgets_values"], spec: spec(type))
                for case let input as [String: Any] in node["inputs"] as? [Any] ?? [] {
                    guard let name = input["name"] as? String, ComfyEditor.isInputName(name), let link = ComfyEditor.int(input["link"]) else { continue }
                    switch resolve(scope, link) {
                    case .link(let src, let slot): inputs[name] = [src, slot]
                    case .value(let v): inputs[name] = v
                    case .none: break  // a widget keeps its own value
                    }
                }
                if fast, type == "PrimitiveBoolean", ComfyEditor.isSpeedSwitch(node["title"] as? String ?? "") {
                    inputs["value"] = true
                    switchedOn += 1
                }
                graph[scope.prefix + String(id)] = ["class_type": type, "inputs": inputs]
            }
        }

        func inner(_ scope: Scope, _ id: Int, _ node: [String: Any], _ def: [String: Any]) throws -> Scope {
            guard scope.depth < 8 else { throw MediaError("The workflow nests subgraphs too deeply.") }
            return Scope(def, prefix: scope.prefix + String(id) + ":", parent: scope, instance: node, depth: scope.depth + 1)
        }

        /// Where a link's value comes from, through subgraph edges, reroutes and bypassed nodes.
        func resolve(_ scope: Scope, _ linkID: Int, _ hops: Int = 0) -> Source {
            guard hops < 64, let l = scope.links[linkID] else { return .none }
            if l.origin == -10 {
                // One of the subgraph's own inputs: whatever feeds the instance's input of that name.
                guard let parent = scope.parent, let instance = scope.instance, let def = scope.definition else { return .none }
                let subInputs = def["inputs"] as? [[String: Any]] ?? []
                guard l.slot >= 0, l.slot < subInputs.count, let name = subInputs[l.slot]["name"] as? String else { return .none }
                let outer = (instance["inputs"] as? [[String: Any]] ?? []).first { $0["name"] as? String == name }
                if let up = ComfyEditor.int(outer?["link"]) {
                    let s = resolve(parent, up, hops + 1)
                    if case .none = s {} else { return s }
                }
                if fast, ComfyEditor.isSpeedSwitch(subInputs[l.slot]["label"] as? String ?? ""), ComfyEditor.isBool(scope.promoted[name]) {
                    return .value(true)
                }
                return scope.promoted[name].map { .value($0) } ?? .none
            }
            guard let n = scope.nodes[l.origin], let type = n["type"] as? String else { return .none }
            let mode = ComfyEditor.int(n["mode"]) ?? 0
            switch type {
            case "Reroute":
                let first = (n["inputs"] as? [[String: Any]])?.first.flatMap { ComfyEditor.int($0["link"]) }
                return first.map { resolve(scope, $0, hops + 1) } ?? .none
            case "PrimitiveNode":
                return ((n["widgets_values"] as? [Any])?.first).map { .value($0) } ?? .none
            default:
                break
            }
            if mode == 2 { return .none }
            if mode == 4 && !bypassed {
                // Passed through: the input of the same type as the output.
                let outs = n["outputs"] as? [[String: Any]] ?? []
                let want = l.slot < outs.count ? outs[l.slot]["type"] as? String : nil
                let ins = n["inputs"] as? [[String: Any]] ?? []
                let same = l.slot < ins.count && ins[l.slot]["type"] as? String == want ? ins[l.slot] : ins.first { $0["type"] as? String == want }
                guard let up = same.flatMap({ ComfyEditor.int($0["link"]) }) else { return .none }
                return resolve(scope, up, hops + 1)
            }
            if let def = subgraphs[type] {
                guard let sub = try? inner(scope, l.origin, n, def) else { return .none }
                let outs = def["outputs"] as? [[String: Any]] ?? []
                guard l.slot < outs.count, let id = ComfyEditor.int((outs[l.slot]["linkIds"] as? [Any])?.first) else { return .none }
                return resolve(sub, id, hops + 1)
            }
            return .link(scope.prefix + String(l.origin), l.slot)
        }

        // MARK: Simplifying

        func inputs(_ id: String) -> [String: Any] { graph[id]?["inputs"] as? [String: Any] ?? [:] }
        func type(_ id: String) -> String { graph[id]?["class_type"] as? String ?? "" }

        func setInput(_ id: String, _ name: String, _ value: Any?) {
            guard var n = graph[id] else { return }
            var i = n["inputs"] as? [String: Any] ?? [:]
            i[name] = value
            n["inputs"] = i
            graph[id] = n
        }

        /// Primitive nodes become their values, and a switch set by a value becomes the side it picks.
        func simplify() {
            for _ in 0..<50 {
                var replace: [String: Any] = [:]
                for id in graph.keys {
                    let i = inputs(id)
                    if ComfyEditor.primitives.contains(type(id)), let v = i["value"], ComfyEditor.link(v) == nil { replace[id] = v }
                    if type(id) == "ComfySwitchNode", let s = i["switch"], ComfyEditor.link(s) == nil, let on = ComfyEditor.bool(s),
                        let pick = i[on ? "on_true" : "on_false"]
                    {
                        replace[id] = pick
                    }
                }
                var changed = false
                for id in graph.keys {
                    for (name, v) in inputs(id) {
                        guard let (src, slot) = ComfyEditor.link(v), slot == 0, let r = replace[src] else { continue }
                        setInput(id, name, r)
                        changed = true
                    }
                }
                if !changed { return }
            }
        }

        func ancestors(_ id: String) -> Set<String> {
            var seen: Set<String> = [id]
            var stack = [id]
            while let n = stack.popLast() {
                for v in inputs(n).values {
                    guard let (src, _) = ComfyEditor.link(v), graph[src] != nil, !seen.contains(src) else { continue }
                    seen.insert(src)
                    stack.append(src)
                }
            }
            return seen
        }

        func keepOnly(_ output: String) {
            let keep = ancestors(output)
            graph = graph.filter { keep.contains($0.key) }
        }

        /// Whether a node has every input it can't run without, all the way up.
        func complete(_ id: String, _ memo: inout [String: Bool]) -> Bool {
            if let m = memo[id] { return m }
            memo[id] = false
            let i = inputs(id)
            let required = (spec(type(id))["input"] as? [String: Any])?["required"] as? [String: Any] ?? [:]
            for (name, def) in required {
                guard let d = def as? [Any], let t = d.first, !ComfyEditor.isWidget(t, ComfyEditor.options(d)) else { continue }
                if let s = t as? String, s.hasPrefix("COMFY_") { continue }  // grown or matched inputs
                guard i[name] != nil else { return false }
            }
            for v in i.values {
                guard let (src, _) = ComfyEditor.link(v) else { continue }
                guard graph[src] != nil, complete(src, &memo) else { return false }
            }
            memo[id] = true
            return true
        }

        // MARK: Choosing what to keep

        /// The model loaders an output depends on, with the file the server has for each (nil: none).
        func mains(_ output: String) -> [(String, String, String, String?)] {
            ancestors(output).sorted(by: ComfyEditor.idOrder).flatMap { id in
                inputs(id).filter { ComfyEditor.mainModelInputs.contains($0.key) }.compactMap { (k, v) -> (String, String, String, String?)? in
                    guard let file = v as? String else { return nil }
                    return (id, k, file, serverFile(file, type(id), k))
                }
            }
        }

        /// The one output to keep, and the main model files to point its loaders at.
        func chooseOutput() throws -> (String, [(String, String, String)]) {
            var memo: [String: Bool] = [:]
            let outputs = graph.keys.filter { ComfyEditor.isSaver(type($0), spec(type($0)), kind) }.sorted(by: ComfyEditor.idOrder)
            guard !outputs.isEmpty else {
                throw MediaError("The workflow saves no \(kind == .image ? "images" : "video").", retry: true)
            }
            var seen: [String] = []
            for o in outputs where complete(o, &memo) {
                let m = mains(o)
                guard !m.isEmpty else { continue }
                seen += m.map(\.2)
                if let model {
                    if let hit = m.first(where: { $0.3 == model }) {
                        return (o, m.map { ($0.0, $0.1, $0.0 == hit.0 && $0.1 == hit.1 ? model : $0.3 ?? $0.2) })
                    }
                    let missing = m.filter { $0.3 == nil }
                    if missing.count == 1, ComfyEditor.choices(spec(type(missing[0].0)), missing[0].1)?.contains(model) ?? false {
                        notes.append("Runs \(model) where the workflow had \(missing[0].2).")
                        return (o, m.map { ($0.0, $0.1, $0.3 ?? model) })
                    }
                } else if m.allSatisfy({ $0.3 != nil }) {
                    for x in m where x.3 != x.2 { notes.append("Uses \(x.3!), the server's copy of \(x.2).") }
                    return (o, m.map { ($0.0, $0.1, $0.3!) })
                }
            }
            let named = Delegates.unique(seen)
            if let model {
                throw MediaError(
                    "This workflow does not run \(model)" + (named.isEmpty ? "." : "; it runs \(named.joined(separator: ", ")).")
                        + " Pick one of those with --model, or another workflow.", retry: true)
            }
            throw MediaError(
                named.isEmpty
                    ? "Found no part of the workflow that saves \(kind == .image ? "an image" : "a video") from a model on this server."
                    : "This server lacks the model the workflow loads (\(named.joined(separator: ", "))). Name the file to use instead with --model.",
                retry: true)
        }

        /// The file the server offers for an input: the same name, else the one copy of the same
        /// weights at another precision.
        func serverFile(_ file: String, _ type: String, _ input: String) -> String? {
            guard let choices = ComfyEditor.choices(spec(type), input) else { return file }
            if choices.contains(file) { return file }
            let stem = Delegates.modelStem(file)
            let same = choices.filter { Delegates.isModelFile($0) && Delegates.modelStem($0) == stem }
            return same.count == 1 ? same[0] : nil
        }

        /// Points every other model file at the server's copy, or refuses with what is missing.
        func fitModelFiles() throws {
            var missing: [String] = []
            for id in graph.keys.sorted(by: ComfyEditor.idOrder) {
                for (k, v) in inputs(id).sorted(by: { $0.key < $1.key }) {
                    guard let file = v as? String, Delegates.isModelFile(file) else { continue }
                    guard let have = serverFile(file, type(id), k) else {
                        missing.append(file)
                        continue
                    }
                    if have != file {
                        setInput(id, k, have)
                        notes.append("Uses \(have), the server's copy of \(file).")
                    }
                }
            }
            if !missing.isEmpty {
                throw MediaError("This server lacks files the workflow needs: \(Delegates.unique(missing).joined(separator: ", ")).")
            }
            notes = Delegates.unique(notes)
        }

        /// One input image, `{{image}}`: the main one. The others are left out, with what can't run
        /// without them.
        func oneInputImage(_ output: String) throws {
            let loads = graph.keys.filter { type($0) == "LoadImage" }
            guard !loads.isEmpty else { return }
            var feeds: [String: [String]] = [:]
            for id in graph.keys {
                for (name, v) in inputs(id) {
                    if let (src, _) = ComfyEditor.link(v), type(src) == "LoadImage" { feeds[src, default: []].append(name) }
                }
            }
            // An input named like a second one (image2, image_1, last_frame) is not the main one.
            let secondary = { (id: String) in
                (feeds[id] ?? []).allSatisfy { $0.last?.isNumber == true || $0.contains("last") || $0.contains("end") }
            }
            let main = loads.sorted { secondary($0) != secondary($1) ? !secondary($0) : ComfyEditor.idOrder($0, $1) }.first!
            setInput(main, "image", "{{image}}")
            setInput(main, "upload", nil)
            for other in loads where other != main { drop(other) }
            if loads.count > 1 { notes.append("Takes one input image; the workflow's other image inputs were left out.") }
            guard graph[output] != nil else { throw MediaError("The workflow needs more than one input image.") }
        }

        /// Removes a node; an optional input fed by it is cleared, a node that needs it goes too.
        func drop(_ id: String) {
            guard graph.removeValue(forKey: id) != nil else { return }
            for other in graph.keys.sorted() where graph[other] != nil {
                for (name, v) in inputs(other) {
                    guard let (src, _) = ComfyEditor.link(v), src == id else { continue }
                    let required = (spec(type(other))["input"] as? [String: Any])?["required"] as? [String: Any] ?? [:]
                    if required[name] != nil { drop(other) } else { setInput(other, name, nil) }
                }
            }
        }

        // MARK: Placeholders

        func consumers() -> [String: [(String, String)]] {
            var out: [String: [(String, String)]] = [:]
            for id in graph.keys {
                for (name, v) in inputs(id) { if let (src, _) = ComfyEditor.link(v) { out[src, default: []].append((id, name)) } }
            }
            return out
        }

        func outputs(_ id: String) -> [String] { spec(type(id))["output"] as? [String] ?? [] }

        /// Whether a text encoder's result reaches a sampler's negative side only.
        func isNegative(_ id: String, _ users: [String: [(String, String)]]) -> Bool {
            var stack = [id], seen: Set<String> = [id]
            var positive = false, negative = false
            while let n = stack.popLast() {
                for (user, input) in users[n] ?? [] {
                    let name = input.lowercased()
                    if name.contains("negative") {
                        negative = true
                    } else if name.contains("positive") {
                        positive = true
                    } else if outputs(user).contains("CONDITIONING"), !seen.contains(user) {
                        seen.insert(user)
                        stack.append(user)
                    } else {
                        positive = true
                    }
                }
            }
            return negative && !positive
        }

        func markPrompts(_ defaults: inout [String: Any]) {
            let users = consumers()
            for id in graph.keys.sorted(by: ComfyEditor.idOrder) where outputs(id).contains("CONDITIONING") {
                let negativeNode = isNegative(id, users)
                for (name, v) in inputs(id) {
                    guard v is String, ComfyEditor.link(v) == nil, let def = ComfyEditor.inputSpec(spec(type(id)), name),
                        def.first as? String == "STRING", ComfyEditor.options(def)["multiline"] as? Bool == true
                    else { continue }
                    if name.lowercased().contains("negative") || negativeNode {
                        if defaults["negative"] == nil, let text = v as? String, !text.isEmpty { defaults["negative"] = text }
                        setInput(id, name, "{{negative}}")
                    } else {
                        setInput(id, name, "{{prompt}}")
                    }
                }
            }
        }

        func markSizesSeedsAndFrames(_ defaults: inout [String: Any]) -> (Double?, [String: Any]?) {
            var size: [String: Int] = [:]
            var fps: Double?
            var frames: [String: Any]?
            for id in graph.keys.sorted(by: ComfyEditor.idOrder) {
                for (name, v) in inputs(id) {
                    let link = ComfyEditor.link(v)
                    switch name {
                    case "seed", "noise_seed":
                        if link == nil || type(link!.0) != "LoadImage" { setInput(id, name, "{{seed}}") }
                    case "width", "height":
                        if let (src, slot) = link, type(src) == "ResolutionSelector" {
                            setInput(id, name, slot == 0 ? "{{width}}" : "{{height}}")
                        } else if link == nil, let n = Delegates.number(v), !ComfyEditor.isBool(v) {
                            if size[name] == nil { size[name] = Int(n) }
                            setInput(id, name, "{{\(name)}}")
                        }
                    case "fps", "frame_rate":
                        if link == nil, fps == nil, let n = Delegates.number(v), n > 0, n <= 240 { fps = n }
                    default:
                        guard kind == .video, ComfyEditor.frameInputs.contains(name), outputs(id).contains("LATENT"),
                            let def = ComfyEditor.inputSpec(spec(type(id)), name), def.first as? String == "INT"
                        else { continue }
                        setInput(id, name, "{{frames}}")
                        let o = ComfyEditor.options(def)
                        var rule: [String: Any] = [:]
                        if let step = Delegates.number(o["step"]).map(Int.init), step > 1 {
                            rule["multiple"] = step
                            if let d = Delegates.number(o["default"]).map(Int.init) { rule["offset"] = d % step }
                        }
                        if let lo = Delegates.number(o["min"]).map(Int.init), lo > 1 { rule["min"] = lo }
                        if let hi = Delegates.number(o["max"]).map(Int.init), hi < 100_000 { rule["max"] = hi }
                        if !rule.isEmpty { frames = rule }
                    }
                }
            }
            if kind == .image, let w = size["width"], let h = size["height"] {
                defaults["width"] = w
                defaults["height"] = h
            }
            return (kind == .video ? fps ?? 24 : nil, frames)
        }
    }

    // MARK: Widgets

    /// The node's widget values by input name, in the order `/object_info` lists the inputs (plus
    /// the editor's extra values: the seed's "control after generate" and the upload button).
    static func widgets(_ raw: Any?, spec: [String: Any]) -> [String: Any] {
        let input = spec["input"] as? [String: Any] ?? [:]
        var out: [String: Any] = [:]
        if let named = raw as? [String: Any] {
            for (k, v) in named where isInputName(k) && inputSpec(spec, k).map({ isWidget($0.first!, options($0)) }) == true { out[k] = v }
            return out
        }
        let values = raw as? [Any] ?? []
        var i = 0
        func take(_ section: [String: Any], _ names: [String], _ prefix: String) {
            for name in names {
                guard let def = section[name] as? [Any], let t = def.first, isWidget(t, options(def)) else { continue }
                guard i < values.count else { return }
                let v = values[i]
                i += 1
                out[prefix + name] = v
                let o = options(def)
                if o["control_after_generate"] != nil, i < values.count, let s = values[i] as? String, controls.contains(s) { i += 1 }
                if o.keys.contains(where: { $0.hasSuffix("_upload") }), i < values.count, let s = values[i] as? String,
                    ["image", "video", "audio"].contains(s)
                {
                    i += 1
                }
                guard t as? String == "COMFY_DYNAMICCOMBO_V3", let key = v as? String,
                    let chosen = (o["options"] as? [[String: Any]])?.first(where: { $0["key"] as? String == key }),
                    let nested = chosen["inputs"] as? [String: Any]
                else { continue }
                let sections = ["required", "optional"].map { nested[$0] as? [String: Any] ?? [:] }
                let names = sections.flatMap { s in s.keys.filter { k in (s[k] as? [Any]).map { isWidget($0.first!, options($0)) } ?? false } }
                if names.count == 1 {
                    take(sections[0][names[0]] != nil ? sections[0] : sections[1], names, prefix + name + ".")
                } else {
                    // Their order is not known here: each takes its default.
                    for s in sections {
                        for (n, d) in s {
                            guard let d = d as? [Any], isWidget(d.first!, options(d)) else { continue }
                            out[prefix + name + "." + n] = options(d)["default"] ?? choices(d)?.first
                        }
                    }
                    i = min(values.count, i + names.count)
                }
            }
        }
        let order = spec["input_order"] as? [String: Any] ?? [:]
        for sec in ["required", "optional"] {
            let s = input[sec] as? [String: Any] ?? [:]
            take(s, order[sec] as? [String] ?? s.keys.sorted(), "")
        }
        return out
    }

    static func options(_ def: [Any]) -> [String: Any] { def.count > 1 ? def[1] as? [String: Any] ?? [:] : [:] }

    static func isWidget(_ type: Any, _ options: [String: Any]) -> Bool {
        if options["forceInput"] as? Bool == true { return false }
        if type is [Any] { return true }
        return (type as? String).map(widgetTypes.contains) ?? false
    }

    static func inputSpec(_ spec: [String: Any], _ name: String) -> [Any]? {
        let input = spec["input"] as? [String: Any] ?? [:]
        return ((input["required"] as? [String: Any])?[name] ?? (input["optional"] as? [String: Any])?[name]) as? [Any]
    }

    /// A combo's choices: the old form (a list first) or the new one (`COMBO` with options).
    static func choices(_ def: [Any]) -> [String]? {
        if let list = def.first as? [Any] { return list.compactMap { $0 as? String } }
        if def.first as? String == "COMBO" { return (options(def)["options"] as? [Any])?.compactMap { $0 as? String } }
        return nil
    }

    static func choices(_ spec: [String: Any], _ input: String) -> [String]? { inputSpec(spec, input).flatMap(choices) }

    /// Values an instance holds for its subgraph's widget inputs, matched in order, or none when
    /// they don't line up (newer editors keep the values on the inner nodes).
    static func promoted(_ def: [String: Any], _ instance: [String: Any]) -> [String: Any] {
        guard let values = instance["widgets_values"] as? [Any], !values.isEmpty else { return [:] }
        var out: [String: Any] = [:]
        var i = 0
        for input in def["inputs"] as? [[String: Any]] ?? [] {
            guard let type = input["type"] as? String, widgetTypes.contains(type), let name = input["name"] as? String else { continue }
            guard i < values.count else { return [:] }
            out[name] = values[i]
            i += 1
            if type == "INT", i < values.count, let s = values[i] as? String, controls.contains(s) { i += 1 }
        }
        return i == values.count ? out : [:]
    }

    /// A save node of this kind (not a preview).
    static func isSaver(_ type: String, _ spec: [String: Any], _ kind: Delegates.MediaKind) -> Bool {
        guard type.hasPrefix("Save"), (spec["output_node"] as? Bool) == true else { return false }
        let required = (spec["input"] as? [String: Any])?["required"] as? [String: Any] ?? [:]
        let types = Set(required.values.compactMap { ($0 as? [Any])?.first as? String })
        let animated = type.contains("Animated") || type.contains("WEBM")
        return kind == .image ? types.contains("IMAGE") && !animated : types.contains("VIDEO") || animated
    }

    static func isSpeedSwitch(_ title: String) -> Bool {
        let t = title.lowercased()
        return ["lora", "lightning", "turbo"].contains { t.contains($0) }
    }

    // MARK: Small parts

    static func links(_ raw: Any?) -> [Int: Link] {
        var out: [Int: Link] = [:]
        for l in raw as? [Any] ?? [] {
            if let a = l as? [Any], a.count >= 5, let id = int(a[0]), let o = int(a[1]), let s = int(a[2]) {
                out[id] = Link(origin: o, slot: s)
            } else if let d = l as? [String: Any], let id = int(d["id"]), let o = int(d["origin_id"]), let s = int(d["origin_slot"]) {
                out[id] = Link(origin: o, slot: s)
            }
        }
        return out
    }

    /// A JSON true or false (on macOS every JSON number also passes `is Bool`).
    static func isBool(_ v: Any?) -> Bool {
        if let n = v as? NSNumber { return String(cString: n.objCType) == "c" }
        return v is Bool
    }

    static func int(_ v: Any?) -> Int? {
        if isBool(v) { return nil }
        if let s = v as? String { return Int(s) }
        return Delegates.number(v).flatMap { $0 == $0.rounded() && abs($0) < 1e15 ? Int($0) : nil }
    }

    static func bool(_ v: Any) -> Bool? { isBool(v) ? (v as? Bool) ?? (v as? NSNumber)?.boolValue : nil }

    /// An API-format link: `[node id, output slot]`.
    static func link(_ v: Any) -> (String, Int)? {
        guard let a = v as? [Any], a.count == 2, let id = a[0] as? String, let slot = int(a[1]) else { return nil }
        return (id, slot)
    }

    /// `9` before `75:12` before `75:13`: by each part's number.
    static func idOrder(_ a: String, _ b: String) -> Bool {
        let x = a.split(separator: ":").map { Int($0) ?? 0 }, y = b.split(separator: ":").map { Int($0) ?? 0 }
        return x.lexicographicallyPrecedes(y)
    }

    static func isClassName(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 128 && s.unicodeScalars.allSatisfy { $0.isASCII && $0.value >= 0x20 && $0 != "\"" && $0 != "\\" }
    }

    static func isInputName(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 128 && s.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "_.".unicodeScalars.contains($0)) }
    }

    static func shown(_ s: String) -> String { String(s.prefix(60)).filter { !$0.isNewline } }
}
