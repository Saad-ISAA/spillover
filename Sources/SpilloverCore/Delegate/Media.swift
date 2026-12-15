import Foundation

/// Images and video, handed to other providers the way text work is: `generate` saves files and
/// returns their paths. Two kinds of provider serve them:
///
/// - Model Studio (DashScope): an OpenAI-compatible provider whose address ends in
///   `/compatible-mode/v1`; its native API on the same host (`/api/v1`) makes images in one call
///   and video as a job that is polled. The provider's key goes to curl on standard input.
/// - ComfyUI: a server of kind `comfyui` (no key). Its "models" are workflow templates in
///   `~/.spillover/delegate/workflows/<name>.json`: an API-format graph with `{{prompt}}`-style
///   placeholders, plus the kind it makes and the server it runs on.
///
/// Media models never reach the gateway: they are not chat models. Each kind has an ordered list
/// (`provider/model` refs); a run takes the first that works, and one that failed moves last.
extension Delegates {
    public enum MediaKind: String, Codable, Equatable, Sendable, CaseIterable {
        case image, video

        public var title: String { self == .image ? "Images" : "Video" }

        /// The ledger's `call_type`.
        var callType: String { rawValue + "_generation" }

        init?(callType: String) {
            guard let k = MediaKind.allCases.first(where: { $0.callType == callType }) else { return nil }
            self = k
        }

        /// How long a run waits by default.
        public var defaultTimeout: TimeInterval { self == .image ? 600 : 900 }

        var extensions: [String] { self == .image ? ["png", "jpg", "jpeg", "webp"] : ["mp4", "webm", "mov", "mkv", "gif"] }
    }

    /// The image and video lists in providers.json.
    public struct MediaLists: Codable, Equatable, Sendable {
        public var image: [String] = []
        public var video: [String] = []

        public init(image: [String] = [], video: [String] = []) {
            self.image = image
            self.video = video
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            image = try c.decodeIfPresent([String].self, forKey: .image) ?? []
            video = try c.decodeIfPresent([String].self, forKey: .video) ?? []
        }

        public func list(_ kind: MediaKind) -> [String] { kind == .image ? image : video }

        public mutating func set(_ kind: MediaKind, _ list: [String]) {
            if kind == .image { image = list } else { video = list }
        }

        public var isEmpty: Bool { image.isEmpty && video.isEmpty }
    }

    /// `provider/model`: a Model Studio model or a ComfyUI template on that provider.
    public struct MediaRef: Equatable, Sendable {
        public let provider: String
        public let model: String

        public init?(_ ref: String) {
            guard let slash = ref.firstIndex(of: "/") else { return nil }
            let p = String(ref[..<slash]), m = String(ref[ref.index(after: slash)...])
            guard McpLogins.isName(p), Delegates.isModel(m), !m.contains("=") else { return nil }
            (provider, model) = (p, m)
        }

        public var text: String { provider + "/" + model }
    }

    public struct MediaRequest: Sendable {
        public var kind: MediaKind
        public var prompt: String
        /// A file or a folder; relative to `directory`. Default: `<directory>/generated/`.
        public var output: String?
        /// The folder relative paths start from (the caller's working folder).
        public var directory: String
        public var width: Int?
        public var height: Int?
        /// Images only.
        public var count = 1
        /// An input image: the image to edit, or a video's first frame.
        public var image: String?
        /// Video only.
        public var seconds: Double?
        /// A ref to use instead of the list.
        public var model: String?
        public var timeout: TimeInterval

        public init(kind: MediaKind, prompt: String, directory: String) {
            self.kind = kind
            self.prompt = prompt
            self.directory = directory
            self.timeout = kind.defaultTimeout
        }
    }

    /// A model a run passed over, and why.
    public struct MediaSkip: Encodable, Equatable, Sendable {
        public let model: String
        public let error: String
    }

    public struct MediaResult: Encodable, Equatable, Sendable {
        /// Absolute paths of the saved files.
        public let paths: [String]
        public let model: String
        /// Seconds the run took, failed models included.
        public let seconds: Double
        public let skipped: [MediaSkip]
    }

    /// A workflow template, as the front ends show it.
    public struct WorkflowInfo: Encodable, Equatable, Sendable {
        public let name: String
        public let kind: MediaKind
        public let provider: String
        /// The placeholders it fills, e.g. `prompt`, `width`.
        public let placeholders: [String]

        public var ref: String { provider + "/" + name }
    }

    /// A model or template a provider offers for images or video.
    public struct MediaOffer: Codable, Equatable, Sendable {
        public let ref: String
        public let kind: MediaKind
        public let provider: String
        /// Whether it takes an input image (`--image`), when known.
        public var input: ImageInput?

        public init(ref: String, kind: MediaKind, provider: String, input: ImageInput? = nil) {
            self.ref = ref
            self.kind = kind
            self.provider = provider
            self.input = input
        }
    }

    /// What a model does with an input image: an edit, or a video's first frame.
    public enum ImageInput: String, Codable, Equatable, Sendable {
        /// A template made for one: it runs only with `--image`.
        case needs
        /// It works with one or without (a Model Studio model that a run with one showed).
        case takes
        /// A template that has no place for one.
        case none
    }

    /// One model's images or videos over a period.
    public struct MediaTotals: Encodable, Equatable, Sendable {
        public let model: String
        public let kind: MediaKind
        /// Set on per-day rows (`mediaRows`).
        public var day: String?
        /// Images saved, or videos saved.
        public var made = 0
        public var runs = 0
        public var failures = 0
        /// Video only: the length of the videos made.
        public var videoSeconds = 0.0
        /// Time spent generating.
        public var generationSeconds = 0.0

        public init(model: String, kind: MediaKind, day: String? = nil) {
            self.model = model
            self.kind = kind
            self.day = day
        }
    }

    /// For `spillover state`: files only, no requests.
    public struct MediaState: Encodable, Equatable, Sendable {
        public var image: [String] = []
        public var video: [String] = []
        /// What a run started now would use.
        public var currentImage: String?
        public var currentVideo: String?
        /// What the last check or run found, per ref.
        public var health: [ModelHealthStatus] = []
        public var templates: [WorkflowInfo] = []
        /// What the providers offered at the last look (`media available`), and every template.
        public var offered: [MediaOffer] = []
        /// What each ref (listed or offered) does with an input image, where known.
        public var imageInput: [String: ImageInput] = [:]
        /// The models on each ComfyUI server as last seen, and whether delegates can use them.
        public var comfyModels: [ComfyModel] = []
        /// The last 7 days, most made first.
        public var usage7Days: [MediaTotals] = []

        public init() {}
    }

    public struct MediaError: Error, LocalizedError, Equatable {
        public let message: String
        /// Another model of the list may do better.
        let retry: Bool
        /// The model itself is at fault: it is recorded as failing.
        let broken: Bool

        public init(_ message: String, retry: Bool = false, broken: Bool = false) {
            self.message = message
            self.retry = retry
            self.broken = broken
        }

        public var errorDescription: String? { message }
    }

    // MARK: Paths

    public var workflowsFolder: URL { folder.appendingPathComponent("workflows", isDirectory: true) }
    var mediaHealthFile: URL { folder.appendingPathComponent("media-health.json") }
    var mediaOffersFile: URL { folder.appendingPathComponent("media-offers.json") }
    /// Model Studio refs that a run with an input image showed take one.
    var mediaEditsFile: URL { folder.appendingPathComponent("media-edits.json") }

    // MARK: Reading

    /// What the last checks and runs found, per media ref.
    public func loadMediaHealth() -> [String: ModelHealth] {
        guard let data = try? Data(contentsOf: mediaHealthFile) else { return [:] }
        return (try? JSONDecoder().decode([String: ModelHealth].self, from: data)) ?? [:]
    }

    /// The refs a run of `kind` tries, in order: failing ones last.
    public func mediaCandidates(_ kind: MediaKind) -> [String] {
        let config = load()
        return Self.mediaCandidates(config.mediaList(kind).filter { isAllowed($0, config: config) }, health: loadMediaHealth())
    }

    // MARK: Allowed models

    /// The model files a ComfyUI server may run: the person's list, or, when never set, the
    /// files its templates already use.
    public func allowedFiles(_ p: Provider) -> Set<String> {
        if let list = p.allowed { return Set(list) }
        return Set(workflows().filter { $0.provider == p.name }.flatMap { Self.mainFiles(in: template($0.name)?["workflow"] ?? [:]) })
    }

    /// The model files a template loads as its model (not encoders, VAEs or LoRAs).
    static func mainFiles(in graph: Any) -> [String] {
        guard let g = graph as? [String: Any] else { return [] }
        return unique(g.values.compactMap { $0 as? [String: Any] }.flatMap { node -> [String] in
            let inputs = node["inputs"] as? [String: Any] ?? [:]
            return ComfyEditor.mainModelInputs.compactMap { inputs[$0] as? String }
        }).sorted()
    }

    /// A ComfyUI ref runs only when it names at least one model file, every one of them allowed,
    /// and none comes from a link Spillover can't read (fails closed). Anything else is not
    /// limited here.
    func isAllowed(_ ref: String, config: Config) -> Bool {
        guard let r = MediaRef(ref), let p = config.providers.first(where: { $0.name == r.provider }), p.kind == .comfyui else { return true }
        guard let files = Self.mainFilesIfPlain(in: template(r.model)?["workflow"] ?? [:]), !files.isEmpty else { return false }
        return files.allSatisfy(allowedFiles(p).contains)
    }

    /// `mainFiles`, or nil when a model input is not a plain file name (such as a link to
    /// another node), so what it loads can't be known before it runs.
    static func mainFilesIfPlain(in graph: Any) -> [String]? {
        guard let g = graph as? [String: Any] else { return nil }
        var files: [String] = []
        for case let node as [String: Any] in g.values {
            let inputs = node["inputs"] as? [String: Any] ?? [:]
            for key in ComfyEditor.mainModelInputs {
                guard let value = inputs[key] else { continue }
                guard let file = value as? String else { return nil }
                files.append(file)
            }
        }
        return unique(files).sorted()
    }

    /// Lets delegates run (or stops them running) model files on a ComfyUI server. Nothing is sent
    /// to the server.
    public func setAllowed(_ server: String, allow: [String] = [], disallow: [String] = []) throws {
        for f in allow + disallow where !(Self.isSafeFileName(f) && Self.isModelFile(f)) { throw MediaError("'\(f)' is not a model file name.") }
        let config = load()
        guard let p = config.providers.first(where: { $0.name == server && $0.kind == .comfyui }) else {
            throw MediaError("No ComfyUI server named '\(server)'.")
        }
        let current = allowedFiles(p)
        try change { config in
            guard let i = config.providers.firstIndex(where: { $0.name == server }) else { return }
            config.providers[i].allowed = current.union(allow).subtracting(disallow).sorted()
        }
        if instructionsOn { _ = try? enableInstructions() }
    }

    /// The CLAUDE.md block for the settings now: only models that may run are named.
    public func instructionsText() -> String {
        var config = load()
        if var media = config.media {
            for k in MediaKind.allCases { media.set(k, media.list(k).filter { isAllowed($0, config: config) }) }
            config.media = media
        }
        return Self.instructions(for: config, health: loadHealth(), mediaHealth: loadMediaHealth(), imageInput: mediaImageInput())
    }

    static func mediaCandidates(_ list: [String], health: [String: ModelHealth]) -> [String] {
        list.filter { health[$0]?.ok != false } + list.filter { health[$0]?.ok == false }
    }

    /// The refs a run tries, in order, given whether it has an input image: with one, only those
    /// that may take it (a template made for one, a model known or not yet known to); without,
    /// none that needs one.
    public func mediaCandidates(_ kind: MediaKind, withImage: Bool) -> [String] {
        let input = mediaImageInput()
        return mediaCandidates(kind).filter { withImage ? input[$0] != ImageInput.none : input[$0] != .needs }
    }

    /// What each template and each Model Studio model known to take one does with an input image.
    public func mediaImageInput() -> [String: ImageInput] {
        var out: [String: ImageInput] = [:]
        for ref in loadEdits() { out[ref] = .takes }
        for t in workflows() { out[t.ref] = t.placeholders.contains("image") ? .needs : ImageInput.none }
        return out
    }

    func loadEdits() -> [String] {
        guard let data = try? Data(contentsOf: mediaEditsFile) else { return [] }
        return (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }

    /// Remembers that a Model Studio ref took an input image.
    func recordEdit(_ ref: String) {
        var refs = loadEdits()
        guard !refs.contains(ref) else { return }
        refs.append(ref)
        try? SafeFS.ensureDir(folder)
        if let data = try? JSONEncoder().encode(refs.sorted()) { try? SafeFS.writeAtomic(data, to: mediaEditsFile) }
        if instructionsOn { _ = try? enableInstructions() }
    }

    /// The templates in the workflows folder, by name.
    public func workflows() -> [WorkflowInfo] {
        let files = (try? FileManager.default.contentsOfDirectory(at: workflowsFolder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { url in
                let name = url.deletingPathExtension().lastPathComponent
                return template(name).flatMap { Self.workflowInfo(name: name, template: $0) }
            }
            .sorted { $0.name < $1.name }
    }

    func template(_ name: String) -> [String: Any]? {
        guard McpLogins.isName(name),
            let data = try? Data(contentsOf: workflowsFolder.appendingPathComponent(name + ".json")),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return obj
    }

    static func workflowInfo(name: String, template: [String: Any]) -> WorkflowInfo? {
        guard let kind = (template["kind"] as? String).flatMap(MediaKind.init(rawValue:)),
            let provider = template["provider"] as? String, let graph = template["workflow"] as? [String: Any]
        else { return nil }
        return WorkflowInfo(name: name, kind: kind, provider: provider, placeholders: placeholders(in: graph))
    }

    func mediaState(config: Config, ledger: String, since: String) -> MediaState {
        let health = loadMediaHealth()
        var s = MediaState()
        s.image = config.mediaList(.image)
        s.video = config.mediaList(.video)
        s.currentImage = Self.mediaCandidates(s.image.filter { isAllowed($0, config: config) }, health: health).first
        s.currentVideo = Self.mediaCandidates(s.video.filter { isAllowed($0, config: config) }, health: health).first
        s.health = health.keys.sorted().map {
            ModelHealthStatus(model: $0, ok: health[$0]!.ok, checkedAt: health[$0]!.checkedAt, answeredBy: nil)
        }
        s.templates = workflows()
        let providers = Set(config.providers.map(\.name))
        let chat = Set(config.providers.filter { $0.kind != .comfyui }.map(\.name))
        let cached = loadOffers().filter { chat.contains($0.provider) }
        s.offered = cached + s.templates.filter { providers.contains($0.provider) && isAllowed($0.ref, config: config) }
            .map { MediaOffer(ref: $0.ref, kind: $0.kind, provider: $0.provider) }
        s.usage7Days = Self.mediaUsage(ledger, since: since)
        s.imageInput = mediaImageInput()
        s.offered = s.offered.map { var o = $0; o.input = s.imageInput[o.ref]; return o }
        s.comfyModels = comfyModels(config: config, facts: loadComfyFacts())
        return s
    }

    func loadOffers() -> [MediaOffer] {
        guard let data = try? Data(contentsOf: mediaOffersFile) else { return [] }
        return (try? JSONDecoder().decode([MediaOffer].self, from: data)) ?? []
    }

    // MARK: Changing

    /// Sets one kind's list, in the order to try it.
    public func setMedia(_ kind: MediaKind, _ refs: [String]) throws {
        let list = Self.unique(refs)
        try change { config in
            for r in list { try validate(r, kind: kind, config: config) }
            var media = config.media ?? MediaLists()
            media.set(kind, list)
            config.media = media.isEmpty ? nil : media
        }
    }

    func validate(_ text: String, kind: MediaKind, config: Config) throws {
        guard let ref = MediaRef(text) else {
            throw MediaError("'\(text)' is not a model like provider/model (a Model Studio model or a ComfyUI template).")
        }
        guard let p = config.providers.first(where: { $0.name == ref.provider }) else {
            throw DelegateError.unknownProvider(ref.provider)
        }
        if p.kind == .comfyui {
            guard let t = template(ref.model), let info = Self.workflowInfo(name: ref.model, template: t) else {
                throw MediaError("No workflow template named '\(ref.model)'. See what \(p.name) can run: spillover delegate media models --server \(p.name)")
            }
            guard info.kind == kind else { throw MediaError("'\(ref.model)' makes \(info.kind == .image ? "images" : "video"), not \(kind == .image ? "images" : "video").") }
            guard info.provider == p.name else { throw MediaError("'\(ref.model)' runs on '\(info.provider)'. Use \(info.ref).") }
            guard isAllowed(text, config: config) else {
                let files = Self.mainFiles(in: t["workflow"] ?? [:]).filter { !allowedFiles(p).contains($0) }
                throw MediaError(
                    "'\(text)' runs \(files.joined(separator: ", ")), which \(p.name) does not let delegates use. Allow it: spillover delegate media allow \(p.name) \(files.joined(separator: ","))",
                    retry: true)
            }
        } else if Self.nativeBase(p.baseURL) == nil {
            throw MediaError("'\(p.name)' can't make images or video: only Model Studio (an address ending in /compatible-mode/v1) and ComfyUI servers can.")
        }
    }

    /// Takes in a ComfyUI workflow exported in API format (or a template written by Spillover) as
    /// a template named `name` that runs on the ComfyUI provider `server` (its name or address).
    @discardableResult
    public func importWorkflow(from file: URL, name: String, kind: MediaKind, server: String?) throws -> WorkflowInfo {
        guard McpLogins.isName(name) else { throw DelegateError.badName(name) }
        let config = load()
        let servers = config.providers.filter { $0.kind == .comfyui }
        let trimmed = { (s: String) in s.hasSuffix("/") ? String(s.dropLast()) : s }
        let provider: Provider? = server.map { s in servers.first { $0.name == s || trimmed($0.baseURL) == trimmed(s) } }
            ?? (servers.count == 1 ? servers[0] : nil)
        guard let provider else {
            throw MediaError(
                server == nil && servers.count > 1
                    ? "Say which ComfyUI server runs it: --server " + servers.map(\.name).joined(separator: "|")
                    : "No ComfyUI server \(server.map { "'\($0)'" } ?? "yet"). Add one: spillover delegate provider add <name> comfyui <url>")
        }
        guard let data = try? Data(contentsOf: file), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaError("\(file.path) is not a JSON workflow.")
        }
        if obj["nodes"] is [Any] {
            throw MediaError("This is ComfyUI's editor format. Export the workflow with File > Export (API), then import that file.")
        }
        var out: [String: Any] = [:]
        var graph = obj
        if let inner = obj["workflow"] as? [String: Any] {
            graph = inner
            for k in ["fps", "frames", "defaults", "source"] where obj[k] != nil { out[k] = obj[k] }
        }
        guard !graph.isEmpty, graph.values.allSatisfy({ ($0 as? [String: Any])?["class_type"] is String }) else {
            throw MediaError("\(file.path) is not an API-format workflow (each node needs a class_type).")
        }
        out["kind"] = kind.rawValue
        out["provider"] = provider.name
        out["workflow"] = graph
        try keepAllowedList(provider)
        try SafeFS.ensureDir(workflowsFolder)
        let written = try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])
        try SafeFS.writeAtomic(written, to: workflowsFolder.appendingPathComponent(name + ".json"))
        return WorkflowInfo(name: name, kind: kind, provider: provider.name, placeholders: Self.placeholders(in: graph))
    }

    /// Deletes a template and takes it out of the lists.
    public func removeWorkflow(_ name: String) throws {
        guard let t = template(name), let info = Self.workflowInfo(name: name, template: t) else {
            throw MediaError("No workflow template named '\(name)'.")
        }
        try change { config in
            guard var media = config.media else { return }
            for k in MediaKind.allCases { media.set(k, media.list(k).filter { $0 != info.ref }) }
            config.media = media.isEmpty ? nil : media
        }
        try FileManager.default.removeItem(at: workflowsFolder.appendingPathComponent(name + ".json"))
    }

    // MARK: Looking at providers (requests, no generation)

    /// What each provider offers for images and video: Model Studio's media models (from its
    /// models list) and every template. Remembered for the state.
    @discardableResult
    public func availableMedia() -> [MediaOffer] {
        let config = load()
        var offers: [MediaOffer] = []
        let cached = loadOffers()
        for p in config.providers where p.kind != .comfyui && Self.nativeBase(p.baseURL) != nil {
            guard let ids = try? modelIds(p) else {
                offers += cached.filter { $0.provider == p.name }
                continue
            }
            for id in ids {
                guard let k = Self.mediaKind(ofModel: id) else { continue }
                offers.append(MediaOffer(ref: p.name + "/" + id, kind: k, provider: p.name))
            }
        }
        if let data = try? JSONEncoder().encode(offers) {
            try? SafeFS.ensureDir(folder)
            try? SafeFS.writeAtomic(data, to: mediaOffersFile)
        }
        refreshComfyModels()
        let names = Set(config.providers.map(\.name))
        let input = mediaImageInput()
        return (offers + workflows().filter { names.contains($0.provider) && isAllowed($0.ref, config: config) }
            .map { MediaOffer(ref: $0.ref, kind: $0.kind, provider: $0.provider) })
            .map { var o = $0; o.input = input[o.ref]; return o }
    }

    /// Checks each ref (default: both lists; allowed ones only) without generating anything: a Model Studio model is
    /// in its provider's models list; a ComfyUI server answers and has the template's model files.
    @discardableResult
    public func checkMedia(_ refs: [String]? = nil) -> [String: ModelHealth] {
        let config = load()
        // A model delegates may not use is never touched, not even by a check.
        let list = (refs ?? Self.unique(config.mediaList(.image) + config.mediaList(.video))).filter { isAllowed($0, config: config) }
        var listed: [String: [String]] = [:]
        var found: [String: ModelHealth] = [:]
        for r in list {
            let now = Date().timeIntervalSince1970
            var ok = false
            if let ref = MediaRef(r), let p = config.providers.first(where: { $0.name == ref.provider }) {
                if p.kind == .comfyui {
                    ok = (try? checkComfy(p, template: ref.model)) ?? false
                } else {
                    if listed[p.name] == nil { listed[p.name] = (try? modelIds(p)) ?? [] }
                    ok = listed[p.name]!.contains(ref.model)
                }
            }
            found[r] = ModelHealth(ok: ok, checkedAt: now)
        }
        recordMedia(found)
        return found
    }

    func modelIds(_ p: Provider) throws -> [String] {
        let key = loadKeys()[Self.keyName(for: p.name)] ?? ""
        guard !key.isEmpty else { throw MediaError("'\(p.name)' has no key yet.") }
        let reply = try http("GET", p.baseURL + "/models", key: key, timeout: 30)
        guard reply.status == 200, let obj = Self.object(reply.body), let data = obj["data"] as? [[String: Any]] else {
            throw MediaError("'\(p.name)' did not list its models (HTTP \(reply.status)).")
        }
        return data.compactMap { $0["id"] as? String }
    }

    /// Whether a ComfyUI server answers (no generation).
    public func checkServer(_ name: String) -> Bool {
        guard let p = load().providers.first(where: { $0.name == name && $0.kind == .comfyui }) else { return false }
        return (try? http("GET", p.baseURL + "/system_stats", timeout: 15).status) == 200
    }

    private func checkComfy(_ p: Provider, template name: String) throws -> Bool {
        guard let t = template(name), let graph = t["workflow"] as? [String: Any] else { return false }
        guard try http("GET", p.baseURL + "/system_stats", timeout: 15).status == 200 else { return false }
        var options: [String: [String: Any]] = [:]
        for node in graph.values {
            guard let n = node as? [String: Any], let type = n["class_type"] as? String, let inputs = n["inputs"] as? [String: Any] else { continue }
            for (input, value) in inputs {
                guard let file = value as? String, Self.isModelFile(file) else { continue }
                if options[type] == nil {
                    let reply = try http("GET", p.baseURL + "/object_info/" + Self.pathEscaped(type), timeout: 30)
                    options[type] = (Self.object(reply.body)?[type] as? [String: Any])?["input"] as? [String: Any] ?? [:]
                }
                let required = options[type]?["required"] as? [String: Any] ?? [:]
                let optional = options[type]?["optional"] as? [String: Any] ?? [:]
                let choices = ((required[input] ?? optional[input]) as? [Any])?.first as? [String]
                if let choices, !choices.contains(file) { return false }
            }
        }
        return true
    }

    /// Saves what checks and runs found and, when which models work changed, rewrites the
    /// CLAUDE.md block (it names the working ones).
    func recordMedia(_ found: [String: ModelHealth]) {
        guard !found.isEmpty else { return }
        let before = loadMediaHealth()
        var after = before
        for (k, v) in found { after[k] = v }
        try? SafeFS.ensureDir(folder)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(after) { try? SafeFS.writeAtomic(data, to: mediaHealthFile) }
        if found.contains(where: { before[$0.key]?.ok != $0.value.ok }), instructionsOn { _ = try? enableInstructions() }
    }

    // MARK: Generating

    /// Makes images or a video and saves them. Tries the request's model, else the kind's list in
    /// order; a model that fails moves on to the next one. Each run adds a row to the ledger.
    public func generate(_ request: MediaRequest, now: Date = Date()) throws -> MediaResult {
        guard !request.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw DelegateError.emptyTask }
        guard !isPaused else { throw DelegateError.paused }
        let config = load()
        let chain = request.model.map { [$0] } ?? mediaCandidates(request.kind, withImage: request.image != nil)
        guard !chain.isEmpty else {
            if request.image != nil, !mediaCandidates(request.kind).isEmpty {
                throw MediaError("No \(request.kind == .image ? "image" : "video") model in the list takes an input image. Add one that does, or run without --image.")
            }
            if request.image == nil, !mediaCandidates(request.kind).isEmpty {
                throw MediaError("Every \(request.kind == .image ? "image" : "video") model in the list needs an input image (--image).")
            }
            throw MediaError("No \(request.kind == .image ? "image" : "video") models yet. Set some: spillover delegate media \(request.kind.rawValue) set provider/model,...")
        }
        if let image = request.image {
            guard FileManager.default.isReadableFile(atPath: Self.absolute(image, from: request.directory)) else {
                throw MediaError("Can't read the input image '\(image)'.")
            }
        }
        guard request.count >= 1, request.count <= 8 else { throw MediaError("Make 1 to 8 images at a time.") }
        let started = Date()
        var skipped: [MediaSkip] = []
        var last: Error = MediaError("Nothing was made.")
        for (i, r) in chain.enumerated() {
            let t0 = Date()
            do {
                try validate(r, kind: request.kind, config: config)
                let ref = MediaRef(r)!
                let p = config.providers.first { $0.name == ref.provider }!
                let deadline = Date().addingTimeInterval(request.timeout)
                let paths = p.kind == .comfyui
                    ? try runComfy(p, template: ref.model, request, now: now, deadline: deadline)
                    : try runModelStudio(p, model: ref.model, request, now: now, deadline: deadline)
                appendLedger(
                    model: r, kind: request.kind, outcome: "success", duration: Date().timeIntervalSince(t0),
                    count: paths.count, seconds: request.kind == .video ? (request.seconds ?? defaultSeconds(p, ref)) : nil, error: nil)
                recordMedia([r: ModelHealth(ok: true, checkedAt: Date().timeIntervalSince1970)])
                if request.image != nil, p.kind != .comfyui { recordEdit(r) }
                return MediaResult(
                    paths: paths, model: r, seconds: (Date().timeIntervalSince(started) * 10).rounded() / 10, skipped: skipped)
            } catch {
                let e = error as? MediaError ?? MediaError(error.localizedDescription)
                let text = hide(e.message)
                appendLedger(
                    model: r, kind: request.kind, outcome: "failure", duration: Date().timeIntervalSince(t0), count: 0,
                    seconds: nil, error: text)
                if e.broken { recordMedia([r: ModelHealth(ok: false, checkedAt: Date().timeIntervalSince1970)]) }
                last = MediaError(chain.count > 1 ? "\(r): \(text)" : text, retry: e.retry, broken: e.broken)
                guard e.retry, i < chain.count - 1 else { break }
                skipped.append(MediaSkip(model: r, error: text))
            }
        }
        throw last
    }

    private func defaultSeconds(_ p: Provider, _ ref: MediaRef) -> Double {
        guard p.kind == .comfyui else { return 5 }
        return Self.number((template(ref.model)?["defaults"] as? [String: Any])?["seconds"]) ?? 5
    }

    // Model Studio

    private func runModelStudio(_ p: Provider, model: String, _ req: MediaRequest, now: Date, deadline: Date) throws -> [String] {
        let key = loadKeys()[Self.keyName(for: p.name)] ?? ""
        guard !key.isEmpty else { throw MediaError("'\(p.name)' has no key yet. Set one: spillover delegate key \(p.name)", retry: true) }
        guard let native = Self.nativeBase(p.baseURL) else { throw MediaError("'\(p.name)' is not a Model Studio address.", retry: true) }
        let input = try req.image.map { try Self.dataURI(Self.absolute($0, from: req.directory)) }
        var targets = OutputPlan(request: req, now: now)
        if req.kind == .image {
            var paths: [String] = []
            let size = "\(req.width ?? 1024)*\(req.height ?? 1024)"
            for _ in 0..<req.count where paths.count < req.count {
                let left = req.count - paths.count
                let body = Self.dashScopeImageBody(model: model, prompt: req.prompt, size: size, count: left, image: input)
                let reply = try http(
                    "POST", native + "/services/aigc/multimodal-generation/generation", key: key, json: body,
                    timeout: max(10, deadline.timeIntervalSinceNow))
                guard reply.status == 200 else {
                    let e = Self.apiError(reply)
                    // With an input image, a refusal may be this model's: another may take it.
                    throw input != nil && reply.status == 400 ? MediaError(e.message, retry: true) : e
                }
                let urls = Self.dashScopeImages(reply.body)
                guard !urls.isEmpty else { throw MediaError("The model answered without an image.", retry: true, broken: true) }
                for u in urls.prefix(left) { paths.append(try download(u, to: targets.next(ext: Self.ext(u, kind: .image)), deadline: deadline)) }
            }
            return paths
        }
        let body = Self.dashScopeVideoBody(model: model, prompt: req.prompt, seconds: req.seconds ?? 5, image: input)
        let reply = try http(
            "POST", native + "/services/aigc/video-generation/video-synthesis", key: key,
            headers: ["X-DashScope-Async: enable"], json: body, timeout: 60)
        guard reply.status == 200, let task = (Self.object(reply.body)?["output"] as? [String: Any])?["task_id"] as? String else {
            throw Self.apiError(reply)
        }
        while true {
            let poll = try http("GET", native + "/tasks/" + Self.pathEscaped(task), key: key, timeout: 30)
            let out = Self.object(poll.body)?["output"] as? [String: Any] ?? [:]
            switch out["task_status"] as? String ?? "" {
            case "SUCCEEDED":
                guard let url = out["video_url"] as? String else { throw MediaError("The job finished without a video.", retry: true, broken: true) }
                return [try download(url, to: targets.next(ext: Self.ext(url, kind: .video)), deadline: deadline.addingTimeInterval(120))]
            case "FAILED", "CANCELED", "UNKNOWN":
                let code = out["code"] as? String ?? ""
                let why = [code, out["message"] as? String ?? ""].filter { !$0.isEmpty }.joined(separator: ": ")
                // A refused prompt or input is not the model failing.
                let refused = code.hasPrefix("InvalidParameter") || code.hasPrefix("DataInspection")
                throw MediaError("The video job failed" + (why.isEmpty ? "." : ": \(why)"), retry: !refused, broken: !refused)
            default:
                if poll.status >= 400, poll.status != 429 { throw Self.apiError(poll) }
            }
            try wait(until: deadline, what: "video")
        }
    }

    static func dashScopeImageBody(model: String, prompt: String, size: String, count: Int, image: String?) -> [String: Any] {
        var content: [[String: Any]] = []
        if let image { content.append(["image": image]) }
        content.append(["text": prompt])
        var parameters: [String: Any] = ["size": size]
        if count > 1 { parameters["n"] = count }
        return ["model": model, "input": ["messages": [["role": "user", "content": content]]], "parameters": parameters]
    }

    static func dashScopeVideoBody(model: String, prompt: String, seconds: Double, image: String?) -> [String: Any] {
        var input: [String: Any] = ["prompt": prompt]
        if let image { input["img_url"] = image }
        return ["model": model, "input": input, "parameters": ["duration": Int(seconds.rounded())]]
    }

    /// The image addresses in a multimodal-generation answer.
    static func dashScopeImages(_ body: String) -> [String] {
        let choices = (object(body)?["output"] as? [String: Any])?["choices"] as? [[String: Any]] ?? []
        return choices.flatMap { c -> [String] in
            let content = (c["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            return content.compactMap { $0["image"] as? String }
        }
    }

    /// An error answer as a message. A 400 is the request's fault (another model would refuse it
    /// too); anything else moves on to the next model.
    static func apiError(_ reply: HTTPReply) -> MediaError {
        let obj = object(reply.body)
        let why = [obj?["code"] as? String, obj?["message"] as? String].compactMap { $0 }.joined(separator: ": ")
        let text = "HTTP \(reply.status)" + (why.isEmpty ? "" : ": \(why)")
        return MediaError(text, retry: reply.status != 400, broken: reply.status != 400 && reply.status != 429)
    }

    /// The native API beside an OpenAI-compatible Model Studio address.
    static func nativeBase(_ baseURL: String) -> String? {
        let b = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        guard b.hasSuffix("/compatible-mode/v1") else { return nil }
        return String(b.dropLast("/compatible-mode/v1".count)) + "/api/v1"
    }

    /// Which kind a Model Studio model makes, by its name (audio and chat models: nil).
    static func mediaKind(ofModel id: String) -> MediaKind? {
        let m = id.lowercased()
        if ["audio", "tts", "asr", "speech"].contains(where: m.contains) { return nil }
        if m.contains("image") { return .image }
        if m.contains("video") || m.contains("wan") { return .video }
        return nil
    }

    // ComfyUI

    private func runComfy(_ p: Provider, template name: String, _ req: MediaRequest, now: Date, deadline: Date) throws -> [String] {
        guard let t = template(name), let graph = t["workflow"] as? [String: Any] else {
            throw MediaError("No workflow template named '\(name)'.", retry: true)
        }
        let uses = Set(Self.placeholders(in: graph))
        if req.image != nil, !uses.contains("image") {
            throw MediaError("The template '\(name)' takes no input image.", retry: true)
        }
        if req.image == nil, uses.contains("image") {
            throw MediaError("The template '\(name)' needs an input image (--image).", retry: true)
        }
        let defaults = t["defaults"] as? [String: Any] ?? [:]
        var values: [String: Any] = [
            "prompt": req.prompt, "negative": defaults["negative"] as? String ?? "",
            "width": req.width ?? Self.number(defaults["width"]).map(Int.init) ?? (req.kind == .image ? 1024 : 832),
            "height": req.height ?? Self.number(defaults["height"]).map(Int.init) ?? (req.kind == .image ? 1024 : 480),
        ]
        let seconds = req.seconds ?? Self.number(defaults["seconds"]) ?? 5
        values["seconds"] = seconds == seconds.rounded() ? Int(seconds) as Any : seconds as Any
        values["frames"] = Self.frames(seconds: seconds, template: t)
        if let image = req.image { values["image"] = try uploadToComfy(p, Self.absolute(image, from: req.directory)) }
        var targets = OutputPlan(request: req, now: now)
        var paths: [String] = []
        for _ in 0..<(req.kind == .image ? req.count : 1) {
            var v = values
            v["seed"] = Int.random(in: 0..<(1 << 48))
            let filled = Self.fill(graph, v)
            let reply = try http(
                "POST", p.baseURL + "/prompt", json: ["prompt": filled, "client_id": UUID().uuidString.lowercased()], timeout: 60)
            guard reply.status == 200, let id = Self.object(reply.body)?["prompt_id"] as? String else {
                throw MediaError("The server refused the workflow: " + Self.comfyRefusal(reply), retry: true, broken: true)
            }
            var files: [[String: String]] = []
            while true {
                let poll = try http("GET", p.baseURL + "/history/" + Self.pathEscaped(id), timeout: 30)
                let state = Self.comfyOutputs(Self.object(poll.body) ?? [:], id: id, kind: req.kind)
                if let error = state.error { throw MediaError(error, retry: true, broken: true) }
                if state.done {
                    files = state.files
                    break
                }
                try wait(until: deadline, what: req.kind == .image ? "image" : "video")
            }
            guard !files.isEmpty else {
                throw MediaError("The workflow finished without saving \(req.kind == .image ? "an image" : "a video").", retry: true, broken: true)
            }
            for f in req.kind == .image ? files : Array(files.prefix(1)) {
                var q = URLComponents(string: p.baseURL + "/view")!
                q.queryItems = [
                    URLQueryItem(name: "filename", value: f["filename"]), URLQueryItem(name: "subfolder", value: f["subfolder"] ?? ""),
                    URLQueryItem(name: "type", value: f["type"] ?? "output"),
                ]
                let ext = (f["filename"]! as NSString).pathExtension.lowercased()
                paths.append(try download(
                    q.string!, to: targets.next(ext: ext.isEmpty ? (req.kind == .image ? "png" : "mp4") : ext),
                    deadline: deadline.addingTimeInterval(120), httpHost: URLComponents(string: p.baseURL)?.host))
            }
        }
        return paths
    }

    private func uploadToComfy(_ p: Provider, _ path: String) throws -> String {
        // A copy with a plain name: curl's -F treats ; and , in a path specially.
        let ext = (path as NSString).pathExtension.lowercased()
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("spillover-input-\(UUID().uuidString.prefix(8)).\(ext.isEmpty ? "png" : ext)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: copy)
        defer { try? FileManager.default.removeItem(at: copy) }
        let reply = try http("POST", p.baseURL + "/upload/image", form: ["image=@" + copy.path, "overwrite=true"], timeout: 120)
        guard reply.status == 200, let obj = Self.object(reply.body), let name = obj["name"] as? String else {
            throw MediaError("The server did not take the input image (HTTP \(reply.status)).", retry: true, broken: true)
        }
        let sub = obj["subfolder"] as? String ?? ""
        return sub.isEmpty ? name : sub + "/" + name
    }

    /// Whether a history entry is finished, its error, and its saved files (outputs of this kind,
    /// final ones before previews).
    static func comfyOutputs(_ history: [String: Any], id: String, kind: MediaKind) -> (done: Bool, error: String?, files: [[String: String]]) {
        guard let entry = history[id] as? [String: Any] else { return (false, nil, []) }
        let status = entry["status"] as? [String: Any] ?? [:]
        if status["status_str"] as? String == "error" {
            var why = "The workflow failed on the server."
            for m in status["messages"] as? [[Any]] ?? [] where m.first as? String == "execution_error" {
                if let d = m.last as? [String: Any] {
                    why = "The workflow failed on the server: " + [d["node_type"] as? String, d["exception_message"] as? String]
                        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: ": ")
                }
            }
            return (true, why, [])
        }
        let outputs = entry["outputs"] as? [String: Any] ?? [:]
        var files: [[String: String]] = []
        for node in outputs.keys.sorted(by: { (Int($0) ?? 0, $0) < (Int($1) ?? 0, $1) }) {
            for (_, list) in (outputs[node] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) {
                for item in list as? [[String: Any]] ?? [] {
                    guard let name = item["filename"] as? String, isSafeFileName(name),
                        isSafeSubfolder(item["subfolder"] as? String ?? ""),
                        kind.extensions.contains((name as NSString).pathExtension.lowercased())
                    else { continue }
                    files.append(["filename": name, "subfolder": item["subfolder"] as? String ?? "", "type": item["type"] as? String ?? "output"])
                }
            }
        }
        files.sort { ($0["type"] == "output" ? 0 : 1) < ($1["type"] == "output" ? 0 : 1) }
        let completed = status["completed"] as? Bool ?? !outputs.isEmpty
        return (completed || !files.isEmpty, nil, files)
    }

    static func comfyRefusal(_ reply: HTTPReply) -> String {
        guard let obj = object(reply.body) else { return "HTTP \(reply.status)" }
        var parts: [String] = []
        if let e = obj["error"] as? [String: Any], let m = e["message"] as? String { parts.append(m) }
        for (_, v) in obj["node_errors"] as? [String: Any] ?? [:] {
            guard let n = v as? [String: Any] else { continue }
            for e in n["errors"] as? [[String: Any]] ?? [] {
                parts.append([n["class_type"] as? String, e["details"] as? String ?? e["message"] as? String].compactMap { $0 }.joined(separator: ": "))
            }
        }
        return parts.isEmpty ? "HTTP \(reply.status)" : parts.prefix(3).joined(separator: "; ")
    }

    /// The template with every placeholder filled. A string that is only a placeholder becomes
    /// the value itself (a number stays a number); one inside other text is replaced as text.
    static func fill(_ value: Any, _ values: [String: Any]) -> Any {
        switch value {
        case let s as String:
            let t = s.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("{{"), t.hasSuffix("}}"), t.components(separatedBy: "{{").count == 2 {
                let name = String(t.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
                if let v = values[name] { return v }
            }
            var out = s
            for name in placeholders(in: s) {
                guard let v = values[name] else { continue }
                out = out.replacingOccurrences(
                    of: "\\{\\{\\s*\(name)\\s*\\}\\}", with: NSRegularExpression.escapedTemplate(for: "\(v)"), options: .regularExpression)
            }
            return out
        case let d as [String: Any]:
            return d.mapValues { fill($0, values) }
        case let a as [Any]:
            return a.map { fill($0, values) }
        default:
            return value
        }
    }

    /// The placeholder names in a template, sorted.
    static func placeholders(in value: Any) -> [String] {
        var found = Set<String>()
        func walk(_ v: Any) {
            switch v {
            case let s as String:
                guard s.contains("{{"), let re = try? NSRegularExpression(pattern: "\\{\\{\\s*([a-z_]+)\\s*\\}\\}") else { return }
                for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
                    if let r = Range(m.range(at: 1), in: s) { found.insert(String(s[r])) }
                }
            case let d as [String: Any]: d.values.forEach(walk)
            case let a as [Any]: a.forEach(walk)
            default: break
            }
        }
        walk(value)
        return found.sorted()
    }

    /// Frames for a length: seconds times the template's `fps` (24 when unset), snapped up onto
    /// its `frames` grid (`multiple`, `offset`) and kept within its `min` and `max`.
    static func frames(seconds: Double, template: [String: Any]) -> Int {
        let fps = number(template["fps"]) ?? 24
        var n = max(1, Int((seconds * fps).rounded()))
        let rule = template["frames"] as? [String: Any] ?? [:]
        if let m = number(rule["multiple"]).map(Int.init), m > 0 {
            let o = number(rule["offset"]).map(Int.init) ?? 0
            n += ((o - n) % m + m) % m
        }
        if let lo = number(rule["min"]).map(Int.init) { n = max(lo, n) }
        if let hi = number(rule["max"]).map(Int.init) { n = min(hi, n) }
        return n
    }

    /// A JSON or Swift number as a Double.
    static func number(_ v: Any?) -> Double? {
        switch v {
        case let i as Int: return Double(i)
        case let d as Double: return d
        case let n as NSNumber: return n.doubleValue
        default: return nil
        }
    }

    static func isModelFile(_ s: String) -> Bool {
        ["safetensors", "ckpt", "pt", "pth", "bin", "gguf", "sft"].contains((s as NSString).pathExtension.lowercased())
    }

    // MARK: Files

    /// Where a run's files go: the file asked for, or `<stamp>-<slug>.<ext>` in the folder asked
    /// for (default `generated/`), never over an existing file.
    struct OutputPlan {
        let folder: URL
        let file: URL?
        let base: String
        var made = 0

        init(request: MediaRequest, now: Date) {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyyMMdd-HHmmss"
            base = f.string(from: now) + "-" + Delegates.slug(request.prompt)
            let dir = URL(fileURLWithPath: (request.directory as NSString).expandingTildeInPath)
            guard let out = request.output, !out.isEmpty else {
                (folder, file) = (dir.appendingPathComponent("generated", isDirectory: true), nil)
                return
            }
            let url = URL(fileURLWithPath: Delegates.absolute(out, from: request.directory))
            var isDir: ObjCBool = false
            if out.hasSuffix("/") || (FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue)
                || url.pathExtension.isEmpty
            {
                (folder, file) = (url, nil)
            } else {
                (folder, file) = (url.deletingLastPathComponent(), url)
            }
        }

        mutating func next(ext: String) throws -> URL {
            made += 1
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if let file {
                if made == 1 { return file }
                let stem = file.deletingPathExtension().lastPathComponent
                return folder.appendingPathComponent("\(stem)-\(made).\(file.pathExtension)")
            }
            var n = made
            while true {
                let url = folder.appendingPathComponent(base + (n == 1 ? "" : "-\(n)") + "." + ext)
                if !FileManager.default.fileExists(atPath: url.path) { return url }
                n += 1
            }
        }
    }

    /// A file-name slug: up to six words of the prompt, lowercase ASCII.
    static func slug(_ prompt: String) -> String {
        let words = prompt.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
            .prefix(6)
        let s = String(words.joined(separator: "-").prefix(48))
        return s.isEmpty ? "media" : s
    }

    static func absolute(_ path: String, from directory: String) -> String {
        let p = (path as NSString).expandingTildeInPath
        if p.hasPrefix("/") { return URL(fileURLWithPath: p).standardized.path }
        return URL(fileURLWithPath: (directory as NSString).expandingTildeInPath).appendingPathComponent(p).standardized.path
    }

    static func ext(_ url: String, kind: MediaKind) -> String {
        let path = URLComponents(string: url)?.path ?? ""
        let e = (path as NSString).pathExtension.lowercased()
        return kind.extensions.contains(e) ? e : (kind == .image ? "png" : "mp4")
    }

    static func dataURI(_ path: String) throws -> String {
        guard let data = FileManager.default.contents(atPath: path) else { throw MediaError("Can't read the input image '\(path)'.") }
        guard data.count <= 10 << 20 else { throw MediaError("The input image is over 10 MB.") }
        let mime: String
        switch (path as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg": mime = "image/jpeg"
        case "webp": mime = "image/webp"
        case "png": mime = "image/png"
        default: throw MediaError("Use a PNG, JPEG or WebP input image.")
        }
        return "data:\(mime);base64," + data.base64EncodedString()
    }

    // MARK: Ledger

    /// One row in usage.jsonl: no prompt text and no addresses.
    func appendLedger(model: String, kind: MediaKind, outcome: String, duration: Double, count: Int, seconds: Double?, error: String?) {
        var row: [String: Any] = [
            "ts": Self.timestamp(Date()), "model": model, "outcome": outcome, "call_type": kind.callType,
            "duration_s": (duration * 1000).rounded() / 1000,
        ]
        if kind == .image { row["images"] = count } else { row["videos"] = count }
        if let seconds, count > 0 { row["video_seconds"] = seconds * Double(count) }
        if let error {
            row["error"] = String(error.replacingOccurrences(of: "https?://\\S+", with: "<address>", options: .regularExpression).prefix(300))
        }
        guard let data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) else { return }
        try? SafeFS.ensureDir(folder)
        if !FileManager.default.fileExists(atPath: ledger.path) { try? SafeFS.writeAtomic(Data(), to: ledger) }
        guard let handle = try? FileHandle(forWritingTo: ledger) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data + Data("\n".utf8))
    }

    static func timestamp(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }

    /// Images and videos per model per local day, oldest first (the ledger's last few MB).
    public func mediaRows() -> [MediaTotals] { Self.mediaUsage(readLedgerTail(), since: nil, byDay: true) }

    /// Images and videos per model from the ledger, most made first (`byDay`: per model and day, oldest first).
    static func mediaUsage(_ text: String, since: String?, byDay: Bool = false, timeZone: TimeZone = .current) -> [MediaTotals] {
        var out: [String: MediaTotals] = [:]
        for line in text.split(whereSeparator: \.isNewline) where line.contains("_generation") {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                let kind = (obj["call_type"] as? String).flatMap(MediaKind.init(callType:)),
                let ts = obj["ts"] as? String, let date = parseTimestamp(ts)
            else { continue }
            let d = day(date, timeZone: timeZone)
            if let since, d < since { continue }
            let model = obj["model"] as? String ?? "?"
            let key = (byDay ? d + "|" : "") + kind.rawValue + "|" + model
            var t = out[key] ?? MediaTotals(model: model, kind: kind, day: byDay ? d : nil)
            t.runs += 1
            if obj["outcome"] as? String == "success" {
                t.made += (obj[kind == .image ? "images" : "videos"] as? Int) ?? 1
            } else {
                t.failures += 1
            }
            t.videoSeconds += (obj["video_seconds"] as? Double) ?? 0
            t.generationSeconds += (obj["duration_s"] as? Double) ?? 0
            out[key] = t
        }
        if byDay { return out.values.sorted { ($0.day ?? "", $0.model) < ($1.day ?? "", $1.model) } }
        return out.values.sorted { ($0.made, $1.model) > ($1.made, $0.model) }
    }

    // MARK: Instructions

    /// The images and video part of the CLAUDE.md block (empty when no list is set).
    static func mediaInstructions(for config: Config, health: [String: ModelHealth], imageInput: [String: ImageInput] = [:]) -> String {
        let image = working(config.mediaList(.image), health: health)
        let video = working(config.mediaList(.video), health: health)
        guard !image.isEmpty || !video.isEmpty else { return "" }
        let plain = { (list: [String]) in list.filter { imageInput[$0] != .needs } }
        let taking = { (list: [String]) in list.filter { imageInput[$0] == .needs || imageInput[$0] == .takes } }
        var commands: [String] = []
        var models: [String] = []
        if !image.isEmpty {
            commands.append("    spillover delegate image \"prompt\" [-o PATH|DIR] [--size WxH] [-n N] [--image IN]")
            if !plain(image).isEmpty { models.append("Images use " + plain(image).joined(separator: ", then ") + ".") }
            models.append(
                taking(image).isEmpty
                    ? "None of them is known to edit an image (--image IN)."
                    : "Edits (--image IN) use " + taking(image).joined(separator: ", then ") + ".")
        }
        if !video.isEmpty {
            commands.append("    spillover delegate video \"prompt\" [-o PATH|DIR] [--image START] [--seconds N] [-t SECS]")
            if !plain(video).isEmpty { models.append("Video (it takes minutes) uses " + plain(video).joined(separator: ", then ") + ".") }
            if !taking(video).isEmpty { models.append("Video from a start image (--image START) uses " + taking(video).joined(separator: ", then ") + ".") }
        }
        return """

            ### Images and video

            \(commands.joined(separator: "\n"))

            Each saves the files (in ./generated/ unless -o says otherwise) and prints their paths.
            Look at an image (Read it) before you use it.

            \(models.map { "- " + $0 }.joined(separator: "\n"))

            """
    }

    // MARK: Requests

    struct HTTPReply {
        let status: Int
        let body: String
    }

    /// One request through curl. A key goes on standard input (a curl config), never on the
    /// command line; a JSON body goes through an owner-only temporary file.
    func http(
        _ method: String, _ url: String, key: String? = nil, headers: [String] = [], json: Any? = nil, form: [String] = [],
        timeout: TimeInterval
    ) throws -> HTTPReply {
        guard let curl = tool("curl") else { throw MediaError("curl was not found.") }
        var args = ["-sS", "-m", String(max(1, Int(timeout.rounded(.up)))), "-X", method, url, "-w", "\n%{http_code}"]
        for h in headers { args += ["-H", h] }
        var bodyFile: URL?
        defer { if let bodyFile { try? FileManager.default.removeItem(at: bodyFile) } }
        if let json {
            let data = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("spillover-body-\(UUID().uuidString).json")
            try SafeFS.writeAtomic(data, to: file, mode: 0o600)
            bodyFile = file
            args += ["-H", "Content-Type: application/json", "--data-binary", "@" + file.path]
        }
        for f in form { args += ["-F", f] }
        var stdin: Data?
        if let key { stdin = Data("header = \"Authorization: Bearer \(key)\"\n".utf8); args += ["-K", "-"] }
        let r = runner.run(curl, args, env: nil, timeout: timeout + 10, stdin: stdin)
        guard r.succeeded else {
            let why = r.timedOut ? "no answer in time" : hide(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
            throw MediaError("Could not reach \(McpLogins.display(url)): \(why.isEmpty ? "curl exit \(r.status)" : why)", retry: true, broken: true)
        }
        let text = r.stdout
        guard let nl = text.lastIndex(of: "\n") else { return HTTPReply(status: Int(text) ?? 0, body: "") }
        return HTTPReply(status: Int(text[text.index(after: nl)...]) ?? 0, body: String(text[..<nl]))
    }

    /// Downloads a result. The address comes from a provider's answer, so it must be https, or
    /// http only on the ComfyUI server's own host (`httpHost`); redirects must stay https.
    func download(_ url: String, to file: URL, deadline: Date, httpHost: String? = nil) throws -> String {
        guard let curl = tool("curl") else { throw MediaError("curl was not found.") }
        guard let proto = Self.downloadProtocols(url, httpHost: httpHost) else {
            throw MediaError("The provider answered with an address Spillover does not download from.", retry: true, broken: true)
        }
        let timeout = max(30, deadline.timeIntervalSinceNow)
        let r = runner.run(
            curl,
            [
                "-sS", "-f", "-L", "--proto", proto, "--proto-redir", "=https", "-m", String(Int(timeout)), "-o", file.path,
                "--url", url,
            ],
            env: nil, timeout: timeout + 10)
        guard r.succeeded else {
            try? FileManager.default.removeItem(at: file)
            throw MediaError("Could not download the result: \(hide(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)))", retry: true)
        }
        return file.path
    }

    private func wait(until deadline: Date, what: String) throws {
        guard Date() < deadline else { throw MediaError("The \(what) was not ready in time.") }
        Thread.sleep(forTimeInterval: min(mediaPoll, max(0, deadline.timeIntervalSinceNow)))
    }

    /// Seconds between polls of a job.
    var mediaPoll: TimeInterval {
        if let s = env.processEnv["SPILLOVER_MEDIA_POLL"].flatMap(Double.init), s > 0 { return s }
        return 5
    }

    static func object(_ text: String) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
    }

    static func pathEscaped(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? s
    }

    /// curl's `--proto` for a result's address, or nil when it is not one to download: https
    /// anywhere, http only on `httpHost` (the ComfyUI server's host).
    static func downloadProtocols(_ url: String, httpHost: String?) -> String? {
        guard let u = URLComponents(string: url), let host = u.host?.lowercased(), !host.isEmpty, u.user == nil, u.password == nil
        else { return nil }
        switch u.scheme?.lowercased() {
        case "https": return "=https"
        case "http" where httpHost.map({ $0.lowercased() == host }) ?? false: return "=http"
        default: return nil
        }
    }

    /// A ComfyUI server address: https, or plain http on this machine, a private network
    /// (10/8, 172.16/12, 192.168/16), a tailnet (100.64/10) or a local name (.local, .lan, .ts.net).
    static func isServerAddress(_ s: String) -> Bool {
        guard let u = URLComponents(string: s), let raw = u.host, !raw.isEmpty, u.query == nil, u.user == nil else { return false }
        switch u.scheme?.lowercased() {
        case "https": return true
        case "http": return isLocalHost(raw)
        default: return false
        }
    }

    /// An address a key may be sent to: https anywhere, plain http only on this machine or a
    /// tailnet name (*.ts.net), whose traffic Tailscale encrypts end to end.
    static func isKeySafeAddress(_ s: String) -> Bool {
        guard let u = URLComponents(string: s), let raw = u.host, !raw.isEmpty, u.query == nil, u.user == nil else { return false }
        switch u.scheme?.lowercased() {
        case "https": return true
        case "http":
            let host = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            // A bare 100.64.0.0/10 address is not taken: carriers use that range too, unencrypted.
            if host == "localhost" || host == "::1" || (host.hasSuffix(".ts.net") && host.count > 7) { return true }
            let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            guard parts.count == 4, parts.allSatisfy({ $0 != nil && (0...255).contains($0!) }) else { return false }
            return parts[0]! == 127
        default: return false
        }
    }

    static func isLocalHost(_ raw: String) -> Bool {
        let host = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host == "::1" { return true }
        for suffix in [".localhost", ".local", ".lan", ".ts.net"] where host.hasSuffix(suffix) && host.count > suffix.count {
            return true
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ $0 != nil && (0...255).contains($0!) }) else { return false }
        let (a, b) = (parts[0]!, parts[1]!)
        return a == 127 || a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168)
            || (a == 100 && (64...127).contains(b))
    }

    /// A file name from a server's answer: no folders, no leading dot.
    static func isSafeFileName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\\") && !name.contains("\0")
    }

    /// A subfolder from a server's answer: relative, without `..` or dot-led parts.
    static func isSafeSubfolder(_ sub: String) -> Bool {
        sub.isEmpty || (!sub.hasPrefix("/") && !sub.contains("\\") && sub.split(separator: "/").allSatisfy { isSafeFileName(String($0)) })
    }
}
