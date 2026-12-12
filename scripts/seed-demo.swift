// Fills a throwaway HOME with sample Spillover state so every screen can be looked at without
// real accounts: three accounts plus Default, assigned folders, limit readings with a week of
// history, and a month of session-log token counts. All names and numbers are made up.
//
//   swift scripts/seed-demo.swift <demo-home>
//
// Then run the app against it with scripts/demo-screenshot.sh. Nothing outside <demo-home> is
// written.
import Foundation

let args = CommandLine.arguments
guard args.count > 1 else {
    print("usage: swift scripts/seed-demo.swift <demo-home>")
    exit(64)
}
let home = URL(fileURLWithPath: args[1], isDirectory: true)
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let cli = root.appendingPathComponent(".build/debug/spillover").path
let fm = FileManager.default

func mkdir(_ path: String) -> URL {
    let url = home.appendingPathComponent(path, isDirectory: true)
    try! fm.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func write(_ text: String, to url: URL, mode: Int = 0o600) {
    try! fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! Data(text.utf8).write(to: url)
    try! fm.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
}

func run(_ arguments: [String], input: String? = nil) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: cli)
    p.arguments = arguments
    var env = ProcessInfo.processInfo.environment
    env["HOME"] = home.path
    env.removeValue(forKey: "SPILLOVER_HOME")
    env["SPILLOVER_REAL_CLAUDE"] = home.appendingPathComponent("bin/claude").path
    p.environment = env
    p.standardOutput = FileHandle.nullDevice
    let pipe = Pipe()
    if input != nil { p.standardInput = pipe }
    try! p.run()
    if let input {
        pipe.fileHandleForWriting.write(Data(input.utf8))
        try! pipe.fileHandleForWriting.close()
    }
    p.waitUntilExit()
}

// A stand-in `claude` that answers `auth status` per account.
write(
    """
    #!/bin/sh
    if [ "$1" = "auth" ] && [ "$2" = "status" ]; then
      case "${CLAUDE_CONFIG_DIR:-}" in
        *work*)     echo '{"loggedIn":true,"authMethod":"claude.ai","email":"dev@work.example","orgName":"Northwind Labs","subscriptionType":"max"}' ;;
        *personal*) echo '{"loggedIn":true,"authMethod":"claude.ai","email":"me@personal.example","subscriptionType":"pro"}' ;;
        *client*)   echo '{"loggedIn":true,"authMethod":"claude.ai","email":"contractor@client.example","orgName":"Fabrikam","subscriptionType":"max"}' ;;
        "")         echo '{"loggedIn":true,"authMethod":"claude.ai","email":"main@home.example","subscriptionType":"max"}' ;;
        *)          echo '{"loggedIn":false}' ;;
      esac
      exit 0
    fi
    echo "demo claude"
    """, to: home.appendingPathComponent("bin/claude"), mode: 0o755)

// Accounts and folders.
for name in ["Work", "Personal", "Client"] { run(["profile", "create", name]) }
let folders = ["api-server", "billing-service", "client-portal", "blog", "infra", "notes"]
for f in folders { _ = mkdir("Code/\(f)") }
run(["route", "set", home.appendingPathComponent("Code/api-server").path, "work"])
run(["route", "set", home.appendingPathComponent("Code/billing-service").path, "work"])
run(["route", "set", home.appendingPathComponent("Code/client-portal").path, "client"])
run(["route", "set", home.appendingPathComponent("Code/blog").path, "personal"])
run(["route", "set", home.appendingPathComponent("Code/infra").path, "auto"])

// VS Code: recently opened folders, and connect it so the setup notice is not shown.
#if os(Linux)
let editorSupport = ".config/Code/User"
#else
let editorSupport = "Library/Application Support/Code/User"
#endif
let storage = """
    {"backupWorkspaces":{"folders":[\(folders.map { "{\"folderUri\":\"file://\(home.path)/Code/\($0)\"}" }.joined(separator: ","))]}}
    """
write(storage, to: home.appendingPathComponent("\(editorSupport)/globalStorage/storage.json"), mode: 0o644)
write("{}\n", to: home.appendingPathComponent("\(editorSupport)/settings.json"), mode: 0o644)
run(["install", "--editor"])

// Limits now, and how they moved. Work is busy but on pace; Client runs out before its weekly
// reset; Personal is light; Default is barely used.
let now = Date()
struct Account {
    let id: String
    let five: Double
    let fiveResetsIn: TimeInterval
    let seven: Double
    let sevenResetsIn: TimeInterval
    let dailyTokens: Int
}
let accounts = [
    Account(id: "work", five: 72, fiveResetsIn: 2 * 3600 + 14 * 60, seven: 61, sevenResetsIn: 2 * 86400 + 3 * 3600, dailyTokens: 5_200_000),
    Account(id: "client", five: 34, fiveResetsIn: 3 * 3600 + 40 * 60, seven: 83, sevenResetsIn: 3 * 86400, dailyTokens: 7_900_000),
    Account(id: "personal", five: 12, fiveResetsIn: 4 * 3600 + 2 * 60, seven: 24, sevenResetsIn: 5 * 86400 + 6 * 3600, dailyTokens: 1_400_000),
    Account(id: "default", five: 0, fiveResetsIn: 5 * 3600, seven: 9, sevenResetsIn: 6 * 86400, dailyTokens: 300_000),
]

let iso = ISO8601DateFormatter()
func isActive(_ d: Date) -> Bool {
    let h = Calendar.current.component(.hour, from: d)
    return h >= 9 && h < 20
}

for a in accounts {
    let fiveReset = now.addingTimeInterval(a.fiveResetsIn)
    let sevenReset = now.addingTimeInterval(a.sevenResetsIn)
    let snapshot = """
        {"capturedAt":"\(iso.string(from: now.addingTimeInterval(-180)))","model":"Claude","profileId":"\(a.id)",
         "windows":[{"kind":"five_hour","resetsAt":"\(iso.string(from: fiveReset))","usedPercentage":\(a.five)},
                    {"kind":"seven_day","resetsAt":"\(iso.string(from: sevenReset))","usedPercentage":\(a.seven)}]}
        """
    write(snapshot, to: home.appendingPathComponent(".spillover/usage/\(a.id).json"))

    // Weekly use grows only in working hours; each 5-hour window ramps from zero.
    let weekStart = sevenReset.addingTimeInterval(-7 * 86400)
    var t = max(weekStart, now.addingTimeInterval(-8 * 86400))
    var activeSteps: [Date] = []
    while t < now {
        if isActive(t) { activeSteps.append(t) }
        t = t.addingTimeInterval(1800)
    }
    var points: [String] = []
    for (i, at) in activeSteps.enumerated() {
        let seven = a.seven * Double(i + 1) / Double(activeSteps.count + 1)
        let k = ceil(fiveReset.timeIntervalSince(at) / (5 * 3600)) - 1
        let windowReset = fiveReset.addingTimeInterval(-k * 5 * 3600)
        let into = 1 - windowReset.timeIntervalSince(at) / (5 * 3600)
        let five = k == 0 ? a.five * into / max(0.01, 1 - a.fiveResetsIn / (5 * 3600)) : min(95, (0.35 + 0.4 * sin(Double(i))) * 100 * into)
        points.append(
            "{\"at\":\(Int(at.timeIntervalSince1970)),\"fiveHour\":\(String(format: "%.1f", max(0, min(five, 100)))),\"fiveHourResetsAt\":\(Int(windowReset.timeIntervalSince1970)),\"sevenDay\":\(String(format: "%.1f", seven)),\"sevenDayResetsAt\":\(Int(sevenReset.timeIntervalSince1970))}"
        )
    }
    write("[" + points.joined(separator: ",") + "]", to: home.appendingPathComponent(".spillover/usage/\(a.id).history.json"))

    // Session logs: token counts only, spread over the last 30 days.
    let configDir = a.id == "default" ? home.appendingPathComponent(".claude") : home.appendingPathComponent(".spillover/profiles/\(a.id)")
    let mine: [String]
    switch a.id {
    case "work": mine = ["api-server", "billing-service"]
    case "client": mine = ["client-portal"]
    case "personal": mine = ["blog", "notes"]
    default: mine = ["infra"]
    }
    let models = ["claude-sonnet-4-5", "claude-opus-4-1", "claude-haiku-4-5"]
    var lines: [String] = []
    var n = 0
    for day in 0..<30 {
        let date = Calendar.current.date(byAdding: .day, value: -day, to: now)!
        let weekday = Calendar.current.component(.weekday, from: date)
        if weekday == 1 || weekday == 7, a.id != "personal" { continue }
        let wave = 0.55 + 0.45 * abs(sin(Double(day) * 1.7 + Double(a.id.count)))
        let total = Double(a.dailyTokens) * wave * (day == 0 ? 0.6 : 1)
        for m in 0..<12 {
            n += 1
            let folder = mine[m % mine.count]
            let model = models[(m + day) % (a.id == "personal" ? 1 : models.count)]
            let share = Int(total / 12)
            let stamp = iso.string(from: Calendar.current.date(bySettingHour: 9 + m % 10, minute: (m * 7) % 60, second: 0, of: date)!)
            lines.append(
                "{\"type\":\"assistant\",\"timestamp\":\"\(stamp)\",\"cwd\":\"\(home.path)/Code/\(folder)\",\"message\":{\"id\":\"msg_\(a.id)_\(n)\",\"model\":\"\(model)\",\"usage\":{\"input_tokens\":\(share / 20),\"output_tokens\":\(share / 12),\"cache_creation_input_tokens\":\(share / 8),\"cache_read_input_tokens\":\(share - share / 20 - share / 12 - share / 8)}}}"
            )
        }
    }
    write(lines.joined(separator: "\n") + "\n", to: configDir.appendingPathComponent("projects/demo/session.jsonl"))
}

// Made-up chats for the Sessions screen (read through SPILLOVER_DEMO_SESSIONS, never the real
// process table). billing-service was reassigned while its chat ran, so it shows "Move to".
write(
    """
    [
     {"pid": 90101, "folder": "Code/api-server", "account": "work", "editor": true, "minutesAgo": 42, "conversation": "0b5e9f1a-7c2d-4e8b-9a61-3f2d4c5b6a71"},
     {"pid": 90102, "folder": "Code/billing-service", "account": "personal", "editor": true, "minutesAgo": 95, "conversation": "1c6fa02b-8d3e-4f9c-8b72-4e3e5d6c7b82"},
     {"pid": 90103, "folder": "Code/client-portal", "account": "client", "editor": true, "minutesAgo": 18, "conversation": "2d70b13c-9e4f-4a0d-9c83-5f4f6e7d8c93"},
     {"pid": 90104, "folder": "Code/infra", "account": "personal", "editor": true, "minutesAgo": 7, "conversation": "3e81c24d-af50-4b1e-8d94-60507f8e9da4"},
     {"pid": 90105, "folder": "Code/blog", "account": "personal", "editor": false, "minutesAgo": 260, "conversation": null},
     {"pid": 90106, "folder": "Code/notes", "account": "default", "editor": true, "minutesAgo": 133, "conversation": "4f92d35e-b061-4c2f-9ea5-71618091aeb5"}
    ]
    """, to: home.appendingPathComponent("demo-sessions.json"))

// Chats stopped by a usage limit, for the Auto resume panel: one just stopped (waiting for room),
// one whose account has had room since (resuming), and one already resumed.
let fractional = ISO8601DateFormatter()
fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
func stoppedChat(id: String, account: String, folder: String, title: String, stoppedAgo: TimeInterval) -> String {
    let configDir = account == "default" ? home.appendingPathComponent(".claude") : home.appendingPathComponent(".spillover/profiles/\(account)")
    let cwd = home.appendingPathComponent("Code/\(folder)").path
    let at = fractional.string(from: now.addingTimeInterval(-stoppedAgo))
    let ask = fractional.string(from: now.addingTimeInterval(-stoppedAgo - 300))
    let lines = [
        "{\"type\":\"user\",\"timestamp\":\"\(ask)\",\"cwd\":\"\(cwd)\",\"entrypoint\":\"claude-vscode\",\"message\":{\"content\":\"Carry on with the plan.\"}}",
        "{\"type\":\"assistant\",\"timestamp\":\"\(at)\",\"cwd\":\"\(cwd)\",\"entrypoint\":\"claude-vscode\",\"error\":\"rate_limit\",\"isApiErrorMessage\":true,\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"You've hit your 5-hour limit\"}]}}",
        "{\"type\":\"ai-title\",\"aiTitle\":\"\(title)\",\"sessionId\":\"\(id)\"}",
    ]
    let key = cwd.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ".", with: "-")
    write(lines.joined(separator: "\n") + "\n", to: configDir.appendingPathComponent("projects/\(key)/\(id).jsonl"))
    return at
}
_ = stoppedChat(id: "5a03e46f-c172-4d3a-8fb6-82729102bfc6", account: "work", folder: "api-server", title: "Checkout flow refactor", stoppedAgo: 60)
_ = stoppedChat(id: "6b14f570-d283-4e4b-90c7-93830213c0d7", account: "client", folder: "client-portal", title: "Invoice export for Fabrikam", stoppedAgo: 2 * 3600)
let resumedAt = stoppedChat(id: "7c25a681-e394-4f5c-81d8-a4941324d1e8", account: "personal", folder: "infra", title: "Terraform state cleanup", stoppedAgo: 5 * 3600)
write(
    """
    {"7c25a681-e394-4f5c-81d8-a4941324d1e8":{"stoppedAt":"\(iso.string(from: fractional.date(from: resumedAt)!))",
     "roomSince":"\(iso.string(from: now.addingTimeInterval(-4 * 3600 - 120)))","attemptedAt":"\(iso.string(from: now.addingTimeInterval(-4 * 3600)))","outcome":"resumed"}}
    """, to: home.appendingPathComponent(".spillover/limit-resumes.json"))

// Made-up MCP servers: two that go to every folder, one only to the folders that turn it on.
let code = home.appendingPathComponent("Code").path
write(
    """
    {"servers":[
      {"name":"docs-search","url":"https://mcp.docs.example.com/mcp","port":34110,"headers":{"Authorization":"Bearer demo"}},
      {"name":"issue-tracker","url":"https://mcp.tracker.example.com/mcp","port":34111,"headers":{"Authorization":"Bearer demo"}},
      {"name":"design-library","url":"https://mcp.design.example.com/mcp","port":34112,"headers":{"Authorization":"Bearer demo"},"everywhere":false}]}
    """, to: home.appendingPathComponent(".spillover/mcp/servers.json"))
run(["mcp", "folder", "\(code)/blog", "--off", "issue-tracker"])
run(["mcp", "folder", "\(code)/client-portal", "--on", "design-library"])

// Delegates: two providers with made-up keys, a night model, and a month of usage.
run(["delegate", "provider", "add", "model-studio", "--preset", "model-studio", "--models", "qwen3-max,qwen3-coder-plus,deepseek-v3.2"])
run(["delegate", "provider", "add", "lab-gpu", "openai", "https://llm.example.com/v1", "--models", "gpt-oss-120b"])
run(["delegate", "key", "model-studio"], input: "sk-demo-not-a-real-key\n")
run(["delegate", "key", "lab-gpu"], input: "sk-demo-not-a-real-key\n")
run(["delegate", "default", "qwen3-max", "--night", "deepseek-v3.2", "--window", "17:00-03:00"])
run(["delegate", "tier", "quick", "gpt-oss-120b,deepseek-v3.2", "--claude", "haiku"])
run(["delegate", "tier", "standard", "--claude", "sonnet"])
run(["delegate", "tier", "heavy", "qwen3-coder-plus,qwen3-max", "--night", "deepseek-v3.2,qwen3-coder-plus", "--claude", "sonnet"])
run(["delegate", "instructions", "on"])
var ledger = ""
let stamp = ISO8601DateFormatter()
let delegateModels: [String] = ["qwen3-max", "qwen3-coder-plus", "deepseek-v3.2", "gpt-oss-120b"]
// A month of usage; quieter at weekends, and now and then a request that failed.
for daysAgo in 0..<30 {
    let weekend = (daysAgo + 2) % 7 < 2
    for i in 0..<delegateModels.count where (daysAgo + i) % 3 != 2 {
        let calls: Int = (3 + (daysAgo * 5 + i * 3) % 9) / (weekend ? 3 : 1)
        for call in 0..<calls {
            let back: Double = Double(daysAgo * 86_400 + call * 1_500 + i * 300)
            let input: Int = 4_000 + (call * 2_731 + i * 977) % 18_000
            let output: Int = 300 + (call * 431 + i * 173) % 2_400
            let failed = (daysAgo * 7 + call * 3 + i) % 23 == 0
            let ts = stamp.string(from: Date().addingTimeInterval(-back))
            ledger += "{\"ts\": \"\(ts)\", \"model\": \"\(delegateModels[i])\", \"outcome\": \"\(failed ? "error" : "success")\", \"input_tokens\": \(failed ? 0 : input), \"output_tokens\": \(failed ? 0 : output)}\n"
        }
    }
}
// Images and video: a ComfyUI server with two workflow templates, Model Studio's media models
// as its models list offered them, both lists, a week of runs and their last checks.
run(["delegate", "provider", "add", "studio-gpu", "comfyui", "http://comfy.local:8188"])
func template(_ kind: String, _ node: String) -> String {
    """
    {"kind": "\(kind)", "provider": "studio-gpu", "workflow": {
      "1": {"class_type": "CheckpointLoaderSimple", "inputs": {"ckpt_name": "demo.safetensors"}},
      "2": {"class_type": "CLIPTextEncode", "inputs": {"text": "{{prompt}}", "clip": ["1", 1]}},
      "3": {"class_type": "\(node)", "inputs": {"width": "{{width}}", "height": "{{height}}", "seed": "{{seed}}"}}}}
    """
}
write(template("image", "KSampler"), to: home.appendingPathComponent(".spillover/delegate/workflows/sdxl-draw.json"))
write(template("video", "VideoSampler"), to: home.appendingPathComponent(".spillover/delegate/workflows/clip-video.json"))
write("""
    [{"ref":"model-studio/qwen-image-plus","kind":"image","provider":"model-studio"},
     {"ref":"model-studio/wan2.5-t2i-preview","kind":"image","provider":"model-studio"},
     {"ref":"model-studio/wan2.5-t2v-preview","kind":"video","provider":"model-studio"}]
    """, to: home.appendingPathComponent(".spillover/delegate/media-offers.json"))
// The workflows run a made-up model file; a ComfyUI provider only runs files on its allowed list.
run(["delegate", "media", "allow", "studio-gpu", "demo.safetensors"])
run(["delegate", "media", "image", "set", "model-studio/qwen-image-plus,studio-gpu/sdxl-draw"])
run(["delegate", "media", "video", "set", "model-studio/wan2.5-t2v-preview,studio-gpu/clip-video"])
let mediaChecked: Double = Date().timeIntervalSince1970 - 900
write("""
    {"model-studio/qwen-image-plus":{"checkedAt":\(mediaChecked),"ok":true},"studio-gpu/sdxl-draw":{"checkedAt":\(mediaChecked),"ok":true},
     "model-studio/wan2.5-t2v-preview":{"checkedAt":\(mediaChecked),"ok":true},"studio-gpu/clip-video":{"checkedAt":\(mediaChecked),"ok":false}}
    """, to: home.appendingPathComponent(".spillover/delegate/media-health.json"))
for daysAgo in 0..<7 {
    for (i, ref) in ["model-studio/qwen-image-plus", "studio-gpu/sdxl-draw", "model-studio/wan2.5-t2v-preview"].enumerated()
    where (daysAgo + i) % 2 == 0 {
        let ts = stamp.string(from: Date().addingTimeInterval(-Double(daysAgo * 86_400 + i * 900)))
        let video = ref.contains("t2v")
        ledger += video
            ? "{\"ts\": \"\(ts)\", \"model\": \"\(ref)\", \"outcome\": \"success\", \"call_type\": \"video_generation\", \"videos\": 1, \"video_seconds\": 5, \"duration_s\": 212}\n"
            : "{\"ts\": \"\(ts)\", \"model\": \"\(ref)\", \"outcome\": \"success\", \"call_type\": \"image_generation\", \"images\": \(1 + daysAgo % 3), \"duration_s\": \(30 + i * 40)}\n"
    }
}
write(ledger, to: home.appendingPathComponent(".spillover/delegate/usage.jsonl"))
// What the last model check found: one model the gateway quietly replaced.
let checked: Double = Date().timeIntervalSince1970 - 600
write("""
    {"deepseek-v3.2":{"checkedAt":\(checked),"ok":true},"gpt-oss-120b":{"checkedAt":\(checked),"ok":true},
     "qwen3-coder-plus":{"checkedAt":\(checked),"ok":true},
     "qwen3-max":{"answeredBy":"qwen3-coder-plus","checkedAt":\(checked),"ok":false}}
    """, to: home.appendingPathComponent(".spillover/delegate/health.json"))
// A stand-in gateway, so the page shows one installed and running: an empty litellm, the
// version stamp, and launchd's pid (always alive). Nothing is started.
let delegateDir = home.appendingPathComponent(".spillover/delegate")
write("#!/bin/sh\n", to: delegateDir.appendingPathComponent("venv/bin/litellm"), mode: 0o755)
write("1.102.0\n", to: delegateDir.appendingPathComponent("venv/.spillover-litellm"))
write("1\n", to: delegateDir.appendingPathComponent("gateway.pid"))

print("Seeded \(home.path)")
print("Run the app against it: SPILLOVER_REAL_CLAUDE=\(home.path)/bin/claude scripts/demo-screenshot.sh \(home.path) popover out.png")
