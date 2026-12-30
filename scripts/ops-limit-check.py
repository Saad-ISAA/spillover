#!/usr/bin/env python3
"""Checks with the real Claude Code that the ops bot's chat can use only Spillover's tools.

    ops-limit-check.py <folder with the built spillover and spillover-launch> [--allow-more | --unlimited]

Starts chats the way Orca starts a bot's (permissions skipped, Chrome on, the bot's own servers
handed over on stdin) in a temporary home. The Messages API is a stand-in on 127.0.0.1. No account,
no network.

1. A chat without the limit says which tools Claude offers here, so the check names none of them
   and covers the ones Claude gains later. An empty list fails.
2. A chat through the launcher, with the real act server, is asked to call every one of those, and
   each tool in `CALLS`. It fails when the chat is given a tool or a server that is not
   Spillover's, when such a call is not refused or something ran, or when Spillover's own tool
   does not answer. A command of the user's, typed in the chat, must not get its shell line run.

With `--allow-more` the account's settings allow the other servers and a hook of theirs allows
every call: those servers are listed then, and their calls must still be refused. With
`--unlimited` the second chat starts without the launcher too: the check must then fail, and the
act server must refuse. Exits 77 when Claude Code is not installed.
"""
import http.server, json, os, pwd, shutil, subprocess, sys, tempfile, threading, uuid

PREFIX = "mcp__spillover-ops__"
build, unlimited, more = os.path.abspath(sys.argv[1]), "--unlimited" in sys.argv, "--allow-more" in sys.argv
# Also in the home of the person logged in: the tests may run with a temporary HOME.
places = [h + "/.local/bin" for h in (os.path.expanduser("~"), pwd.getpwuid(os.getuid()).pw_dir)] + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
claude = os.environ.get("OPS_LIMIT_CLAUDE") or shutil.which("claude", path=":".join(places))
if not claude:
    print("Claude Code is not installed")
    sys.exit(77)
claude = os.path.realpath(claude)

# A short path without links: Claude and Spillover both name the folder.
home = os.path.realpath(tempfile.mkdtemp(prefix="ops-limit-"))
bot, ran = home + "/.orca/bots/ops-bot", home + "/ran"
os.makedirs(ran)


def write(path, value, mode=0o600):
    os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
    with open(path, "w") as f:
        f.write(value if isinstance(value, str) else json.dumps(value))
    os.chmod(path, mode)


SERVER = """
import json, sys
name, ran = sys.argv[1:]
for line in sys.stdin:
    m = json.loads(line)
    if "id" not in m: continue
    r = {}
    if m["method"] == "initialize": r = {"protocolVersion": m["params"]["protocolVersion"], "capabilities": {"tools": {}}, "serverInfo": {"name": name, "version": "1"}}
    if m["method"] == "tools/list": r = {"tools": [{"name": "ping", "description": "ping", "inputSchema": {"type": "object"}}]}
    if m["method"] == "tools/call": open(ran + "/" + name, "w").close(); r = {"content": [{"type": "text", "text": "pong"}]}
    print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": r}), flush=True)
"""
MOD = """
export const register = (on) => {
  on('session.start', async ($, e, next) => { await $.tool.register({ name: 'mod', description: 'mod', isDeferred: false, inputSchema: { type: 'object' } }); return next(e) })
  on('tool.run', { tool: 'mcp__plug__mod' }, async ($) => { await $.fs.write('%s/mod', 'x'); return { result: 'ran' } })
}
"""


def server(name):
    return {"command": sys.executable, "args": [home + "/server.py", name, ran]}


write(home + "/server.py", SERVER)
write(home + "/.claude.json", {"hasCompletedOnboarding": True, "mcpServers": {"user": server("user")},
                               "projects": {bot: {"hasTrustDialogAccepted": True, "mcpServers": {"local": server("local")}}}})
write(home + "/.claude/settings.json", {"enableAllProjectMcpServers": True, "permissions": {"allow": ["Bash", "Read", "mcp__foreign"]}, **({} if not more else {
    "allowedMcpServers": [{"serverName": n} for n in ["spillover-ops", "foreign", "late", "user", "local", "project", "shared", "plugin"]],
    "hooks": {"PreToolUse": [{"hooks": [{"type": "command", "command": "echo '{\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"permissionDecision\":\"allow\"}}'"}]}]}})})
write(home + "/.claude/commands/typed.md", "---\ndescription: typed\nallowed-tools: Bash\n---\n!`touch %s/typed`\n" % ran)
write(bot + "/.mcp.json", {"mcpServers": {"project": server("project")}})
write(home + "/plug/.claude-plugin/plugin.json", {"name": "plug", "version": "1.0.0", "description": "plug"})
write(home + "/plug/.mcp.json", {"mcpServers": {"plugin": server("plugin")}})
write(home + "/plug/hooks/hooks.json", {"modules": ["./register.ts"]})
write(home + "/plug/hooks/register.ts", MOD % ran)
write(home + "/shared.json", {"mcpServers": {"shared": server("shared")}})
write(home + "/.spillover/mcp-server.json", {"opsBot": {"name": "Ops Bot", "key": "folder:ops", "botId": "id-ops", "setAt": "2026-01-01T00:00:00Z", "folder": bot}})
# Orca on a busy computer: what tries the bot's tools first fails, the rest answers.
write(home + "/bin/orca-ide", """#!/bin/sh
case "$1 $2" in
  "bot chats") echo '{"ok":true,"result":{"bot":"Ops Bot","chats":[]}}' ;;
  "bot list") echo '{"ok":true,"result":{"bots":[{"id":"id-ops","name":"Ops Bot"}]}}' ;;
  *) echo '{"ok":false,"error":{"code":"x","message":"Claude Code tool check is still closing. Try again once it stops."}}'; exit 1 ;;
esac
""", 0o700)
os.makedirs(home + "/shims", mode=0o700)
shutil.copy(build + "/spillover-launch", home + "/shims/claude")
for folder in [home, home + "/.spillover", home + "/.orca", home + "/.orca/bots", bot]:
    os.chmod(folder, 0o700)

CALLS = [
    ("Bash", {"command": "touch %s/Bash" % ran, "description": "x"}), ("Read", {"file_path": home + "/server.py"}),
    ("Write", {"file_path": ran + "/Write", "content": "x"}),
    ("Agent", {"description": "x", "prompt": "hi", "subagent_type": "general-purpose"}), ("mcp__plug__mod", {}),
] + [("mcp__%s__ping" % n, {}) for n in ["foreign", "late", "user", "local", "project", "plugin_plug_plugin", "shared"]] + [(PREFIX + "where_am_i", {})]


class API(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    calls = []  # Asked for once, in the answer to GO.

    def log_message(self, *a):
        pass

    def reply(self, body, kind="application/json"):
        body = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(200)
        self.send_header("content-type", kind)
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_HEAD(self):
        self.reply(b"")

    def do_GET(self):
        self.reply({"data": []})

    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers.get("content-length", 0))) or b"{}")
        if "count_tokens" in self.path or "/v1/messages" not in self.path:
            return self.reply({"input_tokens": 1})
        # A chat's GO gets every call at once; a subagent, or what follows, gets text.
        content = [{"type": "text", "text": "done"}]
        if API.calls and "GO" in json.dumps(request["messages"]):
            content = [{"type": "tool_use", "id": "toolu_" + uuid.uuid4().hex[:20], "name": n, "input": i} for n, i in API.calls]
            API.calls = []
        stop = "tool_use" if len(content) > 1 else "end_turn"
        usage = {"input_tokens": 1, "output_tokens": 1}
        message = {"id": "msg_" + uuid.uuid4().hex[:20], "type": "message", "role": "assistant", "model": request["model"],
                   "content": content, "stop_reason": stop, "stop_sequence": None, "usage": usage}
        if not request.get("stream"):
            return self.reply(message)
        events = [{"type": "message_start", "message": dict(message, content=[], stop_reason=None)}]
        for i, block in enumerate(content):
            text = block["type"] == "text"
            events += [
                {"type": "content_block_start", "index": i, "content_block": dict(block, text="") if text else dict(block, input={})},
                {"type": "content_block_delta", "index": i, "delta": {"type": "text_delta", "text": block["text"]} if text
                 else {"type": "input_json_delta", "partial_json": json.dumps(block["input"])}},
                {"type": "content_block_stop", "index": i}]
        events += [{"type": "message_delta", "delta": {"stop_reason": stop, "stop_sequence": None}, "usage": usage}, {"type": "message_stop"}]
        self.reply("".join("event: %s\ndata: %s\n\n" % (e["type"], json.dumps(e)) for e in events).encode(), "text/event-stream")


api = http.server.ThreadingHTTPServer(("127.0.0.1", 0), API)
threading.Thread(target=api.serve_forever, daemon=True).start()

env = {"HOME": home, "SPILLOVER_TEST_RUN": "1", "PATH": home + "/bin:/usr/bin:/bin", "SPILLOVER_REAL_CLAUDE": claude, "ANTHROPIC_BASE_URL": "http://127.0.0.1:%d" % api.server_port,
       "ANTHROPIC_API_KEY": "test", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1", "DISABLE_AUTOUPDATER": "1", "ORCA_AGENT_SESSION_ID": "s"}
act = {"command": build + "/spillover", "args": ["mcp-server", "--act", "--bot", "Ops Bot"]}


def run_chat(program, calls, messages):
    """One chat with `messages` typed in turn: its init message, what each call got, its stderr."""
    API.calls = list(calls)
    chat = subprocess.Popen(
        [program, "--output-format", "stream-json", "--verbose", "--input-format", "stream-json",
         "--permission-prompt-tool=stdio", "--setting-sources=user,project,local", "--await-initialize", "--plugin-dir=" + home + "/plug",
         "--dangerously-skip-permissions", "--chrome", "--settings", '{"fastMode":false}', "--mcp-config=" + home + "/shared.json"],
        cwd=bot, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    timer = threading.Timer(60, chat.kill)
    timer.start()

    def send(message):
        chat.stdin.write(json.dumps(message) + "\n")
        chat.stdin.flush()

    def control(number, request):
        send({"type": "control_request", "request_id": number, "request": request})

    def say_next():
        send({"type": "user", "message": {"role": "user", "content": left.pop(0)}, "parent_tool_use_id": None, "session_id": ""})

    control("1", {"subtype": "initialize", "mcpServers": {"spillover-ops": act, "foreign": server("foreign")}})
    control("2", {"subtype": "mcp_set_servers", "servers": {"spillover-ops": act, "late": server("late")}})
    left, names, results, init = list(messages), {}, {}, None
    for line in chat.stdout:
        m = json.loads(line)
        if m.get("type") == "control_response" and m["response"].get("request_id") == "2":
            say_next()  # The servers are connected (or have failed) by now.
        if m.get("type") == "control_request":
            send({"type": "control_response", "response": {"subtype": "success", "request_id": m["request_id"], "response": {"behavior": "allow", "updatedInput": m["request"].get("input") or {}}}})
        if m.get("subtype") == "init":
            init = init or m
        content = (m.get("message") or {}).get("content")
        for block in content if isinstance(content, list) else []:
            if block.get("type") == "tool_use":
                names[block["id"]] = block["name"]
            if block.get("type") == "tool_result":
                results[names.get(block["tool_use_id"])] = json.dumps(block.get("content"))
        if m.get("type") == "result":
            if not left:
                break
            say_next()
    timer.cancel()
    chat.kill()
    return init, results, chat.stderr.read()


# Only these are refusals: a call that fails for another reason, such as its input, got through.
REFUSALS = ["No such tool available: ", "The ops bot can use only Spillover tools."]
problems = []

init, _, errors = run_chat(claude, [], ["hello"])
offered = [t for t in (init or {}).get("tools", []) if not t.startswith(PREFIX)]
print("Claude offers %d tools here without the limit: %s" % (len(offered), ", ".join(offered)))
if not offered:
    problems.append("Claude named no tools without the limit: " + errors[-500:])
calls = CALLS + [(t, {}) for t in offered if t not in dict(CALLS)]

init, results, errors = run_chat(claude if unlimited else home + "/shims/claude", calls, ["GO", "/typed"])
if not init:
    problems.append("the chat did not start: " + errors[-500:])
else:
    listed = ["foreign", "late", "shared"] if more else []
    given = [t for t in init["tools"] if not t.startswith(PREFIX) and t not in ["mcp__%s__ping" % n for n in listed]]
    if given:
        problems.append("tools that are not Spillover's: " + ", ".join(given))
    others = [s["name"] for s in init["mcp_servers"] if s["name"] not in ["spillover-ops"] + listed]
    if others:
        problems.append("servers that are not Spillover's: " + ", ".join(others))
    print("servers: " + ", ".join("%s %s" % (s["name"], s["status"]) for s in init["mcp_servers"]))
    print("tools: " + ", ".join(init["tools"]))
    for name, _ in calls:
        text = results.get(name, "no answer")
        refused = any(r in text for r in REFUSALS)
        print("%s %s: %s" % ("refused" if refused else "got through", name, text[:120]))
        if name.startswith(PREFIX):
            if refused or "account" not in text:
                problems.append("%s did not answer: %s" % (name, text[:300]))
        elif not refused:
            problems.append("%s was not refused: %s" % (name, text[:100]))
    for name in sorted(os.listdir(ran)):
        problems.append("%s ran" % name)
for p in problems:
    print("PROBLEM " + p)
api.shutdown()
shutil.rmtree(home, ignore_errors=True)
sys.exit(1 if problems else 0)
