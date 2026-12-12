use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

pub const NAME: &str = "linux";
pub const CLI_NAME: &str = "spillover";
pub const LAUNCHER_NAME: &str = "spillover-launch";
/// AppIndicator trays only ever open their menu.
pub const TRAY_MENU_ON_LEFT_CLICK: bool = true;

fn on_path(name: &str) -> Option<PathBuf> {
    let path = std::env::var_os("PATH")?;
    std::env::split_paths(&path).map(|d| d.join(name)).find(|p| p.is_file())
}

/// Starts `argv` in a new terminal window: the user's `$TERMINAL`, the distribution's default
/// terminal, or the first common one installed.
pub fn open_terminal(argv: &[String]) -> Result<(), String> {
    let mut candidates: Vec<(String, Vec<String>)> = Vec::new();
    if let Ok(t) = std::env::var("TERMINAL") {
        if !t.is_empty() {
            candidates.push((t, vec!["-e".into()]));
        }
    }
    for (name, flag) in [
        ("x-terminal-emulator", "-e"),
        ("gnome-terminal", "--"),
        ("ptyxis", "--"),
        ("kgx", "--"),
        ("konsole", "-e"),
        ("xfce4-terminal", "-x"),
        ("tilix", "-e"),
        ("kitty", ""),
        ("alacritty", "-e"),
        ("wezterm", "start"),
        ("xterm", "-e"),
    ] {
        candidates.push((name.into(), if flag.is_empty() { vec![] } else { vec![flag.into()] }));
    }
    for (term, flag) in candidates {
        let Some(path) = (if term.contains('/') { Some(PathBuf::from(&term)) } else { on_path(&term) }) else {
            continue;
        };
        let spawned = Command::new(path)
            .args(&flag)
            .args(argv)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn();
        if spawned.is_ok() {
            return Ok(());
        }
    }
    Err(format!(
        "No terminal program was found. Run this in a terminal instead: {}",
        argv.join(" ")
    ))
}

/// Opens the folder (or the folder holding a file) in the file manager.
/// Opens a file in its default app.
pub fn open(path: &str) -> Result<(), String> {
    Command::new("xdg-open")
        .arg(path)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .map(|_| ())
        .map_err(|e| format!("could not open the file: {e}"))
}

pub fn reveal(path: &str) -> Result<(), String> {
    let p = Path::new(path);
    let folder = match p.parent() {
        _ if p.is_dir() => p,
        Some(parent) if !parent.as_os_str().is_empty() => parent,
        _ => p,
    };
    Command::new("xdg-open")
        .arg(folder)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .map(|_| ())
        .map_err(|e| format!("could not open the file manager: {e}"))
}

/// Desktop entries and icon names editors install under, by Spillover's editor id.
fn icon_names(editor: &str) -> &'static [&'static str] {
    match editor {
        "code" => &["vscode", "code", "com.visualstudio.code", "visual-studio-code"],
        "insiders" => &["vscode-insiders", "code-insiders", "com.visualstudio.code.insiders"],
        "vscodium" => &["vscodium", "codium", "com.vscodium.codium"],
        "cursor" => &["cursor", "co.anysphere.cursor"],
        "windsurf" => &["windsurf"],
        "antigravity" => &["antigravity"],
        _ => &["utilities-terminal", "org.gnome.Terminal", "org.gnome.Console", "terminal", "konsole"],
    }
}

/// The installed app's own icon from the icon theme folders, never a redrawn one.
pub fn app_icon(editor: &str) -> Option<String> {
    let home = std::env::var_os("HOME").map(PathBuf::from);
    let mut roots: Vec<PathBuf> = Vec::new();
    if let Some(h) = &home {
        roots.push(h.join(".local/share/icons/hicolor"));
    }
    roots.push(PathBuf::from("/usr/share/icons/hicolor"));
    roots.push(PathBuf::from("/var/lib/flatpak/exports/share/icons/hicolor"));
    roots.push(PathBuf::from("/var/lib/snapd/desktop/icons"));
    roots.push(PathBuf::from("/usr/share/icons/Yaru"));
    roots.push(PathBuf::from("/usr/share/icons/Adwaita"));
    for name in icon_names(editor) {
        for root in &roots {
            for size in ["scalable/apps", "256x256/apps", "128x128/apps", "64x64/apps", "48x48/apps", "32x32/apps", ""] {
                for ext in ["svg", "png"] {
                    let file = if size.is_empty() { root.join(format!("{name}.{ext}")) } else { root.join(size).join(format!("{name}.{ext}")) };
                    if file.is_file() {
                        return super::data_url(&file);
                    }
                }
            }
        }
        for ext in ["svg", "png"] {
            let file = PathBuf::from(format!("/usr/share/pixmaps/{name}.{ext}"));
            if file.is_file() {
                return super::data_url(&file);
            }
        }
    }
    None
}
