import Foundation

/// Linux: start the Spillover desktop app at login, hidden in the tray, the way the Mac app can
/// open at login. An XDG autostart entry (`$XDG_CONFIG_HOME/autostart/spillover.desktop`, by
/// default `~/.config/autostart`) that the app writes and removes itself; desktops that follow
/// the XDG autostart rules (GNOME, KDE, Xfce, Cinnamon, MATE) start it after login.
///
/// The packaged app (`/usr/bin/spillover-desktop`) turns it on the first time it runs. That happens
/// once: the choice is remembered in `~/.spillover/login-start.json`, so an entry the person
/// turned off, here or in their desktop's startup settings, is never put back. A copy built from
/// source is not turned on by itself. Entries without the marker line are never changed.
public struct LoginStart {
    public static let fileName = "spillover.desktop"
    public static let marker = "# Managed by Spillover (Start at login)."
    /// Where the package installs the app; only that copy starts at login by default.
    public static let packagedApp = "/usr/bin/spillover-desktop"

    private let env: SBEnvironment

    public init(env: SBEnvironment) {
        self.env = env
    }

    public var autostartDir: URL {
        if let xdg = env.processEnv["XDG_CONFIG_HOME"], xdg.hasPrefix("/") {
            return URL(fileURLWithPath: xdg, isDirectory: true).appendingPathComponent("autostart", isDirectory: true)
        }
        return env.home.appendingPathComponent(".config/autostart", isDirectory: true)
    }

    public var entryFile: URL { autostartDir.appendingPathComponent(Self.fileName) }
    var choiceFile: URL { env.paths.root.appendingPathComponent("login-start.json") }

    /// On: our entry is there and the desktop has not been told to skip it (`Hidden=true`, or
    /// GNOME's `X-GNOME-Autostart-enabled=false`).
    public var isOn: Bool {
        guard let text = ours(entryFile) else { return false }
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        return !lines.contains("Hidden=true") && !lines.contains("X-GNOME-Autostart-enabled=false")
    }

    /// Whether the person (or the first run) has chosen yet.
    public var hasChoice: Bool { FileManager.default.fileExists(atPath: choiceFile.path) }

    // MARK: Entry text (pure, tested)

    static func entryText(app: String) -> String {
        """
        \(marker)
        [Desktop Entry]
        Type=Application
        Name=Spillover
        Comment=Gives each folder, window and terminal its own Claude subscription
        Exec=\(execQuote(app)) --hidden
        Icon=spillover
        Terminal=false
        X-GNOME-Autostart-enabled=true

        """
    }

    /// Quoting for `Exec=` in a desktop entry: a path with no reserved characters stays as is,
    /// anything else is double-quoted with `"`, `` ` ``, `$` and `\` escaped; `%` is doubled.
    static func execQuote(_ path: String) -> String {
        let reserved = CharacterSet(charactersIn: " \t\n\"'\\><~|&;$*?#()`%")
        let doubled = path.replacingOccurrences(of: "%", with: "%%")
        guard path.rangeOfCharacter(from: reserved) != nil else { return doubled }
        var out = ""
        for ch in doubled {
            if "\"`$\\".contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return "\"\(out)\""
    }

    // MARK: Changes

    /// Turn it on or off, and remember the choice.
    public func set(_ on: Bool, app: String) -> Setup.Step {
        let step = on ? write(app: app) : remove()
        if step.ok { remember(on) }
        return step
    }

    /// The first run of the packaged app: on, unless someone chose already. Nothing for other
    /// copies of the app or when a choice is on record.
    public func applyDefault(app: String) -> Setup.Step? {
        guard !hasChoice, app == Self.packagedApp else { return nil }
        return set(true, app: app)
    }

    /// Uninstall: our entry goes; the choice is forgotten so a new install starts fresh.
    public func uninstall() -> [Setup.Step] {
        try? FileManager.default.removeItem(at: choiceFile)
        guard ours(entryFile) != nil else { return [] }
        return [remove()]
    }

    private func write(app: String) -> Setup.Step {
        guard app.hasPrefix("/") else {
            return Setup.Step(name: "start at login", ok: false, detail: "the app's path must be absolute")
        }
        if FileManager.default.fileExists(atPath: entryFile.path) && ours(entryFile) == nil {
            return Setup.Step(name: "start at login", ok: false, detail: "\(entryFile.path) exists and was not written by Spillover; left as is")
        }
        do {
            try FileManager.default.createDirectory(at: autostartDir, withIntermediateDirectories: true)
            try SafeFS.writeAtomic(Data(Self.entryText(app: app).utf8), to: entryFile, mode: 0o644)
            return Setup.Step(name: "start at login", ok: true, detail: "Spillover starts in the tray when you log in")
        } catch {
            return Setup.Step(name: "start at login", ok: false, detail: error.localizedDescription)
        }
    }

    private func remove() -> Setup.Step {
        guard FileManager.default.fileExists(atPath: entryFile.path) else {
            return Setup.Step(name: "start at login", ok: true, detail: "off")
        }
        guard ours(entryFile) != nil else {
            return Setup.Step(name: "start at login", ok: false, detail: "\(entryFile.path) was not written by Spillover; left as is")
        }
        do {
            try FileManager.default.removeItem(at: entryFile)
            return Setup.Step(name: "start at login", ok: true, detail: "off: removed \(entryFile.path)")
        } catch {
            return Setup.Step(name: "start at login", ok: false, detail: error.localizedDescription)
        }
    }

    private func remember(_ on: Bool) {
        try? SafeFS.ensureDir(env.paths.root)
        try? SafeFS.writeAtomic(Data(#"{"on":\#(on)}"#.utf8), to: choiceFile, mode: 0o600)
    }

    private func ours(_ file: URL) -> String? {
        guard let data = FileManager.default.contents(atPath: file.path) else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        return text.hasPrefix(Self.marker) ? text : nil
    }
}
