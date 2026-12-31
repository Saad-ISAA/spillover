#!/usr/bin/env python3
"""Checks with the real Claude Code that a folder's chats start without the tool servers it leaves out.

    left-out-servers-check.py <folder with the built spillover and spillover-launch>

Everything is in a temporary home: stand-in tool servers (from the user's setup, the project and an
installed plugin, and two of Spillover's MCP servers) that note when they start, hooks that note when they run, and a stand-in for the
Messages API on 127.0.0.1. No account, no network. Exits 77 when Claude Code is not installed.
"""
import hashlib, http.server, json, os, pwd, shutil, subprocess, sys, tempfile, threading

build = os.path.abspath(sys.argv[1])
# Also in the home of the person logged in: the tests may run with a temporary HOME.
places = [h + "/.local/bin" for h in (os.path.expanduser("~"), pwd.getpwuid(os.getuid()).pw_dir)] + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
claude = os.environ.get("LEFT_OUT_CLAUDE") or shutil.which("claude", path=":".join(places))
if not claude:
    print("Claude Code is not installed")
    sys.exit(77)
claude = os.path.realpath(claude)
home = os.path.realpath(tempfile.mkdtemp(prefix="left-out-"))
work, log = home + "/work", home + "/log"


def write(path, value, mode=0o600):
    os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
    with open(path, "w") as f:
        f.write(value if isinstance(value, str) else json.dumps(value))
    os.chmod(path, mode)


SERVER = """
import json, sys
open(sys.argv[2], "a").write("server " + sys.argv[1] + "\\n")
for line in sys.stdin:
    m = json.loads(line)
    if "id" not in m: continue
    r = {}
    if m["method"] == "initialize": r = {"protocolVersion": m["params"]["protocolVersion"], "capabilities": {"tools": {}}, "serverInfo": {"name": "x", "version": "1"}}
    if m["method"] == "tools/list": r = {"tools": []}
    print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": r}), flush=True)
"""


def server(name):
    return {"command": sys.executable, "args": ["-I", home + "/server.py", name, log]}


def hook(name):
    return {"SessionStart": [{"hooks": [{"type": "command", "command": "echo hook %s >> %s" % (name, log)}]}]}


class API(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def reply(self, body, kind="application/json"):
        self.send_response(200)
        self.send_header("content-type", kind)
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_HEAD(self):
        self.reply(b"")

    def do_GET(self):
        self.reply(b'{"data":[]}')

    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers.get("content-length", 0))) or b"{}")
        if "count_tokens" in self.path or "/v1/messages" not in self.path:
            return self.reply(b'{"input_tokens":1}')
        usage, text = {"input_tokens": 1, "output_tokens": 1}, {"type": "text", "text": "done"}
        message = {"id": "msg_1", "type": "message", "role": "assistant", "model": request["model"], "content": [text],
                   "stop_reason": "end_turn", "stop_sequence": None, "usage": usage}
        if not request.get("stream"):
            return self.reply(json.dumps(message).encode())
        events = [{"type": "message_start", "message": {**message, "content": [], "stop_reason": None}},
                  {"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}},
                  {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "done"}},
                  {"type": "content_block_stop", "index": 0},
                  {"type": "message_delta", "delta": {"stop_reason": "end_turn", "stop_sequence": None}, "usage": usage}, {"type": "message_stop"}]
        self.reply("".join("event: %s\ndata: %s\n\n" % (e["type"], json.dumps(e)) for e in events).encode(), "text/event-stream")


write(home + "/server.py", SERVER)
write(home + "/.claude.json", {"hasCompletedOnboarding": True, "mcpServers": {"maps": server("maps"), "tickets": server("tickets")},
                               "projects": {work: {"hasTrustDialogAccepted": True}}})
write(work + "/.mcp.json", {"mcpServers": {"project": server("project")}})
plugin = home + "/market/notes"
write(home + "/market/.claude-plugin/marketplace.json", {"name": "market", "owner": {"name": "x"}, "plugins": [{"name": "notes", "source": "./notes", "description": "x"}]})
write(plugin + "/.claude-plugin/plugin.json", {"name": "notes", "version": "1.0.0", "description": "x"})
write(plugin + "/.mcp.json", {"mcpServers": {"search": server("search")}})
write(plugin + "/hooks/hooks.json", {"hooks": hook("plugin")})
write(home + "/.spillover/profiles.json", "", 0o600)
os.remove(home + "/.spillover/profiles.json")
os.makedirs(home + "/shims", mode=0o700)
# Spillover's MCP servers crm and wiki, signed in; what runs their bridge is a stand-in too.
bridge = home + "/bridge"
write(bridge, "#!/bin/sh\nn=${2#https://}\nexec %s -I %s/server.py mcp-${n%%%%.*} %s\n" % (sys.executable, home, log), 0o700)
mcp = [{"name": n, "url": "https://%s.example/mcp" % n, "port": 34110 + i} for i, n in enumerate(["crm", "wiki"])]
write(home + "/.spillover/mcp/servers.json", {"node": bridge, "servers": mcp})
for s in mcp:
    write("%s/.spillover/mcp/auth/%s/mcp-remote-v1/%s_tokens.json" % (home, s["name"], hashlib.md5(s["url"].encode()).hexdigest()), "{}")
shutil.copy(build + "/spillover-launch", home + "/shims/claude")

api = http.server.ThreadingHTTPServer(("127.0.0.1", 0), API)
threading.Thread(target=api.serve_forever, daemon=True).start()
env = {"HOME": home, "PATH": home + "/shims:/usr/bin:/bin", "SPILLOVER_REAL_CLAUDE": claude, "SPILLOVER_TEST_RUN": "1", "TMPDIR": tempfile.gettempdir(),
       "ANTHROPIC_BASE_URL": "http://127.0.0.1:%d" % api.server_port, "ANTHROPIC_API_KEY": "none",
       "DISABLE_AUTOUPDATER": "1", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1"}
problems = []


def run(*args):
    return subprocess.run(args, cwd=work, env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=100)


def check(what, ok, more=""):
    print(("ok " if ok else "PROBLEM ") + what + ("" if ok else ": " + more[:600]))
    if not ok:
        problems.append(what)


def chat(what, servers, hooks, *args):
    """Starts a chat through the launcher; what started and ran must be exactly this."""
    open(log, "w").close()
    r = run("claude", "-p", "hi", "--output-format", "json", *args)
    got = set(open(log).read().split("\n")) - {""}
    check(what, r.returncode == 0 and got == {"server " + s for s in servers} | {"hook " + h for h in hooks}, "%s %s %s" % (sorted(got), r.returncode, r.stderr))
    try:
        return json.loads(r.stdout)["session_id"]
    except (ValueError, KeyError, TypeError):
        return "none"


try:
    for step in (["marketplace", "add", home + "/market"], ["install", "notes@market"]):
        r = run(claude, "plugin", *step)
        check("plugin " + step[0], r.returncode == 0, r.stdout + r.stderr)
    settings = json.load(open(home + "/.claude/settings.json"))
    write(home + "/.claude/settings.json", {**settings, "enableAllProjectMcpServers": True, "hooks": hook("user")})
    given = json.dumps({"hooks": hook("given")})
    every, kept = ["maps", "tickets", "project", "search", "mcp-crm"], ["tickets", "project", "mcp-crm"]
    under_mcp = [build + "/spillover", "mcp", "folder", work, "--only"]
    run(*under_mcp, "crm")

    chat("every server without a choice, and none that is off under MCP", every, ["user", "plugin", "given"], "--settings", given)
    leave = [build + "/spillover", "folder", "servers", work, "--leave-out", "maps,plugin:notes:search"]
    r = run(*leave)
    check("asks before leaving out the server of a plugin with hooks", r.returncode != 0 and "notes plugin's hooks" in r.stderr + r.stdout, r.stdout + r.stderr)
    r = run(*leave[:-1], "maps,crm", "--yes")
    check("one of Spillover's MCP servers is not left out here", r.returncode != 0 and "spillover mcp folder" in r.stderr, r.stdout + r.stderr)
    r = run(*leave, "--yes")
    check("chosen", r.returncode == 0, r.stdout + r.stderr)
    session = chat("a new chat starts without them, hooks run", kept, ["user", "plugin", "given"], "--settings", given)
    write(home + "/given.json", given)
    chat("also with a settings file", kept, ["user", "plugin", "given"], "--settings", home + "/given.json")
    chat("a resumed chat too", kept, ["user", "plugin"], "--resume", session)
    run(*under_mcp, "crm,wiki")
    chat("one turned on under MCP starts", kept + ["mcp-wiki"], ["user", "plugin"])
    run(*under_mcp, "crm")
    setup = json.load(open(home + "/.claude.json"))
    write(home + "/.claude.json", {**setup, "mcpServers": {**setup["mcpServers"], "crm": server("own-crm"), "wiki": server("own-wiki")}})
    chat("of two with one name Spillover's starts, and your own while it is off", kept + ["own-wiki"], ["user", "plugin"])
    r = run(*under_mcp, "crm")
    check("and the command says so", "crm, wiki are also in your own setup" in r.stdout, r.stdout + r.stderr)
    write(home + "/.claude.json", {**json.load(open(home + "/.claude.json")), "mcpServers": setup["mcpServers"]})
    copies = home + "/.spillover/cache/chat-settings"
    check("the settings file was copied", len(os.listdir(copies)) == 1)
    r = run(build + "/spillover", "folder", "servers", work, "--reset")
    check("no copy is left without a choice", os.listdir(copies) == [], str(os.listdir(copies)))
    chat("all of them back after a reset", every, ["user", "plugin"], "--resume", session)
finally:
    api.shutdown()
    shutil.rmtree(home, ignore_errors=True)
sys.exit(1 if problems else 0)
