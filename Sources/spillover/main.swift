import Foundation
import SpilloverCore

let version = "0.1.35"

// Declared before `help`: top-level values here are set up in order.
#if os(Linux)
let platformHelp = "\n" + """

    Linux:
      spillover install --usage-timer         Background limits refresh (systemd user timer, every 3 min,
                                              only when no app refreshed; plain install sets it up too)
      spillover usage --refresh [--if-due]    Refresh limits for every account now (--if-due: skip
                                              when anyone refreshed within 3 min)
      spillover login-start [on|off|default] [--app <path>]  Start the desktop app at login
    """
#else
let platformHelp = ""
#endif

let help = """
    spillover \(version) — one Claude subscription per folder, window and terminal.

    Usage:
      spillover status [--json] [--offline]   Profiles, logins, usage, assigned folders, setup
      spillover profile list
      spillover profile logins [id] --json    Login state of every account (runs claude auth status)
      spillover profile login-ok <id>         The account's new Claude login is right: stop warning
      spillover profile sharing <id> --json   What an account links from your normal setup

      spillover mcp list [--json]             MCP servers given to every account (and ones to move in)
      spillover mcp share <id> [--as <name>]  Move a server from any account's settings to them
      spillover mcp add <name> <https-url>    Add a server by address (again, for another sign-in)
      spillover mcp add <name> <url> --token-stdin  Add one that takes a token (read from stdin)
      spillover mcp folder <folder> [--only a,b | --on a --off b | --none | --reset]  Servers a folder gets
      spillover mcp everywhere <name> on|off  Every folder by default, or only folders that turn it on
      spillover mcp local [--json]            Servers your normal setup sets for one folder only
      spillover mcp-server [--read-only | --act --bot <name>]
                                          Spillover's own MCP server (stdio): accounts, limits, moves
      spillover mcp-server install [--remove] Give every account's chats the read-only server
      spillover mcp-server ops-bot [<name> | --clear]
                                          The one bot that gets the act tools (prints the Orca line);
                                          its folder runs on Claude Haiku unless you set another model
      spillover mcp-server status [--json]    Whether it is installed, and the ops bot
      spillover mcp local --share <name> [--folder <path>] [--yes]  Give one to every account
      spillover mcp export [<name>...]        Token entries as JSON, into a pipe (never the screen)
      spillover mcp import                    Add token entries exported on another machine
      spillover mcp rename <name> <new-name>  Rename it; its sign-in moves with it
      spillover mcp login <name> [--device-code]  Sign it in (once, for every account)
      spillover mcp logout <name>             Forget its sign-in
      spillover mcp remove <name> [--forget]  Take it out (--forget deletes its sign-in too)
      spillover delegate [--tier quick|standard|heavy] "<task>" [-d DIR] [-m MODEL] [-w] [-x] [-t SECS]
                                              Run a headless agent: on your switched-on Claude
                                              accounts first (delegate accounts), else on another
                                              provider's model (read-only unless -w Edit/Write,
                                              -x Bash; spillover delegate --help)
      spillover delegate image "<prompt>" [-o PATH|DIR] [--size WxH] [-n N] [--image IN] [--model REF] [--json]
      spillover delegate video "<prompt>" [-o PATH|DIR] [--image START] [--seconds N] [--model REF] [-t SECS] [--json]
                                          Make images or a video; prints the saved files' paths
      spillover delegate media [image|video set <provider/model>,...|available|check|models|import-workflow <file> --name N --kind image|video --server S|import-workflow --from-server S --template T]
      spillover delegate gateway start|stop|restart|status|check [model]|logs|install|uninstall
                                              (check with no model checks every tier model)
      spillover delegate providers [--json]   Providers, models, which have a key
      spillover delegate provider add <name> <openai|anthropic|comfyui> <url> --models a,b
      spillover delegate provider add <name> --preset model-studio --models a,b
      spillover delegate provider models|remove <name> ...
      spillover delegate key <provider>       Save its key (read from stdin; never shown)
      spillover delegate tier quick|standard|heavy [<model>[,<model>...]|standard] [--night <model>[,...]|none] [--claude haiku|sonnet|opus|none]
                                          Which model each kind of work uses
      spillover delegate frequency rarely|balanced|often
                                          How strongly Claude is told to delegate
      spillover delegate default <model> [--night <model>|none] [--window 17:00-03:00]
      spillover delegate usage [--json] [--since YYYY-MM-DD]
      spillover delegate accounts [--json]    Your Claude accounts as delegate targets (all off at first)
      spillover delegate accounts on|off <name>
      spillover delegate accounts cap <name> <percent>
                                          Stop using an account past this much of its limit (default 70)
      spillover delegate pause|resume         Refuse delegated runs until resumed
      spillover delegate import <folder>      Take in an existing LiteLLM gateway folder
      spillover delegate instructions on|off|preview
                                          Let Claude delegate (a block in ~/.claude/CLAUDE.md)
      spillover profile create <name>         New isolated profile (then log in)
      spillover profile adopt <name> <dir>    Register an existing Claude config dir
      spillover profile login <id> [--terminal]
      spillover profile logout <id>
      spillover profile rename <id> <name>
      spillover profile remove <id> [--unassign] [--delete-dir]
      spillover profile share <id> <item...> [--from <id>] [--replace]
      spillover profile unshare <id> <item...>
      spillover route list [--json]
      spillover route set <folder> <profile>  Folder (and below) uses that profile
      spillover route set <folder> auto --accounts <id,id,...>|all  Auto, using only these accounts
      spillover route unset <folder>
      spillover route which [folder] [--json] What would Claude use here?
      spillover folder model [<folder>] [--json]  What chats in a folder run on, and where that is set
      spillover folder model <folder> usual|haiku|sonnet|opus
                                              Claude as usual, or always this Claude model (and below)
      spillover folder model <folder> --tier quick|standard|heavy [--accounts own|any|off] [--yes]
      spillover folder model <folder> --accounts own|any|off
                                          Which of your Claude accounts a tier's chats may start on
                                              A delegate tier's models: sends the folder's chats, and
                                              the folders' below it, to other model providers
      spillover folder model <folder> --reset Follow the folders above it again
      spillover folder servers [<folder>] [--json]
                                              The tool servers (MCP) of a folder's chats, and which are left out
      spillover folder servers <folder> --leave-out <name,name,...> [--yes]
                                              Start its chats, and those below it, without these
      spillover folder servers <folder> --none | --reset
                                              Every server here, or follow the folders above again
      spillover install [--editor <name>] [--shell] [--statusline] [--all] [--force]
      spillover uninstall                     Undo every change to editors and shells
      spillover uninstall --editor <name> | --shell | --statusline [--profile <id>]
                                              Undo one connection only
      spillover usage [--days N] [--json]     Limits and local token totals per profile
      spillover usage --refresh --json [--profile <id>]
                                              Check limits now (one account at a time); --follow
                                              only records limits Claude saved since the last look
      spillover sessions                      Running Claude sessions and their accounts
      spillover stopped                       Chats stopped by a usage limit, and their resume state
      spillover sync-history                  Bring VS Code's copy of chat histories up to date
      spillover doctor [--no-keychain] [--json]  Health checks (read-only)
      spillover log [N]                       Recent launch decisions
      spillover open <folder> [--editor code] Open a folder in an editor
      spillover state --json [<folder> …]     Everything the desktop app shows, as JSON (with these
                                              folders besides the ones it always lists)
      spillover chats move <pid> [--auto] [--confirmed] --json
                                              Move a chat to its folder's account after its turn
                                              (--confirmed: into an organization account)
      spillover chats check --json            Note chats stopped by a limit; list the ones due now
      spillover chats prepare <id> --json     Ready a due chat to continue on its account
      spillover chats resume <id> --json      Resume a due chat in its Herdr terminal or Orca
      spillover orca status|on|off [--force] [--json]
                                              Start Orca's chats through Spillover's claude (on
                                              stops and restarts Orca; off undoes exactly that;
                                              refused while Orca agents work or wait for an
                                              answer, unless --force; exits 3 when refused for
                                              that, 4 when refused for another reason)
      spillover connect herdr [--hc <path>] [--socket <path>] [--reset] [--check] [--json]
      spillover connect orca [--data <folder>] [--profile <id>] [--cli <path>] [--reset] [--check] [--json]
                                              Save what Spillover uses to reach Herdr or Orca (found
                                              by itself unless given), then check it (read-only) and
                                              list its spaces, chats and bots with their accounts;
                                              --check only checks
      spillover connect herdr|orca --tab on|off [--json]
                                              What its tab in Folders & bots shows: on lists the
                                              spaces or bots, off only says whether it answers
      spillover connect move <herdr-terminal> [--force] [--json]
                                              Move an idle Herdr chat into Orca (same conversation
                                              and folder); put back if any step fails
      spillover connect moves [--json]        Chats moved between Herdr and Orca
      spillover chats continue <id> [--moved] --json
                                              After you answered Claude in a Herdr chat, continue it
      spillover policy show | unassigned <default|auto|id> | threshold <pct> | order <ids>
                     | move-chats on|off | resume-chats on|off | herdr on|off
                     | org-moves <id> on|off
                     | cap <id> week|session <pct|none>

    Emergency: SPILLOVER_BYPASS=1 runs Claude without routing.
    """ + platformHelp

let env = SBEnvironment.live()
let args = Args(Array(CommandLine.arguments.dropFirst()))
let commands = Commands(env: env)

#if os(Linux)
// A package update replaces the programs in /usr/bin only (it never touches a home folder), so
// the copies in ~/.spillover/bin follow here. Silent: stdout may be JSON or an MCP server's.
if let running = Bundle.main.executableURL {
    let setup = Setup(env: env)
    if let package = setup.packageDir(running: running) { setup.refreshCopies(from: package, onlyOlder: true) }
}
#endif

do {
    switch args.positional(0) {
    case nil, "help", "-h", "--help":
        print(help)
    case "version", "--version":
        print(version)
    case "status":
        try commands.status(args)
    case "state":
        try commands.state(args)
    case "policy":
        try commands.policy(args)
    case "profile", "profiles":
        try commands.profile(args)
    case "route", "routes":
        try commands.route(args)
    case "folder", "folders":
        try commands.folder(args)
    case "install":
        try commands.install(args)
    case "uninstall":
        try commands.uninstall(args)
    #if os(Linux)
    case "login-start":
        try commands.loginStart(args)
    #endif
    case "usage":
        if args.flag("json") { try commands.usageJSON(args) } else { try commands.usage(args) }
    case "sessions":
        commands.sessions(args)
    case "stopped":
        commands.stopped()
    case "chats":
        try await commands.chats(args)
    case "sync-history":
        commands.syncHistory()
    case "statusline":
        commands.statusline()
    case "mcp":
        try commands.mcp(args)
    case "mcp-server":
        try await commands.mcpServer(args)
    case "delegate":
        try commands.delegate(Array(CommandLine.arguments.dropFirst(2)), args)
    case "doctor":
        if args.flag("json") { try commands.doctorJSON(args) } else { commands.doctor(args) }
    case "log":
        commands.log(args)
    case "open":
        try commands.open(args)
    case "orca":
        try commands.orca(args)
    case "connect":
        try await commands.connect(args)
    case let other?:
        Out.err("Unknown command '\(other)'.\n")
        print(help)
        exit(2)
    }
} catch let CLIError.usage(text) {
    Out.err(text)
    exit(2)
} catch let error as FrontEndCommands.UsageError {
    Out.err(error.text)
    exit(2)
} catch {
    Out.err("error: \(Redaction.scrub(error.localizedDescription))")
    exit(1)
}
