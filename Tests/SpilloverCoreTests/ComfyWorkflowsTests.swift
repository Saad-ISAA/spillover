import Foundation
import XCTest

@testable import SpilloverCore

/// ComfyUI's own workflows as templates: the editor-to-API conversion (made-up fixtures in the
/// shapes the server serves), the live model list with its statuses, and image-input routing.
/// Temp homes and a fake curl only.
final class ComfyWorkflowsTests: XCTestCase {
    private let comfyURL = "http://comfy.local:8188"

    // MARK: Fixtures

    /// `/object_info` for the nodes the fixture uses.
    static let objectInfo: [String: Any] = {
        func node(_ required: [(String, Any)], optional: [(String, Any)] = [], output: [String], saves: Bool = false) -> [String: Any] {
            [
                "input": ["required": Dictionary(uniqueKeysWithValues: required), "optional": Dictionary(uniqueKeysWithValues: optional)],
                "input_order": ["required": required.map(\.0), "optional": optional.map(\.0)],
                "output": output, "output_node": saves,
            ]
        }
        let seed: [Any] = ["INT", ["default": 0, "control_after_generate": true]]
        let text: [Any] = ["STRING", ["multiline": true]]
        return [
            "LoadImage": node([("image", [["pic.png", "second.png"], ["image_upload": true]])], output: ["IMAGE", "MASK"]),
            "ResolutionSelector": node(
                [("aspect_ratio", ["COMBO", ["options": ["1:1 (Square)"]]]), ("megapixels", ["FLOAT", [:]]), ("multiple", ["INT", [:]])],
                output: ["INT", "INT"]),
            "SaveImage": node([("images", ["IMAGE", [:]]), ("filename_prefix", ["STRING", [:]])], output: [], saves: true),
            "UNETLoader": node(
                [("unet_name", [["tiny_model_bf16.safetensors", "alt_model_fp8.safetensors"], [:]]), ("weight_dtype", [["default"], [:]])],
                output: ["MODEL"]),
            "CLIPLoader": node([("clip_name", [["tiny_te.safetensors"], [:]]), ("type", [["tiny"], [:]])], output: ["CLIP"]),
            "VAELoader": node([("vae_name", [["tiny_vae.safetensors"], [:]])], output: ["VAE"]),
            "CLIPTextEncode": node([("text", text), ("clip", ["CLIP", [:]])], output: ["CONDITIONING"]),
            "EditEncode": node(
                [("conditioning", ["CONDITIONING", [:]]), ("image", ["IMAGE", [:]])], optional: [("image2", ["IMAGE", [:]])],
                output: ["CONDITIONING"]),
            "EmptyLatentImage": node([("width", ["INT", [:]]), ("height", ["INT", [:]]), ("batch_size", ["INT", [:]])], output: ["LATENT"]),
            "KSampler": node(
                [
                    ("model", ["MODEL", [:]]), ("seed", seed), ("steps", ["INT", [:]]), ("cfg", ["FLOAT", [:]]),
                    ("sampler_name", [["euler"], [:]]), ("scheduler", [["normal"], [:]]), ("positive", ["CONDITIONING", [:]]),
                    ("negative", ["CONDITIONING", [:]]), ("latent_image", ["LATENT", [:]]), ("denoise", ["FLOAT", [:]]),
                ], output: ["LATENT"]),
            "VAEDecode": node([("samples", ["LATENT", [:]]), ("vae", ["VAE", [:]])], output: ["IMAGE"]),
            "PrimitiveInt": node([("value", ["INT", ["control_after_generate": "fixed"]])], output: ["INT"]),
            "PrimitiveBoolean": node([("value", ["BOOLEAN", [:]])], output: ["BOOLEAN"]),
            "ComfySwitchNode": node(
                [("switch", ["BOOLEAN", [:]])], optional: [("on_false", ["COMFY_MATCHTYPE_V3", [:]]), ("on_true", ["COMFY_MATCHTYPE_V3", [:]])],
                output: ["COMFY_MATCHTYPE_V3"]),
            "SaveMovie": node(
                [
                    ("video", ["VIDEO", [:]]), ("filename_prefix", ["STRING", [:]]),
                    ("format", ["COMFY_DYNAMICCOMBO_V3", ["options": [
                        ["key": "auto", "inputs": ["required": ["codec": ["COMFY_DYNAMICCOMBO_V3", ["options": [["key": "auto", "inputs": ["required": [:]]]]]]]]],
                        ["key": "png", "inputs": ["required": ["depth": ["COMBO", ["default": "8-bit", "options": ["8-bit"]]], "space": ["COMBO", ["default": "sRGB", "options": ["sRGB"]]]]]],
                    ]]]),
                ], output: [], saves: true),
        ]
    }()

    /// An editor-format workflow: a note, a reroute, two input images, a resolution picker and a
    /// subgraph holding the model, prompts, a speed-up switch and the sampler. With `second`, a
    /// switched-off copy of the subgraph runs another model into its own save node.
    static func editorWorkflow(second: Bool = false) -> [String: Any] {
        func input(_ name: String, _ type: String, _ link: Int?, widget: Bool = false) -> [String: Any] {
            var d: [String: Any] = ["name": name, "type": type, "link": link as Any]
            if widget { d["widget"] = ["name": name] }
            return d
        }
        func out(_ name: String, _ type: String, _ links: [Int]) -> [String: Any] { ["name": name, "type": type, "links": links] }
        func l(_ id: Int, _ o: Int, _ os: Int, _ t: Int, _ ts: Int) -> [String: Any] {
            ["id": id, "origin_id": o, "origin_slot": os, "target_id": t, "target_slot": ts, "type": "*"]
        }
        let sub: [String: Any] = [
            "id": "0000aaaa-sub", "name": "Edit (Tiny)",
            "inputs": [
                ["name": "image", "type": "IMAGE", "linkIds": [31]], ["name": "image2", "type": "IMAGE", "linkIds": [32]],
                ["name": "width", "type": "INT", "linkIds": [33]], ["name": "height", "type": "INT", "linkIds": [34]],
                ["name": "prompt", "type": "STRING", "linkIds": [35]], ["name": "seed", "type": "INT", "linkIds": [36]],
                ["name": "unet_name", "type": "COMBO", "linkIds": [37]],
            ],
            "outputs": [["name": "IMAGE", "type": "IMAGE", "linkIds": [20]]],
            "nodes": [
                ["id": 11, "type": "UNETLoader", "inputs": [input("unet_name", "COMBO", 37, widget: true)], "widgets_values": ["tiny_model_int8.safetensors", "default"]],
                ["id": 13, "type": "CLIPLoader", "widgets_values": ["tiny_te.safetensors", "tiny"]],
                ["id": 14, "type": "CLIPTextEncode", "inputs": [input("clip", "CLIP", 41), input("text", "STRING", 35, widget: true)], "widgets_values": [""]],
                ["id": 15, "type": "CLIPTextEncode", "inputs": [input("clip", "CLIP", 42)], "widgets_values": ["blurry"]],
                ["id": 16, "type": "EditEncode", "inputs": [input("conditioning", "CONDITIONING", 43), input("image", "IMAGE", 31), input("image2", "IMAGE", 32)]],
                ["id": 17, "type": "EmptyLatentImage", "inputs": [input("width", "INT", 33, widget: true), input("height", "INT", 34, widget: true)], "widgets_values": [64, 64, 1]],
                [
                    "id": 18, "type": "KSampler",
                    "inputs": [
                        input("model", "MODEL", 40), input("positive", "CONDITIONING", 44), input("negative", "CONDITIONING", 45),
                        input("latent_image", "LATENT", 46), input("seed", "INT", 36, widget: true), input("steps", "INT", 53, widget: true),
                    ],
                    "widgets_values": [1, "randomize", 99, 1, "euler", "normal", 1],
                ],
                ["id": 19, "type": "VAEDecode", "inputs": [input("samples", "LATENT", 47), input("vae", "VAE", 48)]],
                ["id": 20, "type": "VAELoader", "widgets_values": ["tiny_vae.safetensors"]],
                ["id": 21, "type": "PrimitiveInt", "widgets_values": [4, "fixed"]],
                ["id": 22, "type": "PrimitiveInt", "widgets_values": [20, "fixed"]],
                ["id": 23, "type": "PrimitiveBoolean", "title": "Enable turbo LoRA", "widgets_values": [false]],
                [
                    "id": 24, "type": "ComfySwitchNode",
                    "inputs": [input("on_false", "INT", 51), input("on_true", "INT", 50), input("switch", "BOOLEAN", 52, widget: true)],
                    "widgets_values": [false],
                ],
                ["id": 25, "type": "Note", "widgets_values": ["read me"]],
            ],
            "links": [
                l(31, -10, 0, 16, 1), l(32, -10, 1, 16, 2), l(33, -10, 2, 17, 0), l(34, -10, 3, 17, 1), l(35, -10, 4, 14, 1),
                l(36, -10, 5, 18, 4), l(37, -10, 6, 11, 0), l(40, 11, 0, 18, 0), l(41, 13, 0, 14, 0), l(42, 13, 0, 15, 0),
                l(43, 14, 0, 16, 0), l(44, 16, 0, 18, 1), l(45, 15, 0, 18, 2), l(46, 17, 0, 18, 3), l(47, 18, 0, 19, 0),
                l(48, 20, 0, 19, 1), l(20, 19, 0, -20, 0), l(50, 21, 0, 24, 1), l(51, 22, 0, 24, 0), l(52, 23, 0, 24, 2),
                l(53, 24, 0, 18, 5),
            ],
        ]
        var nodes: [[String: Any]] = [
            ["id": 1, "type": "MarkdownNote", "widgets_values": ["## About"]],
            ["id": 2, "type": "LoadImage", "outputs": [out("IMAGE", "IMAGE", [101, 108])], "widgets_values": ["pic.png", "image"]],
            ["id": 3, "type": "LoadImage", "outputs": [out("IMAGE", "IMAGE", [102])], "widgets_values": ["second.png", "image"]],
            ["id": 4, "type": "ResolutionSelector", "widgets_values": ["1:1 (Square)", 1.0, 8]],
            ["id": 5, "type": "Reroute", "inputs": [input("", "*", 101)]],
            [
                "id": 6, "type": "0000aaaa-sub", "mode": 0,
                "inputs": [
                    input("image", "IMAGE", 105), input("image2", "IMAGE", 102), input("width", "INT", 103, widget: true),
                    input("height", "INT", 104, widget: true),
                ],
                "outputs": [out("IMAGE", "IMAGE", [106])],
                "widgets_values": [512, 512, "a cat", 5, "randomize", "tiny_model_int8.safetensors"],
            ],
            ["id": 7, "type": "SaveImage", "inputs": [input("images", "IMAGE", 106)], "widgets_values": ["Tiny"]],
        ]
        var links: [[Any]] = [
            [101, 2, 0, 5, 0, "IMAGE"], [105, 5, 0, 6, 0, "IMAGE"], [102, 3, 0, 6, 1, "IMAGE"], [103, 4, 0, 6, 2, "INT"],
            [104, 4, 1, 6, 3, "INT"], [106, 6, 0, 7, 0, "IMAGE"],
        ]
        if second {
            nodes.append([
                "id": 9, "type": "0000aaaa-sub", "mode": 4,
                "inputs": [input("image", "IMAGE", 108)], "outputs": [out("IMAGE", "IMAGE", [109])],
                "widgets_values": [320, 240, "a dog", 7, "fixed", "alt_model_fp8.safetensors"],
            ])
            nodes.append(["id": 10, "type": "SaveImage", "inputs": [input("images", "IMAGE", 109)], "widgets_values": ["Alt"]])
            links += [[108, 2, 0, 9, 0, "IMAGE"], [109, 9, 0, 10, 0, "IMAGE"]]
        }
        return ["nodes": nodes, "links": links, "definitions": ["subgraphs": [sub]]]
    }

    private func node(_ g: [String: Any], _ id: String) -> [String: Any] { (g[id] as? [String: Any])?["inputs"] as? [String: Any] ?? [:] }

    // MARK: Conversion

    func testEditorWorkflowBecomesAnApiTemplate() throws {
        let c = try ComfyEditor.convert(Self.editorWorkflow(), objectInfo: Self.objectInfo, kind: .image, model: nil, fast: false)
        let g = c.graph
        XCTAssertEqual(Set(g.keys), ["2", "7", "6:11", "6:13", "6:14", "6:15", "6:16", "6:17", "6:18", "6:19", "6:20"])
        // Subgraph inputs, the reroute and the instance's own values all reach the inner nodes.
        XCTAssertEqual(node(g, "6:16")["image"] as? [AnyHashable], ["2", 0])
        XCTAssertNil(node(g, "6:16")["image2"], "the second image is left out")
        XCTAssertEqual(node(g, "2")["image"] as? String, "{{image}}")
        XCTAssertEqual(node(g, "6:14")["text"] as? String, "{{prompt}}")
        XCTAssertEqual(node(g, "6:15")["text"] as? String, "{{negative}}")
        XCTAssertEqual(c.defaults["negative"] as? String, "blurry")
        XCTAssertEqual(node(g, "6:17")["width"] as? String, "{{width}}")
        XCTAssertEqual(node(g, "6:17")["height"] as? String, "{{height}}")
        XCTAssertEqual(node(g, "6:18")["seed"] as? String, "{{seed}}")
        XCTAssertEqual(node(g, "6:18")["steps"] as? Int, 20, "the switch is folded into its value")
        XCTAssertEqual(node(g, "6:18")["sampler_name"] as? String, "euler", "the seed's control value is skipped")
        XCTAssertEqual(node(g, "6:18")["positive"] as? [AnyHashable], ["6:16", 0])
        // The server's copy of the model, at another precision.
        XCTAssertEqual(node(g, "6:11")["unet_name"] as? String, "tiny_model_bf16.safetensors")
        XCTAssertEqual(c.model, "tiny_model_bf16.safetensors")
        XCTAssertTrue(c.notes.contains { $0.contains("tiny_model_bf16.safetensors, the server's copy of tiny_model_int8.safetensors") })
        XCTAssertEqual(node(g, "7")["filename_prefix"] as? String, "spillover")
        XCTAssertEqual(Delegates.placeholders(in: g), ["height", "image", "negative", "prompt", "seed", "width"])
    }

    func testFastModeTurnsOnTheSpeedSwitch() throws {
        let c = try ComfyEditor.convert(Self.editorWorkflow(), objectInfo: Self.objectInfo, kind: .image, model: nil, fast: true)
        XCTAssertEqual(node(c.graph, "6:18")["steps"] as? Int, 4)
        XCTAssertTrue(c.notes.contains("Turned on the workflow's speed-up LoRA."))
    }

    func testAModelOnASwitchedOffBranchIsPickedByName() throws {
        let editor = Self.editorWorkflow(second: true)
        let first = try ComfyEditor.convert(editor, objectInfo: Self.objectInfo, kind: .image, model: nil, fast: false)
        XCTAssertNotNil(first.graph["7"])
        XCTAssertNil(first.graph["10"])
        let alt = try ComfyEditor.convert(editor, objectInfo: Self.objectInfo, kind: .image, model: "alt_model_fp8.safetensors", fast: false)
        XCTAssertEqual(alt.model, "alt_model_fp8.safetensors")
        XCTAssertNotNil(alt.graph["10"])
        XCTAssertNil(alt.graph["7"])
        XCTAssertEqual(node(alt.graph, "9:11")["unet_name"] as? String, "alt_model_fp8.safetensors")
        XCTAssertEqual(alt.defaults["width"] as? Int, 320)
        XCTAssertTrue(alt.notes.contains("Uses a part of the workflow that ships switched off."))
        XCTAssertThrowsError(try ComfyEditor.convert(editor, objectInfo: Self.objectInfo, kind: .image, model: "nowhere.safetensors", fast: false)) {
            XCTAssertTrue($0.localizedDescription.contains("does not run nowhere.safetensors"), $0.localizedDescription)
        }
    }

    func testRefusesWhatTheServerCannotRun() throws {
        func editing(_ change: (inout [String: Any]) -> Void) -> [String: Any] {
            var e = Self.editorWorkflow()
            var defs = e["definitions"] as! [String: Any]
            var sub = (defs["subgraphs"] as! [[String: Any]])[0]
            change(&sub)
            defs["subgraphs"] = [sub]
            e["definitions"] = defs
            return e
        }
        func nodes(_ sub: inout [String: Any], _ id: Int, _ change: (inout [String: Any]) -> Void) {
            var list = sub["nodes"] as! [[String: Any]]
            let i = list.firstIndex { ($0["id"] as? Int) == id }!
            change(&list[i])
            sub["nodes"] = list
        }
        let unknown = editing { sub in nodes(&sub, 16) { $0["type"] = "SomethingElse" } }
        XCTAssertThrowsError(try ComfyEditor.convert(unknown, objectInfo: Self.objectInfo, kind: .image, model: nil, fast: false)) {
            XCTAssertTrue($0.localizedDescription.contains("needs the node 'SomethingElse'"), $0.localizedDescription)
        }
        let missing = editing { sub in nodes(&sub, 13) { $0["widgets_values"] = ["other_te.safetensors", "tiny"] } }
        XCTAssertThrowsError(try ComfyEditor.convert(missing, objectInfo: Self.objectInfo, kind: .image, model: nil, fast: false)) {
            XCTAssertTrue($0.localizedDescription.contains("lacks files the workflow needs: other_te.safetensors"), $0.localizedDescription)
        }
        XCTAssertThrowsError(try ComfyEditor.convert(Self.editorWorkflow(), objectInfo: Self.objectInfo, kind: .video, model: nil, fast: false)) {
            XCTAssertTrue($0.localizedDescription.contains("saves no video"), $0.localizedDescription)
        }
        XCTAssertThrowsError(try ComfyEditor.convert(["prompt": [:]], objectInfo: Self.objectInfo, kind: .image, model: nil, fast: false))
    }

    func testWidgetValuesFollowTheServersInputOrder() {
        let save = Self.objectInfo["SaveMovie"] as! [String: Any]
        // A dynamic choice with one widget of its own takes the next value; with several, their defaults.
        XCTAssertEqual(
            ComfyEditor.widgets(["clip", "auto", "auto"], spec: save) as NSDictionary,
            ["filename_prefix": "clip", "format": "auto", "format.codec": "auto"])
        XCTAssertEqual(
            ComfyEditor.widgets(["clip", "png", "8-bit", "sRGB"], spec: save) as NSDictionary,
            ["filename_prefix": "clip", "format": "png", "format.depth": "8-bit", "format.space": "sRGB"])
        let load = Self.objectInfo["LoadImage"] as! [String: Any]
        XCTAssertEqual(ComfyEditor.widgets(["pic.png", "image"], spec: load) as NSDictionary, ["image": "pic.png"])
        XCTAssertEqual(Delegates.modelStem("Tiny-Model_int8_convrot.safetensors"), "tiny_model")
        XCTAssertEqual(Delegates.modelStem("tiny_model_q4_k_m.gguf"), "tiny_model")
        XCTAssertNotEqual(Delegates.modelStem("tiny-model-base-fp8.safetensors"), Delegates.modelStem("tiny_model_bf16.safetensors"))
    }

    // MARK: The model list and importing from the server

    private func setup() throws -> (Sandbox, Delegates, FakeRunner) {
        let box = try Sandbox()
        let curl = try box.fakeExecutable("tools/curl")
        try box.mkdir(".spillover")
        var env = box.env
        env.processEnv = ["PATH": curl.deletingLastPathComponent().path, "SPILLOVER_MEDIA_POLL": "0.01"]
        let runner = FakeRunner()
        let d = Delegates(env: env, runner: runner)
        try d.addProvider(name: "comfy", kind: .comfyui, baseURL: comfyURL)
        return (box, d, runner)
    }

    private func serve(_ runner: FakeRunner, index: [[String: Any]], files: [String: Any]) {
        let json = { (v: Any) in String(decoding: try! JSONSerialization.data(withJSONObject: v), as: UTF8.self) }
        let audio: [String: Any] = ["nodes": [["id": 1, "type": "CheckpointLoaderSimple", "widgets_values": ["tune_model.safetensors"]]]]
        // One fixed body, as a server's static file is (key order would vary between encodings).
        let indexBody = json(index)
        runner.handler = { _, args in
            if args.contains("--parallel") {
                // The library, several at a time: each --url goes to the -o before it.
                var i = 0
                while i < args.count - 3 {
                    if args[i] == "-o", args[i + 2] == "--url" {
                        let name = (URL(string: args[i + 3])!.lastPathComponent as NSString).deletingPathExtension
                        let body = name == "image_tiny_edit" ? json(Self.editorWorkflow()) : name == "audio_tune" ? json(audio) : nil
                        if let body { try? Data(body.utf8).write(to: URL(fileURLWithPath: args[i + 1])) }
                    }
                    i += 1
                }
                return CommandResult(status: 0)
            }
            let url = args.first { $0.hasPrefix("http") } ?? ""
            let path = String(url.dropFirst(self.comfyURL.count))
            let body: Any?
            switch path {
            case "/api/models/diffusion_models": body = files["diffusion_models"]
            case "/api/models/checkpoints": body = files["checkpoints"]
            case "/templates/index.json": return CommandResult(status: 0, stdout: indexBody + "\n200")
            case "/templates/image_tiny_edit.json": body = Self.editorWorkflow()
            case "/object_info": body = Self.objectInfo
            default: body = nil
            }
            guard let body else { return MediaTests.reply(404, [:]) }
            return MediaTests.reply(200, body)
        }
    }

    func testModelListShowsWhatEachFileIsForAndImportMakesItUsable() throws {
        let (box, d, runner) = try setup()
        defer { withExtendedLifetime(box) {} }
        let index: [[String: Any]] = [
            ["type": "image", "templates": [["name": "image_tiny_edit"], ["name": "../escape"]]],
            ["type": "audio", "templates": [["name": "audio_tune"]]],
        ]
        serve(runner, index: index, files: [
            "diffusion_models": ["tiny_model_bf16.safetensors", "lonely.safetensors", "../bad.safetensors"],
            "checkpoints": ["tune_model.safetensors"],
        ])
        var rows = Dictionary(uniqueKeysWithValues: d.refreshComfyModels().map { ($0.file, $0) })
        XCTAssertEqual(Set(rows.keys), ["tiny_model_bf16.safetensors", "lonely.safetensors", "tune_model.safetensors"])
        XCTAssertEqual(rows["tiny_model_bf16.safetensors"]?.status, .importable)
        XCTAssertEqual(rows["tiny_model_bf16.safetensors"]?.kind, .image)
        XCTAssertEqual(rows["tiny_model_bf16.safetensors"]?.official, ["image_tiny_edit"])
        XCTAssertEqual(rows["tune_model.safetensors"]?.status, .unused)
        XCTAssertEqual(rows["tune_model.safetensors"]?.family, "audio")
        XCTAssertEqual(rows["tune_model.safetensors"]?.folder, "checkpoints")
        XCTAssertEqual(rows["lonely.safetensors"]?.status, Delegates.ComfyModel.Status.none)
        XCTAssertFalse(runner.calls.contains { $0.args.contains { $0.contains("escape") } }, "unsafe names are not fetched")

        // Audio is not for delegates; the image workflow is.
        XCTAssertThrowsError(try d.importOfficialWorkflow(server: "comfy", template: "audio_tune")) {
            XCTAssertTrue($0.localizedDescription.contains("audio workflow"), $0.localizedDescription)
        }
        XCTAssertThrowsError(try d.importOfficialWorkflow(server: "comfy", template: "../x"))
        let r = try d.importOfficialWorkflow(server: "comfy", template: "image_tiny_edit")
        XCTAssertEqual(r.template.ref, "comfy/image-tiny-edit")
        XCTAssertEqual(r.template.kind, .image)
        XCTAssertEqual(r.model, "tiny_model_bf16.safetensors")
        let saved = try XCTUnwrap(d.template("image-tiny-edit"))
        XCTAssertEqual((saved["source"] as? [String: Any])?["template"] as? String, "image_tiny_edit")
        XCTAssertEqual((saved["defaults"] as? [String: Any])?["negative"] as? String, "blurry")
        // Importing never lets a model run: the person allows it.
        XCTAssertTrue(r.notes.contains { $0.contains("not allowed yet") }, "\(r.notes)")
        XCTAssertFalse(d.state().media.offered.contains { $0.ref == "comfy/image-tiny-edit" })
        try d.setAllowed("comfy", allow: ["tiny_model_bf16.safetensors"])

        // The same index again: the library is not read twice.
        rows = Dictionary(uniqueKeysWithValues: d.refreshComfyModels("comfy").map { ($0.file, $0) })
        XCTAssertEqual(runner.calls.filter { $0.args.contains("--parallel") }.count, 1)
        XCTAssertEqual(rows["tiny_model_bf16.safetensors"]?.status, .usable)
        XCTAssertEqual(rows["tiny_model_bf16.safetensors"]?.templates, ["image-tiny-edit"])
        XCTAssertEqual(rows["tiny_model_bf16.safetensors"]?.allowed, true)
        XCTAssertEqual(rows["lonely.safetensors"]?.allowed, false)
        let state = d.state().media
        XCTAssertEqual(state.comfyModels.first { $0.file == "tiny_model_bf16.safetensors" }?.status, .usable)
        XCTAssertEqual(state.imageInput["comfy/image-tiny-edit"], .needs)
        XCTAssertTrue(state.offered.contains { $0.ref == "comfy/image-tiny-edit" && $0.input == .needs })
    }

    // MARK: The models a person allows

    func testOnlyAllowedModelsArePickedCheckedOrRun() throws {
        let (box, d, runner) = try setup()
        defer { withExtendedLifetime(box) {} }
        func template(_ name: String, _ file: String) throws {
            let graph: [String: Any] = [
                "1": ["class_type": "UNETLoader", "inputs": ["unet_name": file]], "2": ["class_type": "Text", "inputs": ["text": "{{prompt}}"]],
            ]
            let url = box.home.appendingPathComponent("\(name).json")
            try JSONSerialization.data(withJSONObject: ["workflow": graph]).write(to: url)
            try d.importWorkflow(from: url, name: name, kind: .image, server: "comfy")
        }
        try template("fast", "fast_model.safetensors")
        try template("slow", "slow_model.safetensors")
        // A new server runs nothing until its models are allowed.
        XCTAssertThrowsError(try d.setMedia(.image, ["comfy/fast"])) {
            XCTAssertTrue($0.localizedDescription.contains("media allow comfy fast_model.safetensors"), $0.localizedDescription)
        }
        try d.setAllowed("comfy", allow: ["fast_model.safetensors", "slow_model.safetensors"])
        try d.setMedia(.image, ["comfy/slow", "comfy/fast"])
        try d.setAllowed("comfy", disallow: ["slow_model.safetensors"])
        XCTAssertEqual(d.config().providers.first { $0.name == "comfy" }?.allowed, ["fast_model.safetensors"])

        // Still in the list, but never picked, offered, checked, named for Claude or run.
        XCTAssertEqual(d.mediaCandidates(.image), ["comfy/fast"])
        let s = d.state().media
        XCTAssertEqual(s.currentImage, "comfy/fast")
        XCTAssertEqual(s.offered.map(\.ref), ["comfy/fast"])
        runner.handler = { _, _ in MediaTests.reply(200, [:]) }
        XCTAssertEqual(Array(d.checkMedia().keys), ["comfy/fast"])
        XCTAssertFalse(runner.calls.contains { $0.args.contains { $0.contains("slow") } })
        XCTAssertTrue(d.instructionsText().contains("Images use comfy/fast."), d.instructionsText())
        XCTAssertFalse(d.instructionsText().contains("comfy/slow"))
        var req = Delegates.MediaRequest(kind: .image, prompt: "x", directory: box.home.path)
        req.model = "comfy/slow"
        let before = runner.calls.count
        XCTAssertThrowsError(try d.generate(req)) { XCTAssertTrue($0.localizedDescription.contains("does not let delegates use")) }
        XCTAssertEqual(runner.calls.count, before, "nothing is sent for a model that is not allowed")

        // A setup from before allowed lists runs the models its templates already use; importing
        // another template then writes that list down instead of widening it.
        try d.change { $0.providers[$0.providers.firstIndex { $0.name == "comfy" }!].allowed = nil }
        XCTAssertEqual(d.allowedFiles(d.config().providers.first { $0.name == "comfy" }!), ["fast_model.safetensors", "slow_model.safetensors"])
        try template("new", "new_model.safetensors")
        XCTAssertEqual(d.config().providers.first { $0.name == "comfy" }?.allowed, ["fast_model.safetensors", "slow_model.safetensors"])
        XCTAssertEqual(d.mediaCandidates(.image), ["comfy/slow", "comfy/fast"])
        XCTAssertTrue(d.providers().first { $0.name == "comfy" }!.allowed.contains("slow_model.safetensors"))
    }

    func testOwnServersMayUsePlainHttpOnLocalNetworksOnly() throws {
        let (box, d, _) = try setup()
        defer { withExtendedLifetime(box) {} }
        try d.addProvider(name: "swap", kind: .openai, baseURL: "http://gpu-box.tailnet.ts.net:9090/v1", models: ["vl-small"])
        XCTAssertNil(d.config().providers.first { $0.name == "swap" }?.allowed)
        XCTAssertThrowsError(try d.addProvider(name: "far", kind: .openai, baseURL: "http://models.example.com/v1", models: ["x"]))
    }

    // MARK: Which model takes an input image

    func testAnInputImageGoesToTheFirstModelThatTakesOne() throws {
        let (box, d, runner) = try setup()
        defer { withExtendedLifetime(box) {} }
        let studio = "https://studio.example/compatible-mode/v1"
        try d.addProvider(name: "studio", kind: .openai, baseURL: studio, models: ["chat-a"])
        try d.setKey("studio", key: "pk-test-0123456789")
        func template(_ name: String, image: Bool) throws {
            var graph: [String: Any] = [
                "1": ["class_type": "Text", "inputs": ["text": "{{prompt}}"]],
                "3": ["class_type": "UNETLoader", "inputs": ["unet_name": "\(name).safetensors"]],
            ]
            if image { graph["2"] = ["class_type": "LoadImage", "inputs": ["image": "{{image}}"]] }
            let url = box.home.appendingPathComponent("\(name).json")
            try JSONSerialization.data(withJSONObject: ["workflow": graph]).write(to: url)
            try d.importWorkflow(from: url, name: name, kind: .image, server: "comfy")
        }
        try template("draw", image: false)
        try template("edit", image: true)
        try d.setAllowed("comfy", allow: ["draw.safetensors", "edit.safetensors"])
        try d.setMedia(.image, ["comfy/draw", "studio/img-a", "comfy/edit"])
        XCTAssertEqual(d.mediaCandidates(.image, withImage: true), ["studio/img-a", "comfy/edit"])
        XCTAssertEqual(d.mediaCandidates(.image, withImage: false), ["comfy/draw", "studio/img-a"])

        // The block says which models edit: templates made for it, and Model Studio models a run showed.
        var block = Delegates.instructions(for: d.config(), imageInput: d.mediaImageInput())
        XCTAssertTrue(block.contains("Images use comfy/draw, then studio/img-a."), block)
        XCTAssertTrue(block.contains("Edits (--image IN) use comfy/edit."), block)

        // Model Studio refuses this input image (400): the edit moves on to the template.
        let work = try box.mkdir("work")
        _ = try box.write("work/in.png", "PNG")
        var refused = true
        runner.handler = { _, args in
            let url = args.first { $0.hasPrefix("http") } ?? ""
            if url.hasSuffix("/multimodal-generation/generation") {
                if refused { return MediaTests.reply(400, ["code": "InvalidParameter", "message": "image not supported"]) }
                return MediaTests.reply(200, ["output": ["choices": [["message": ["content": [["image": "https://cdn.example/out.png"]]]]]]])
            }
            if url == self.comfyURL + "/upload/image" { return MediaTests.reply(200, ["name": "up.png"]) }
            if url == self.comfyURL + "/prompt" { return MediaTests.reply(200, ["prompt_id": "p"]) }
            if url == self.comfyURL + "/history/p" {
                return MediaTests.reply(200, ["p": ["status": ["completed": true], "outputs": ["9": ["images": [["filename": "o.png", "type": "output"]]]]]])
            }
            if args.contains("-o") { return MediaTests.saved(MediaTests.parse(args)) }
            return MediaTests.reply(404, [:])
        }
        var req = Delegates.MediaRequest(kind: .image, prompt: "make it green", directory: work.path)
        req.image = "in.png"
        var r = try d.generate(req)
        XCTAssertEqual(r.model, "comfy/edit")
        XCTAssertEqual(r.skipped.map(\.model), ["studio/img-a"])
        XCTAssertNotEqual(d.loadMediaHealth()["studio/img-a"]?.ok, false, "a refused input is not the model failing")

        // Once a run with an image works, the model is known to edit.
        refused = false
        r = try d.generate(req)
        XCTAssertEqual(r.model, "studio/img-a")
        XCTAssertEqual(d.mediaImageInput()["studio/img-a"], .takes)
        block = Delegates.instructions(for: d.config(), imageInput: d.mediaImageInput())
        XCTAssertTrue(block.contains("Edits (--image IN) use studio/img-a, then comfy/edit."), block)

        // Without an input image, the edit template is not tried.
        try d.setMedia(.image, ["comfy/edit"])
        XCTAssertThrowsError(try d.generate(Delegates.MediaRequest(kind: .image, prompt: "x", directory: work.path))) {
            XCTAssertTrue($0.localizedDescription.contains("needs an input image"), $0.localizedDescription)
        }
    }

    func testAKeyIsOnlySentOverPlainHttpOnThisMachineOrATailnet() {
        XCTAssertTrue(Delegates.isKeySafeAddress("https://api.example.com/v1"))
        XCTAssertTrue(Delegates.isKeySafeAddress("http://127.0.0.1:9090/v1"))
        XCTAssertTrue(Delegates.isKeySafeAddress("http://box.example.ts.net:9090/v1"))
        XCTAssertFalse(Delegates.isKeySafeAddress("http://100.70.1.2:9090/v1"), "carriers use 100.64/10 too")
        XCTAssertFalse(Delegates.isKeySafeAddress("http://192.168.1.20:9090/v1"), "a plain LAN would carry the key unencrypted")
        XCTAssertFalse(Delegates.isKeySafeAddress("http://10.0.0.5:9090/v1"))
        XCTAssertFalse(Delegates.isKeySafeAddress("http://box.lan:9090/v1"))
        XCTAssertFalse(Delegates.isKeySafeAddress("http://.ts.net/v1"))
    }

    func testAnAllowCheckFailsClosedWhenItCantTellTheModel() {
        let plain: [String: Any] = ["1": ["class_type": "UNETLoader", "inputs": ["unet_name": "a.safetensors"]]]
        XCTAssertEqual(Delegates.mainFilesIfPlain(in: plain), ["a.safetensors"])
        let linked: [String: Any] = [
            "1": ["class_type": "UNETLoader", "inputs": ["unet_name": ["2", 0]]],
            "3": ["class_type": "CheckpointLoaderSimple", "inputs": ["ckpt_name": "b.safetensors"]],
        ]
        XCTAssertNil(Delegates.mainFilesIfPlain(in: linked), "a model chosen by a link can't be checked")
        XCTAssertEqual(Delegates.mainFilesIfPlain(in: [String: Any]()), [], "no model named: the caller refuses it")
    }
}
