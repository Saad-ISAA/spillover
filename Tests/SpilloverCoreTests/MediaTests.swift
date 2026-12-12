import Foundation
import XCTest

@testable import SpilloverCore

/// Images and video: settings, the requests to Model Studio and ComfyUI (through a fake curl),
/// templates, jobs, the ledger and the CLAUDE.md block. Temp homes only; no real keys.
final class MediaTests: XCTestCase {
    private let studioKey = "pk-media-test-0123456789SECRET"
    private let studioURL = "https://studio.example/compatible-mode/v1"
    private let comfyURL = "http://comfy.local:8188"

    /// What one curl call asked for.
    struct Curl {
        let method: String
        let url: String
        let headers: [String]
        let body: [String: Any]?
        let output: String?
        let form: [String]
    }

    static func parse(_ args: [String]) -> Curl {
        var method = "GET", url = "", headers: [String] = [], body: [String: Any]?, output: String?, form: [String] = []
        var i = 0
        while i < args.count {
            switch args[i] {
            case "-X": method = args[i + 1]; url = args[i + 2]; i += 2
            case "-H": headers.append(args[i + 1]); i += 1
            case "-F": form.append(args[i + 1]); i += 1
            case "-o": output = args[i + 1]; i += 1
            case "-m", "-w", "-K": i += 1
            case "--data-binary":
                let path = String(args[i + 1].dropFirst())
                body = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path)))) as? [String: Any]
                i += 1
            default:
                if args[i].hasPrefix("http") { url = args[i] }
            }
            i += 1
        }
        return Curl(method: method, url: url, headers: headers, body: body, output: output, form: form)
    }

    static func reply(_ status: Int, _ body: Any) -> CommandResult {
        let text = (try? JSONSerialization.data(withJSONObject: body)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return CommandResult(status: 0, stdout: text + "\n\(status)")
    }

    /// A downloaded file: written where curl was told to.
    static func saved(_ c: Curl, _ bytes: String = "PNGDATA") -> CommandResult {
        if let o = c.output { try? Data(bytes.utf8).write(to: URL(fileURLWithPath: o)) }
        return CommandResult(status: 0)
    }

    private func setup() throws -> (Sandbox, Delegates, FakeRunner, URL) {
        let box = try Sandbox()
        let curl = try box.fakeExecutable("tools/curl")
        try box.mkdir(".spillover")
        var env = box.env
        env.processEnv = ["PATH": curl.deletingLastPathComponent().path, "SPILLOVER_MEDIA_POLL": "0.01"]
        let runner = FakeRunner()
        let work = try box.mkdir("work")
        return (box, Delegates(env: env, runner: runner), runner, work)
    }

    private func studio(_ d: Delegates) throws {
        try d.addProvider(name: "studio", kind: .openai, baseURL: studioURL, models: ["chat-a"])
        try d.setKey("studio", key: studioKey)
    }

    private func comfy(_ d: Delegates, _ box: Sandbox, kind: Delegates.MediaKind = .image, name: String = "draw", extra: [String: Any] = [:]) throws {
        try d.addProvider(name: "comfy", kind: .comfyui, baseURL: comfyURL)
        var graph: [String: Any] = [
            "1": ["class_type": "UNETLoader", "inputs": ["unet_name": "base-model.safetensors"]],
            "4": ["class_type": "TextEncode", "inputs": ["text": "{{prompt}}", "clip": ["2", 0]]],
            "7": ["class_type": "EmptyLatent", "inputs": ["width": "{{width}}", "height": "{{height}}", "batch_size": 1]],
            "8": ["class_type": "Sampler", "inputs": ["seed": "{{seed}}", "steps": 4]],
            "9": ["class_type": "Save", "inputs": ["filename_prefix": "out {{width}}x{{height}}"]],
        ]
        if kind == .video { graph["5"] = ["class_type": "Video", "inputs": ["length": "{{frames}}", "image": "{{image}}"]] }
        var file: [String: Any] = ["workflow": graph]
        for (k, v) in extra { file[k] = v }
        let url = box.home.appendingPathComponent("export.json")
        try JSONSerialization.data(withJSONObject: file).write(to: url)
        try d.importWorkflow(from: url, name: name, kind: kind, server: "comfy")
        try d.setAllowed("comfy", allow: ["base-model.safetensors"])
    }

    private func ledgerRows(_ d: Delegates) -> [[String: Any]] {
        ((try? String(contentsOf: d.ledger, encoding: .utf8)) ?? "").split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
    }

    // MARK: Settings

    func testOldConfigStillReadsAndServersAreKeptApart() throws {
        let old = #"{"providers":[{"name":"acme","kind":"openai","baseURL":"https://a.example/v1","models":["m1"]}],"defaultModel":"m1"}"#
        let c = try JSONDecoder().decode(Delegates.Config.self, from: Data(old.utf8))
        XCTAssertNil(c.media)
        XCTAssertEqual(c.mediaList(.image), [])

        var new = c
        new.providers.append(.init(name: "comfy", kind: .comfyui, baseURL: comfyURL, models: []))
        new.media = Delegates.MediaLists(image: ["acme/img", "comfy/draw"], video: ["comfy/clip"])
        let data = try JSONEncoder().encode(new)
        let obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        // A version without ComfyUI support still reads "providers": the server is not in it.
        XCTAssertEqual((obj["providers"] as? [[String: Any]])?.map { $0["name"] as? String }, ["acme"])
        XCTAssertEqual((obj["mediaServers"] as? [[String: Any]])?.first?["kind"] as? String, "comfyui")
        let back = try JSONDecoder().decode(Delegates.Config.self, from: data)
        XCTAssertEqual(back, new)
        XCTAssertEqual(back.mediaList(.video), ["comfy/clip"])
    }

    func testRefs() {
        XCTAssertEqual(Delegates.MediaRef("studio/image-pro")?.provider, "studio")
        XCTAssertEqual(Delegates.MediaRef("studio/image-pro")?.model, "image-pro")
        XCTAssertEqual(Delegates.MediaRef("comfy/a/b")?.model, "a/b")
        for bad in ["image-pro", "/image", "studio/", "bad name/x", "studio/a=b", "studio/a b"] {
            XCTAssertNil(Delegates.MediaRef(bad), bad)
        }
        XCTAssertEqual(Delegates.nativeBase(studioURL), "https://studio.example/api/v1")
        XCTAssertEqual(Delegates.nativeBase(studioURL + "/"), "https://studio.example/api/v1")
        XCTAssertNil(Delegates.nativeBase("https://api.other.example/v1"))
        XCTAssertEqual(Delegates.mediaKind(ofModel: "brand-image-2"), .image)
        XCTAssertEqual(Delegates.mediaKind(ofModel: "brand-video-3"), .video)
        XCTAssertEqual(Delegates.mediaKind(ofModel: "happywan"), .video)
        XCTAssertNil(Delegates.mediaKind(ofModel: "brand-audio-tts"))
        XCTAssertNil(Delegates.mediaKind(ofModel: "chat-max"))
    }

    func testSettingListsChecksRefsAndKeepsMediaOutOfTheGateway() throws {
        let (box, d, _, _) = try setup()
        defer { withExtendedLifetime(box) {} }
        try studio(d)
        try comfy(d, box)
        try d.addProvider(name: "other", kind: .openai, baseURL: "https://api.other.example/v1", models: ["chat-b"])

        try d.setMedia(.image, ["studio/image-pro", "comfy/draw", "studio/image-pro"])
        XCTAssertEqual(d.config().mediaList(.image), ["studio/image-pro", "comfy/draw"])
        XCTAssertThrowsError(try d.setMedia(.image, ["nobody/x"]))
        XCTAssertThrowsError(try d.setMedia(.image, ["other/image-x"]))  // not Model Studio
        XCTAssertThrowsError(try d.setMedia(.video, ["comfy/draw"]))  // makes images
        XCTAssertThrowsError(try d.setMedia(.image, ["comfy/missing"]))
        XCTAssertThrowsError(try d.setMedia(.image, ["no-slash"]))

        // Neither the server nor the media models reach the gateway or the chat model lists.
        let yaml = box.read(d.gatewayConfig)
        XCTAssertFalse(yaml.contains("comfy"))
        XCTAssertFalse(yaml.contains("image-pro"))
        XCTAssertTrue(yaml.contains("chat-a"))
        XCTAssertFalse(box.read(d.childSettingsFile).contains("image-pro"))
        let state = d.state()
        XCTAssertEqual(state.models, ["chat-a", "chat-b"])
        XCTAssertEqual(state.providers.first { $0.name == "comfy" }?.models, [])
        XCTAssertEqual(state.providers.first { $0.name == "comfy" }?.templates, ["draw"])
        XCTAssertEqual(state.media.image, ["studio/image-pro", "comfy/draw"])
        XCTAssertEqual(state.media.currentImage, "studio/image-pro")
        XCTAssertEqual(state.media.templates.map(\.ref), ["comfy/draw"])
        XCTAssertEqual(state.media.templates.first?.placeholders, ["height", "prompt", "seed", "width"])

        // A ComfyUI server takes no chat models. Plain http is only for servers on local networks.
        XCTAssertThrowsError(try d.setModels("comfy", ["chat-c"]))
        XCTAssertThrowsError(try d.addProvider(name: "far", kind: .openai, baseURL: "http://models.example.com/v1"))

        // Removing a provider takes its refs out of the lists.
        try d.removeProvider("studio")
        XCTAssertEqual(d.config().mediaList(.image), ["comfy/draw"])
        try d.removeWorkflow("draw")
        XCTAssertNil(d.config().media)
        XCTAssertTrue(d.workflows().isEmpty)
    }

    func testImportTakesApiFormatOnly() throws {
        let (box, d, _, _) = try setup()
        defer { withExtendedLifetime(box) {} }
        let ui = try box.write("ui.json", #"{"nodes":[{"id":1}],"links":[]}"#)
        XCTAssertThrowsError(try d.importWorkflow(from: ui, name: "x", kind: .image, server: nil))  // no server yet
        try d.addProvider(name: "comfy", kind: .comfyui, baseURL: comfyURL)
        XCTAssertThrowsError(try d.importWorkflow(from: ui, name: "x", kind: .image, server: nil)) { e in
            XCTAssertTrue(e.localizedDescription.contains("Export (API)"))
        }
        let api = try box.write("api.json", #"{"3":{"class_type":"KSampler","inputs":{"seed":"{{seed}}"}},"6":{"class_type":"Text","inputs":{"text":"{{prompt}}"}}}"#)
        let info = try d.importWorkflow(from: api, name: "plain", kind: .image, server: comfyURL + "/")
        XCTAssertEqual(info.ref, "comfy/plain")
        XCTAssertEqual(info.placeholders, ["prompt", "seed"])
        XCTAssertThrowsError(try d.importWorkflow(from: api, name: "bad name", kind: .image, server: "comfy"))
    }

    // MARK: Filling templates

    func testFillKeepsNumbersAndEscapesNothing() throws {
        let graph: [String: Any] = [
            "a": ["inputs": ["text": "{{prompt}}", "w": "{{width}}", "label": "{{width}}x{{height}} px", "keep": "{{unknown}}", "n": 3]],
            "b": ["inputs": ["list": ["{{seed}}", 1]]],
        ]
        let prompt = #"a "quoted" prompt with {{width}} and \ back"#
        let filled = Delegates.fill(graph, ["prompt": prompt, "width": 832, "height": 480, "seed": 42]) as! [String: Any]
        let a = (filled["a"] as! [String: Any])["inputs"] as! [String: Any]
        XCTAssertEqual(a["text"] as? String, prompt)  // the value is data, never filled again
        XCTAssertEqual(a["w"] as? Int, 832)
        XCTAssertEqual(a["label"] as? String, "832x480 px")
        XCTAssertEqual(a["keep"] as? String, "{{unknown}}")
        XCTAssertEqual(a["n"] as? Int, 3)
        XCTAssertEqual(((filled["b"] as! [String: Any])["inputs"] as! [String: Any])["list"] as? [Int], [42, 1])
        // Still valid JSON with the prompt as one string.
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: filled))
    }

    func testFramesFollowTheTemplateGrid() {
        XCTAssertEqual(Delegates.frames(seconds: 5, template: [:]), 120)
        XCTAssertEqual(Delegates.frames(seconds: 2, template: ["fps": 16]), 32)
        let grid: [String: Any] = ["fps": 24, "frames": ["multiple": 17, "offset": 5, "min": 124, "max": 362]]
        XCTAssertEqual(Delegates.frames(seconds: 5, template: grid), 124)
        XCTAssertEqual(Delegates.frames(seconds: 1, template: grid), 124)
        XCTAssertEqual(Delegates.frames(seconds: 10, template: grid), 243)
        XCTAssertEqual(Delegates.frames(seconds: 60, template: grid), 362)
    }

    // MARK: Model Studio

    func testModelStudioImageRequestAndLedger() throws {
        let (box, d, runner, work) = try setup()
        defer { withExtendedLifetime(box) {} }
        try studio(d)
        try d.setMedia(.image, ["studio/image-pro"])
        let input = try box.write("work/in.png", "PNGIN")
        var sent: [String: Any]?
        runner.handler = { _, args in
            let c = Self.parse(args)
            if c.url.hasSuffix("/api/v1/services/aigc/multimodal-generation/generation") {
                sent = c.body
                return Self.reply(200, ["output": ["choices": [["message": ["content": [["type": "image", "image": "https://oss.example/x/out.png?Expires=1&Signature=abc"]]]]]]])
            }
            if c.url.hasPrefix("https://oss.example/") { return Self.saved(c) }
            return Self.reply(404, [:])
        }
        var req = Delegates.MediaRequest(kind: .image, prompt: "A red boat, at dawn!", directory: work.path)
        req.width = 1280
        req.height = 720
        req.image = "in.png"
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let result = try d.generate(req, now: now)

        XCTAssertEqual(result.model, "studio/image-pro")
        XCTAssertEqual(result.paths.count, 1)
        let path = result.paths[0]
        XCTAssertTrue(path.hasPrefix(work.appendingPathComponent("generated").path + "/"), path)
        XCTAssertTrue(path.hasSuffix("-a-red-boat-at-dawn.png"), path)
        XCTAssertEqual(box.read(URL(fileURLWithPath: path)), "PNGDATA")

        let body = try XCTUnwrap(sent)
        XCTAssertEqual(body["model"] as? String, "image-pro")
        let params = body["parameters"] as? [String: Any]
        XCTAssertEqual(params?["size"] as? String, "1280*720")
        XCTAssertNil(params?["n"])
        let content = (((body["input"] as? [String: Any])?["messages"] as? [[String: Any]])?.first?["content"]) as? [[String: Any]]
        XCTAssertEqual(content?.last?["text"] as? String, "A red boat, at dawn!")
        XCTAssertEqual(content?.first?["image"] as? String, "data:image/png;base64," + Data("PNGIN".utf8).base64EncodedString())
        _ = input

        // The key goes on standard input, never on the command line; the download gets no key.
        for call in runner.calls {
            XCTAssertFalse(call.args.joined(separator: " ").contains(studioKey))
            if call.args.contains("-o") { XCTAssertNil(call.stdin) }
        }
        XCTAssertTrue(runner.calls.contains { String(decoding: $0.stdin ?? Data(), as: UTF8.self).contains("Bearer \(studioKey)") })

        let rows = ledgerRows(d)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0]["call_type"] as? String, "image_generation")
        XCTAssertEqual(rows[0]["model"] as? String, "studio/image-pro")
        XCTAssertEqual(rows[0]["outcome"] as? String, "success")
        XCTAssertEqual(rows[0]["images"] as? Int, 1)
        let ledger = box.read(d.ledger)
        XCTAssertFalse(ledger.contains("boat"))
        XCTAssertFalse(ledger.contains("oss.example"))
        XCTAssertEqual(d.loadMediaHealth()["studio/image-pro"]?.ok, true)

        // Media rows are not chat requests.
        XCTAssertEqual(d.usage(), [])
        let made = d.state().media.usage7Days
        XCTAssertEqual(made.first?.model, "studio/image-pro")
        XCTAssertEqual(made.first?.made, 1)
    }

    func testExplicitOutputAndSeveralImages() throws {
        let (box, d, runner, work) = try setup()
        defer { withExtendedLifetime(box) {} }
        try studio(d)
        try d.setMedia(.image, ["studio/image-pro"])
        var asked: [Int] = []
        runner.handler = { _, args in
            let c = Self.parse(args)
            if c.url.contains("multimodal-generation") {
                asked.append(((c.body?["parameters"] as? [String: Any])?["n"] as? Int) ?? 1)
                // Answers with one image whatever n says.
                return Self.reply(200, ["output": ["choices": [["message": ["content": [["image": "https://oss.example/a.png"]]]]]]])
            }
            return Self.saved(c)
        }
        var req = Delegates.MediaRequest(kind: .image, prompt: "icons", directory: work.path)
        req.count = 3
        req.output = "art/logo.png"
        let r = try d.generate(req)
        XCTAssertEqual(asked, [3, 2, 1])
        XCTAssertEqual(r.paths.map { URL(fileURLWithPath: $0).lastPathComponent }, ["logo.png", "logo-2.png", "logo-3.png"])
        XCTAssertTrue(r.paths[0].hasPrefix(work.appendingPathComponent("art").path))
        XCTAssertEqual(ledgerRows(d).first?["images"] as? Int, 3)
    }

    func testModelStudioVideoJob() throws {
        let (box, d, runner, work) = try setup()
        defer { withExtendedLifetime(box) {} }
        try studio(d)
        try d.setMedia(.video, ["studio/video-3"])
        _ = try box.write("work/start.jpg", "JPG")
        var polls = 0
        var submitted: Curl?
        runner.handler = { _, args in
            let c = Self.parse(args)
            if c.url.hasSuffix("/api/v1/services/aigc/video-generation/video-synthesis") {
                submitted = c
                return Self.reply(200, ["output": ["task_id": "task-1", "task_status": "PENDING"]])
            }
            if c.url.hasSuffix("/api/v1/tasks/task-1") {
                polls += 1
                return polls < 3
                    ? Self.reply(200, ["output": ["task_status": "RUNNING"]])
                    : Self.reply(200, ["output": ["task_status": "SUCCEEDED", "video_url": "https://oss.example/v/clip.mp4?sig=1"]])
            }
            if c.url.hasPrefix("https://oss.example/") { return Self.saved(c, "MP4") }
            return Self.reply(404, [:])
        }
        var req = Delegates.MediaRequest(kind: .video, prompt: "waves", directory: work.path)
        req.seconds = 8
        req.image = "start.jpg"
        let r = try d.generate(req)
        XCTAssertEqual(polls, 3)
        XCTAssertTrue(r.paths[0].hasSuffix("-waves.mp4"))
        let c = try XCTUnwrap(submitted)
        XCTAssertTrue(c.headers.contains("X-DashScope-Async: enable"))
        XCTAssertEqual(c.body?["model"] as? String, "video-3")
        let input = c.body?["input"] as? [String: Any]
        XCTAssertEqual(input?["prompt"] as? String, "waves")
        XCTAssertTrue((input?["img_url"] as? String)?.hasPrefix("data:image/jpeg;base64,") == true)
        XCTAssertEqual((c.body?["parameters"] as? [String: Any])?["duration"] as? Int, 8)
        let row = ledgerRows(d).last
        XCTAssertEqual(row?["call_type"] as? String, "video_generation")
        XCTAssertEqual(row?["videos"] as? Int, 1)
        XCTAssertEqual(row?["video_seconds"] as? Double, 8)
    }

    func testFailedJobMovesOnAndTheFailingModelGoesLast() throws {
        let (box, d, runner, work) = try setup()
        defer { withExtendedLifetime(box) {} }
        try studio(d)
        try d.setMedia(.video, ["studio/video-a", "studio/video-b"])
        runner.handler = { _, args in
            let c = Self.parse(args)
            if c.url.hasSuffix("video-synthesis") {
                let id = (c.body?["model"] as? String) == "video-a" ? "ta" : "tb"
                return Self.reply(200, ["output": ["task_id": id]])
            }
            if c.url.hasSuffix("/tasks/ta") {
                return Self.reply(200, ["output": ["task_status": "FAILED", "code": "InternalError", "message": "busy"]])
            }
            if c.url.hasSuffix("/tasks/tb") { return Self.reply(200, ["output": ["task_status": "SUCCEEDED", "video_url": "https://oss.example/b.mp4"]]) }
            return Self.saved(c)
        }
        let r = try d.generate(Delegates.MediaRequest(kind: .video, prompt: "rain", directory: work.path))
        XCTAssertEqual(r.model, "studio/video-b")
        XCTAssertEqual(r.skipped.map(\.model), ["studio/video-a"])
        XCTAssertTrue(r.skipped[0].error.contains("busy"))
        XCTAssertEqual(d.mediaCandidates(.video), ["studio/video-b", "studio/video-a"])
        XCTAssertEqual(ledgerRows(d).map { $0["outcome"] as? String }, ["failure", "success"])
    }

    func testBadRequestDoesNotBlameTheModel() throws {
        let (box, d, runner, work) = try setup()
        defer { withExtendedLifetime(box) {} }
        try studio(d)
        try d.setMedia(.image, ["studio/image-a", "studio/image-b"])
        runner.handler = { _, _ in Self.reply(400, ["code": "InvalidParameter", "message": "size is not supported"]) }
        XCTAssertThrowsError(try d.generate(Delegates.MediaRequest(kind: .image, prompt: "x", directory: work.path))) { e in
            XCTAssertTrue(e.localizedDescription.contains("size is not supported"))
        }
        XCTAssertEqual(runner.calls.count, 1)  // the next model would refuse it too
        XCTAssertTrue(d.loadMediaHealth().isEmpty)
    }

    func testJobTimesOut() throws {
        let (box, d, runner, work) = try setup()
        defer { withExtendedLifetime(box) {} }
        try studio(d)
        try d.setMedia(.video, ["studio/video-a", "studio/video-b"])
        runner.handler = { _, args in
            let c = Self.parse(args)
            if c.url.hasSuffix("video-synthesis") { return Self.reply(200, ["output": ["task_id": "t"]]) }
            return Self.reply(200, ["output": ["task_status": "RUNNING"]])
        }
        var req = Delegates.MediaRequest(kind: .video, prompt: "slow", directory: work.path)
        req.timeout = 0.2
        XCTAssertThrowsError(try d.generate(req)) { e in XCTAssertTrue(e.localizedDescription.contains("not ready in time")) }
        // A slow job is not the model failing: no other model is started and nothing is marked.
        XCTAssertFalse(runner.calls.contains { Self.parse($0.args).body?["model"] as? String == "video-b" })
        XCTAssertTrue(d.loadMediaHealth().isEmpty)
        XCTAssertEqual(ledgerRows(d).first?["outcome"] as? String, "failure")
    }

    // MARK: ComfyUI

    func testComfyRunFillsTheTemplateAndDownloadsTheOutput() throws {
        let (box, d, runner, work) = try setup()
        defer { withExtendedLifetime(box) {} }
        try comfy(d, box)
        try d.setMedia(.image, ["comfy/draw"])
        var graph: [String: Any]?
        var historyCalls = 0
        runner.handler = { _, args in
            let c = Self.parse(args)
            switch c.url {
            case self.comfyURL + "/prompt":
                graph = c.body?["prompt"] as? [String: Any]
                XCTAssertNotNil(c.body?["client_id"] as? String)
                return Self.reply(200, ["prompt_id": "p-1", "number": 1])
            case self.comfyURL + "/history/p-1":
                historyCalls += 1
                if historyCalls < 2 { return Self.reply(200, [:]) }
                return Self.reply(200, ["p-1": [
                    "status": ["status_str": "success", "completed": true],
                    "outputs": ["9": ["images": [
                        ["filename": "prev_001.png", "subfolder": "", "type": "temp"],
                        ["filename": "out_001.png", "subfolder": "sub", "type": "output"],
                    ]]],
                ]])
            default:
                if c.url.hasPrefix(self.comfyURL + "/view?") { return Self.saved(c) }
                return Self.reply(404, [:])
            }
        }
        var req = Delegates.MediaRequest(kind: .image, prompt: "a fox", directory: work.path)
        req.width = 768
        let r = try d.generate(req)
        XCTAssertEqual(r.model, "comfy/draw")
        let g = try XCTUnwrap(graph)
        func inputs(_ n: String) -> [String: Any] { (g[n] as? [String: Any])?["inputs"] as? [String: Any] ?? [:] }
        XCTAssertEqual(inputs("4")["text"] as? String, "a fox")
        XCTAssertEqual(inputs("7")["width"] as? Int, 768)
        XCTAssertEqual(inputs("7")["height"] as? Int, 1024)
        XCTAssertNotNil(inputs("8")["seed"] as? Int)
        XCTAssertEqual(inputs("9")["filename_prefix"] as? String, "out 768x1024")
        // The saved output, not the preview, and asked for by name.
        let view = runner.calls.map { Self.parse($0.args) }.filter { $0.url.contains("/view?") }
        XCTAssertEqual(view.count, 2)
        XCTAssertTrue(view[0].url.contains("filename=out_001.png") && view[0].url.contains("subfolder=sub") && view[0].url.contains("type=output"))
        XCTAssertEqual(r.paths.count, 2)
        let get = try XCTUnwrap(runner.calls.first { $0.args.contains("-o") }).args
        XCTAssertEqual(get[get.firstIndex(of: "--proto")! + 1], "=http")
        XCTAssertFalse(runner.calls.contains { $0.stdin != nil })  // no key for ComfyUI
    }

    func testComfyVideoUploadsTheStartImageAndReportsServerErrors() throws {
        let (box, d, runner, work) = try setup()
        defer { withExtendedLifetime(box) {} }
        try comfy(d, box, kind: .video, name: "clip", extra: ["fps": 24, "frames": ["multiple": 17, "offset": 5, "min": 124]])
        try d.setMedia(.video, ["comfy/clip"])
        _ = try box.write("work/first frame;1.png", "PNG")
        var graph: [String: Any]?
        runner.handler = { _, args in
            let c = Self.parse(args)
            if c.url == self.comfyURL + "/upload/image" {
                XCTAssertTrue(c.form.contains("overwrite=true"))
                XCTAssertFalse(c.form.joined().contains(";1"))  // sent as a copy with a plain name
                return Self.reply(200, ["name": "up.png", "subfolder": "", "type": "input"])
            }
            if c.url == self.comfyURL + "/prompt" {
                graph = c.body?["prompt"] as? [String: Any]
                return Self.reply(200, ["prompt_id": "p-2"])
            }
            if c.url == self.comfyURL + "/history/p-2" {
                return Self.reply(200, ["p-2": ["status": [
                    "status_str": "error", "completed": false,
                    "messages": [["execution_error", ["node_type": "Video", "exception_message": "out of memory\n"]]],
                ]]])
            }
            return Self.reply(404, [:])
        }
        var req = Delegates.MediaRequest(kind: .video, prompt: "a fox runs", directory: work.path)
        req.image = "first frame;1.png"
        XCTAssertThrowsError(try d.generate(req)) { e in
            XCTAssertTrue(e.localizedDescription.contains("Video: out of memory"), e.localizedDescription)
        }
        let video = ((graph?["5"] as? [String: Any])?["inputs"] as? [String: Any]) ?? [:]
        XCTAssertEqual(video["image"] as? String, "up.png")
        XCTAssertEqual(video["length"] as? Int, 124)
        XCTAssertEqual(d.loadMediaHealth()["comfy/clip"]?.ok, false)

        // Without an input image, a template that needs one says so.
        XCTAssertThrowsError(try d.generate(Delegates.MediaRequest(kind: .video, prompt: "x", directory: work.path))) { e in
            XCTAssertTrue(e.localizedDescription.contains("needs an input image"))
        }
    }

    func testChecksAskNoGeneration() throws {
        let (box, d, runner, _) = try setup()
        defer { withExtendedLifetime(box) {} }
        try studio(d)
        try comfy(d, box)
        try d.setMedia(.image, ["studio/image-pro", "studio/image-gone", "comfy/draw"])
        var hasModel = true
        runner.handler = { _, args in
            let c = Self.parse(args)
            if c.url == self.studioURL + "/models" {
                return Self.reply(200, ["data": [["id": "chat-a"], ["id": "image-pro"], ["id": "video-3"], ["id": "voice-tts"]]])
            }
            if c.url == self.comfyURL + "/system_stats" { return Self.reply(200, ["system": [:]]) }
            if c.url == self.comfyURL + "/object_info/UNETLoader" {
                return Self.reply(200, ["UNETLoader": ["input": ["required": ["unet_name": [hasModel ? ["base-model.safetensors"] : ["other.safetensors"]]]]]])
            }
            return Self.reply(404, [:])
        }
        var found = d.checkMedia()
        XCTAssertEqual(found["studio/image-pro"]?.ok, true)
        XCTAssertEqual(found["studio/image-gone"]?.ok, false)
        XCTAssertEqual(found["comfy/draw"]?.ok, true)
        hasModel = false
        found = d.checkMedia(["comfy/draw"])
        XCTAssertEqual(found["comfy/draw"]?.ok, false)
        XCTAssertFalse(runner.calls.contains { $0.args.contains("POST") })
        XCTAssertEqual(runner.calls.filter { Self.parse($0.args).url.hasSuffix("/models") }.count, 1)  // once per provider

        let offers = d.availableMedia()
        XCTAssertEqual(Set(offers.map(\.ref)), ["studio/image-pro", "studio/video-3", "comfy/draw"])
        XCTAssertEqual(Set(d.state().media.offered.map(\.ref)), ["studio/image-pro", "studio/video-3", "comfy/draw"])
    }

    // MARK: Addresses from answers

    func testDownloadsOnlyFromSafeAddresses() throws {
        XCTAssertEqual(Delegates.downloadProtocols("https://oss.example/a.png?sig=1", httpHost: nil), "=https")
        XCTAssertEqual(Delegates.downloadProtocols("http://comfy.local:8188/view?filename=a.png", httpHost: "comfy.local"), "=http")
        for bad in [
            "http://oss.example/a.png", "http://elsewhere.example/view", "file:///etc/passwd", "ftp://oss.example/a.png",
            "https://user:pw@oss.example/a.png", "-o/tmp/x", "", "gopher://x",
        ] {
            XCTAssertNil(Delegates.downloadProtocols(bad, httpHost: bad.contains("elsewhere") ? "comfy.local" : nil), bad)
        }

        let (box, d, runner, work) = try setup()
        defer { withExtendedLifetime(box) {} }
        try studio(d)
        try d.setMedia(.image, ["studio/image-pro"])
        var answer = "file:///etc/passwd"
        runner.handler = { _, args in
            let c = Self.parse(args)
            if c.url.contains("multimodal-generation") {
                return Self.reply(200, ["output": ["choices": [["message": ["content": [["image": answer]]]]]]])
            }
            return Self.saved(c)
        }
        XCTAssertThrowsError(try d.generate(Delegates.MediaRequest(kind: .image, prompt: "x", directory: work.path))) { e in
            XCTAssertTrue(e.localizedDescription.contains("does not download from"), e.localizedDescription)
        }
        XCTAssertFalse(runner.calls.contains { $0.args.contains("-o") })

        answer = "https://oss.example/ok.png"
        _ = try d.generate(Delegates.MediaRequest(kind: .image, prompt: "x", directory: work.path))
        let get = try XCTUnwrap(runner.calls.last { $0.args.contains("-o") }).args
        // The address is the value of --url, never a bare argument, and redirects stay https.
        XCTAssertEqual(get.suffix(2), ["--url", "https://oss.example/ok.png"])
        XCTAssertEqual(get[get.firstIndex(of: "--proto")! + 1], "=https")
        XCTAssertEqual(get[get.firstIndex(of: "--proto-redir")! + 1], "=https")
    }

    func testServerAddressesAllowHttpOnlyOnLocalNetworks() {
        for ok in [
            "https://comfy.example.com", "http://localhost:8188", "http://127.0.0.1:8188", "http://[::1]:8188",
            "http://10.1.2.3:8188", "http://172.16.0.5", "http://172.31.255.1", "http://192.168.1.20:8188",
            "http://100.64.0.1", "http://100.127.9.9", "http://gpu.local:8188", "http://box.lan", "http://host.tail0.ts.net:8188",
            "http://app.localhost",
        ] {
            XCTAssertTrue(Delegates.isServerAddress(ok), ok)
        }
        for bad in [
            "http://comfy.example.com", "http://8.8.8.8", "http://172.32.0.1", "http://172.15.0.1", "http://100.128.0.1",
            "http://100.63.0.1", "http://192.169.1.1", "http://local", "http://ts.net", "http://evil.ts.net.example.com",
            "ftp://10.0.0.1", "http://10.0.0.1:8188/?q=1", "http://user@10.0.0.1",
        ] {
            XCTAssertFalse(Delegates.isServerAddress(bad), bad)
        }
    }

    func testUnsafeComfyFileNamesAreSkipped() {
        func item(_ name: String, _ sub: String = "") -> [String: Any] { ["filename": name, "subfolder": sub, "type": "output"] }
        let history: [String: Any] = ["p": [
            "status": ["status_str": "success", "completed": true],
            "outputs": ["9": ["images": [
                item("../evil.png"), item(".hidden.png"), item("a/b.png"), item("a\\b.png"), item("ok.png", "../up"),
                item("ok.png", "/abs"), item("good.png", "run/1"),
            ]]],
        ]]
        let files = Delegates.comfyOutputs(history, id: "p", kind: .image).files
        XCTAssertEqual(files.map { $0["filename"] }, ["good.png"])
        XCTAssertEqual(files.first?["subfolder"], "run/1")
    }

    // MARK: Instructions and usage

    func testInstructionsBlockNamesWorkingMediaModels() {
        var c = Delegates.Config()
        XCTAssertFalse(Delegates.instructions(for: c).contains("Images and video"))
        c.media = Delegates.MediaLists(image: ["studio/image-a", "comfy/draw"], video: [])
        let health = ["studio/image-a": Delegates.ModelHealth(ok: false, checkedAt: 1)]
        let block = Delegates.instructions(for: c, health: [:], mediaHealth: health)
        XCTAssertTrue(block.contains("### Images and video"))
        XCTAssertTrue(block.contains("spillover delegate image \"prompt\""))
        XCTAssertFalse(block.contains("spillover delegate video \"prompt\""))
        XCTAssertTrue(block.contains("- Images use comfy/draw."))
        XCTAssertTrue(block.contains("./generated/"))
        XCTAssertTrue(block.contains("Read it"))
        XCTAssertTrue(block.hasSuffix(Delegates.endMarker))
        XCTAssertTrue(Delegates.markersAreBalanced(block))
    }

    func testMediaUsageByModel() {
        let text = """
            {"ts":"2026-01-02T10:00:00.000Z","model":"s/img","outcome":"success","call_type":"image_generation","images":2,"duration_s":10}
            {"ts":"2026-01-02T11:00:00.000Z","model":"s/img","outcome":"failure","call_type":"image_generation","images":0,"duration_s":1}
            {"ts":"2026-01-02T12:00:00.000Z","model":"s/vid","outcome":"success","call_type":"video_generation","videos":1,"video_seconds":5,"duration_s":200}
            {"ts":"2026-01-02T12:00:00.000Z","model":"chat-a","outcome":"success","call_type":"anthropic_messages","input_tokens":5}
            {"ts":"2025-12-01T12:00:00.000Z","model":"s/vid","outcome":"success","call_type":"video_generation","videos":1}
            """
        let rows = Delegates.mediaUsage(text, since: "2026-01-01", timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(rows.map(\.model), ["s/img", "s/vid"])
        XCTAssertEqual(rows[0].made, 2)
        XCTAssertEqual(rows[0].failures, 1)
        XCTAssertEqual(rows[0].runs, 2)
        XCTAssertEqual(rows[1].kind, .video)
        XCTAssertEqual(rows[1].videoSeconds, 5)
        XCTAssertEqual(rows[1].generationSeconds, 200)
        // Chat totals leave media rows out.
        let chat = Delegates.summarize(text, since: nil, timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(chat.map(\.model), ["chat-a"])
    }

    func testSlugAndOutputNames() throws {
        XCTAssertEqual(Delegates.slug("A Red Boat, at dawn! On the lake today"), "a-red-boat-at-dawn-on")
        XCTAssertEqual(Delegates.slug("日本"), "media")
        XCTAssertEqual(Delegates.slug("Café crème"), "cafe-creme")
        let box = try Sandbox()
        let dir = try box.mkdir("out")
        var req = Delegates.MediaRequest(kind: .image, prompt: "x", directory: box.home.path)
        req.output = "out"
        var plan = Delegates.OutputPlan(request: req, now: Date(timeIntervalSince1970: 0))
        let first = try plan.next(ext: "png")
        try Data().write(to: first)
        let second = try plan.next(ext: "png")
        XCTAssertEqual(first.deletingLastPathComponent().path, dir.path)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(second.lastPathComponent.hasSuffix("-x-2.png"))
    }
}
