//! The Spillover desktop shell. It owns windows, the tray icon and a few operating-system
//! actions (open a terminal, show a folder, find an app's icon). Everything Spillover knows or
//! decides comes from the `spillover` command-line program, which the windows call through
//! `run_cli` and whose JSON they render. No account, folder or limit logic lives here.

mod platform;

use serde::Serialize;
use std::path::PathBuf;
use std::io::Write;
use std::process::{Command, Stdio};
use tauri::menu::{Menu, MenuItem, PredefinedMenuItem};
use tauri::tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent};
use tauri::{AppHandle, Emitter, Manager, PhysicalPosition, WindowEvent};

/// Where the `spillover` program is: `SPILLOVER_CLI`, next to this executable (installed
/// packages put both in one folder), or on PATH.
fn cli_path() -> PathBuf {
    if let Some(p) = std::env::var_os("SPILLOVER_CLI") {
        return PathBuf::from(p);
    }
    if let Ok(exe) = std::env::current_exe() {
        if let Some(dir) = exe.parent() {
            let sibling = dir.join(platform::CLI_NAME);
            if sibling.is_file() {
                return sibling;
            }
        }
    }
    PathBuf::from(platform::CLI_NAME)
}

#[derive(Serialize)]
struct CliOutput {
    ok: bool,
    code: i32,
    stdout: String,
    stderr: String,
}

/// Runs `spillover <args>` and returns what it printed. Never through a shell. `stdin` is for
/// secrets (an MCP token), which never go on the command line.
#[tauri::command]
async fn run_cli(args: Vec<String>, stdin: Option<String>) -> Result<CliOutput, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let fail = |e: std::io::Error| format!("could not run {}: {e}", cli_path().display());
        let mut child = Command::new(cli_path())
            .args(&args)
            .stdin(if stdin.is_some() { Stdio::piped() } else { Stdio::null() })
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(fail)?;
        if let (Some(text), Some(mut pipe)) = (stdin, child.stdin.take()) {
            pipe.write_all(text.as_bytes()).map_err(fail)?;
        }
        let out = child.wait_with_output().map_err(fail)?;
        Ok(CliOutput {
            ok: out.status.success(),
            code: out.status.code().unwrap_or(-1),
            stdout: String::from_utf8_lossy(&out.stdout).into_owned(),
            stderr: String::from_utf8_lossy(&out.stderr).into_owned(),
        })
    })
    .await
    .map_err(|e| e.to_string())?
}

/// Opens a terminal window running `spillover <args>` (a login, or a shell on an account).
#[tauri::command]
fn open_terminal(args: Vec<String>) -> Result<(), String> {
    let mut argv = vec![cli_path().to_string_lossy().into_owned()];
    argv.extend(args);
    platform::open_terminal(&argv)
}

/// The launcher, which is always installed next to the CLI.
fn launcher_path() -> PathBuf {
    let cli = cli_path();
    match cli.parent() {
        Some(dir) if !dir.as_os_str().is_empty() => dir.join(platform::LAUNCHER_NAME),
        _ => PathBuf::from(platform::LAUNCHER_NAME),
    }
}

/// Opens a terminal window with a login shell on an account, in `folder` (default: home).
/// The launcher sets the account's environment and starts the shell.
#[tauri::command]
fn open_account_shell(id: String, folder: Option<String>) -> Result<(), String> {
    let mut argv = vec![
        launcher_path().to_string_lossy().into_owned(),
        "--account-shell".to_string(),
        id,
    ];
    argv.extend(folder);
    platform::open_terminal(&argv)
}

/// A desktop notification through the system's `notify-send` (libnotify); nothing when it is
/// not installed.
#[tauri::command]
fn notify(title: String, body: String) {
    if let Ok(mut child) = Command::new("notify-send")
        .args(["--app-name=Spillover", "--", &title, &body])
        .spawn()
    {
        std::thread::spawn(move || {
            let _ = child.wait();
        });
    }
}

/// Shows a folder in the file manager.
#[tauri::command]
fn reveal(path: String) -> Result<(), String> {
    platform::reveal(&path)
}

/// The app's own folder for images and video it makes (Try it), under the home folder.
const MEDIA_FOLDER: &str = "Pictures/Spillover";

/// A file Spillover made: after resolving symlinks, inside a folder named `generated` (the
/// command line's output folders) or inside the app's media folder. None for anything else.
const MEDIA_EXTENSIONS: [&str; 8] = ["png", "jpg", "jpeg", "webp", "gif", "mp4", "webm", "mov"];

fn media_path(path: &str, home: Option<&std::path::Path>) -> Option<PathBuf> {
    let real = std::fs::canonicalize(path).ok()?;
    if !real.is_file() {
        return None;
    }
    // Only pictures and videos, and only straight inside a `generated` folder (where the CLI
    // writes) or inside the app's own media folder.
    let ext = real.extension()?.to_str()?.to_lowercase();
    if !MEDIA_EXTENSIONS.contains(&ext.as_str()) {
        return None;
    }
    let in_generated = real.parent()?.file_name().is_some_and(|n| n == "generated");
    let in_media = home
        .and_then(|h| std::fs::canonicalize(h.join(MEDIA_FOLDER)).ok())
        .is_some_and(|m| real.starts_with(m));
    (in_generated || in_media).then_some(real)
}

fn home_folder() -> Option<PathBuf> {
    std::env::var_os("HOME").or_else(|| std::env::var_os("USERPROFILE")).map(PathBuf::from)
}

/// Opens a file Spillover made (an image or a video) in its default app.
#[tauri::command]
fn open_file(path: String) -> Result<(), String> {
    let real = media_path(&path, home_folder().as_deref()).ok_or("Only files Spillover made can be opened here.")?;
    platform::open(&real.to_string_lossy())
}

/// A generated image as a data URL for its thumbnail; None for anything that is not a
/// PNG, JPEG or WebP image under 20 MB that Spillover made.
#[tauri::command]
fn image_preview(path: String) -> Option<String> {
    let p = media_path(&path, home_folder().as_deref())?;
    if std::fs::metadata(&p).ok()?.len() > 20 << 20 {
        return None;
    }
    match p.extension()?.to_str()?.to_lowercase().as_str() {
        "png" | "jpg" | "jpeg" | "webp" => platform::data_url(&p),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn media_path_takes_only_generated_and_media_folders() {
        let root = std::env::temp_dir().join(format!("spillover-media-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let home = root.join("home");
        let made = root.join("work/generated/a.png");
        let tried = home.join(MEDIA_FOLDER).join("b.png");
        let secret = root.join("work/secret.png");
        let script = root.join("work/generated/run.sh");
        let deeper = root.join("work/generated/sub/c.png");
        for f in [&made, &tried, &secret, &script, &deeper] {
            std::fs::create_dir_all(f.parent().unwrap()).unwrap();
            std::fs::write(f, b"x").unwrap();
        }
        assert!(media_path(made.to_str().unwrap(), Some(&home)).is_some());
        assert!(media_path(tried.to_str().unwrap(), Some(&home)).is_some());
        assert!(media_path(secret.to_str().unwrap(), Some(&home)).is_none());
        assert!(media_path(script.to_str().unwrap(), Some(&home)).is_none(), "only pictures and videos");
        assert!(media_path(deeper.to_str().unwrap(), Some(&home)).is_none(), "only straight inside generated");
        // A folder named generated is not itself a file Spillover made.
        assert!(media_path(root.join("work/generated").to_str().unwrap(), Some(&home)).is_none());
        // `..` and symlinks are resolved before the check.
        let dotted = root.join("work/generated/../secret.png");
        assert!(media_path(dotted.to_str().unwrap(), Some(&home)).is_none());
        #[cfg(unix)]
        {
            let link = root.join("work/generated/link.png");
            std::os::unix::fs::symlink(&secret, &link).unwrap();
            assert!(media_path(link.to_str().unwrap(), Some(&home)).is_none());
        }
        let _ = std::fs::remove_dir_all(&root);
    }
}

/// The icon of an installed editor (`code`, `cursor`, ...), as a data URL, or of the terminal
/// when `editor` is empty. None when the app is not installed.
#[tauri::command]
fn app_icon(editor: String) -> Option<String> {
    platform::app_icon(&editor)
}

#[derive(Serialize)]
struct LaunchOptions {
    /// system, light or dark: a forced appearance (screenshots), else the saved preference.
    appearance: Option<String>,
    /// The section the main window opens on.
    section: Option<String>,
    platform: &'static str,
    /// This program's own path, for the start-at-login entry.
    exe: Option<String>,
}

#[tauri::command]
fn launch_options() -> LaunchOptions {
    LaunchOptions {
        appearance: std::env::var("SPILLOVER_APPEARANCE").ok(),
        section: std::env::var("SPILLOVER_SECTION").ok(),
        platform: platform::NAME,
        exe: std::env::current_exe().ok().and_then(|p| p.to_str().map(str::to_owned)),
    }
}

/// Opens the main window on a section (overview, accounts, ...).
#[tauri::command]
fn show_main(app: AppHandle, section: Option<String>) {
    open_main(&app, section);
}

#[tauri::command]
fn hide_popover(app: AppHandle) {
    if let Some(w) = app.get_webview_window("popover") {
        let _ = w.hide();
    }
}

/// Sets the text next to the tray icon (the fullest limit), where the desktop shows one.
#[tauri::command]
fn set_tray_title(app: AppHandle, title: Option<String>) {
    if let Some(tray) = app.tray_by_id("spillover") {
        let _ = tray.set_title(title.as_deref());
    }
}

#[tauri::command]
fn quit(app: AppHandle) {
    app.exit(0);
}

fn open_main(app: &AppHandle, section: Option<String>) {
    if let Some(p) = app.get_webview_window("popover") {
        let _ = p.hide();
    }
    if let Some(w) = app.get_webview_window("main") {
        if let Some(s) = section {
            let _ = w.emit("spillover://section", s);
        }
        let _ = w.show();
        let _ = w.unminimize();
        let _ = w.set_focus();
        // While it was hidden it did not keep the token totals up to date.
        let _ = w.emit("spillover://shown", ());
    }
}

/// Shows the panel near the tray: under the icon when the click position is known, else in the
/// top-right corner of the screen (where most Linux panels keep their tray).
fn toggle_popover(app: &AppHandle, at: Option<PhysicalPosition<f64>>) {
    let Some(w) = app.get_webview_window("popover") else { return };
    if w.is_visible().unwrap_or(false) {
        let _ = w.hide();
        return;
    }
    // A hidden window can report a zero size on Linux; fall back to the configured panel size.
    let scale = w.scale_factor().unwrap_or(1.0);
    let size = w
        .outer_size()
        .ok()
        .filter(|s| s.width > 1 && s.height > 1)
        .unwrap_or_else(|| tauri::PhysicalSize::new((392.0 * scale) as u32, (640.0 * scale) as u32));
    // The monitor that was clicked on (the tray can sit on any screen), else the primary one.
    let monitor = at
        .and_then(|p| w.monitor_from_point(p.x, p.y).ok().flatten())
        .or_else(|| w.primary_monitor().ok().flatten());
    if let Some(monitor) = monitor {
        let m = monitor.size();
        let origin = monitor.position();
        // Keep the panel on that screen; `max` guards a panel larger than the screen.
        let max_x = (origin.x + m.width as i32 - size.width as i32).max(origin.x);
        let max_y = (origin.y + m.height as i32 - size.height as i32).max(origin.y);
        let (x, y) = match at {
            Some(p) => (
                (p.x as i32 - size.width as i32 / 2).clamp(origin.x, max_x),
                (p.y as i32 + 12).clamp(origin.y, max_y),
            ),
            None => ((max_x - 12).max(origin.x), origin.y + 40),
        };
        let _ = w.set_position(PhysicalPosition::new(x, y));
    }
    let _ = w.emit("spillover://refresh", ());
    let _ = w.show();
    let _ = w.set_focus();
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .invoke_handler(tauri::generate_handler![
            run_cli,
            notify,
            open_terminal,
            open_account_shell,
            reveal,
            open_file,
            image_preview,
            app_icon,
            launch_options,
            show_main,
            hide_popover,
            set_tray_title,
            quit
        ])
        .setup(|app| {
            let handle = app.handle();
            // Linux trays (StatusNotifier / AppIndicator) open a menu and report no clicks, so
            // the panel is one of its entries; elsewhere a click opens it directly.
            let panel = MenuItem::with_id(handle, "panel", "Show Spillover panel", true, None::<&str>)?;
            let open = MenuItem::with_id(handle, "open", "Open Spillover", true, None::<&str>)?;
            let quit = MenuItem::with_id(handle, "quit", "Quit Spillover", true, None::<&str>)?;
            let sep = PredefinedMenuItem::separator(handle)?;
            let menu = Menu::with_items(handle, &[&panel, &open, &sep, &quit])?;
            let icon = tauri::image::Image::from_bytes(include_bytes!("../icons/tray.png"))?;
            TrayIconBuilder::with_id("spillover")
                .icon(icon)
                .tooltip("Spillover")
                .menu(&menu)
                .show_menu_on_left_click(platform::TRAY_MENU_ON_LEFT_CLICK)
                .on_menu_event(|app, event| match event.id.as_ref() {
                    "panel" => toggle_popover(app, None),
                    "open" => open_main(app, None),
                    "quit" => app.exit(0),
                    _ => {}
                })
                .on_tray_icon_event(|tray, event| {
                    if let TrayIconEvent::Click {
                        button: MouseButton::Left,
                        button_state: MouseButtonState::Up,
                        position,
                        ..
                    } = event
                    {
                        toggle_popover(tray.app_handle(), Some(position));
                    }
                })
                .build(handle)?;

            // A forced view (screenshots, or `spillover-app --panel`) opens at once.
            let args: Vec<String> = std::env::args().collect();
            if args.iter().any(|a| a == "--panel") || std::env::var("SPILLOVER_VIEW").as_deref() == Ok("popover") {
                toggle_popover(handle, None);
            } else if !args.iter().any(|a| a == "--hidden") {
                open_main(handle, None);
            }
            Ok(())
        })
        .on_window_event(|window, event| match event {
            // Closing the window keeps Spillover in the tray, as the menu bar app does.
            WindowEvent::CloseRequested { api, .. } => {
                api.prevent_close();
                let _ = window.hide();
            }
            // The panel closes when it loses focus, like a menu.
            WindowEvent::Focused(false) if window.label() == "popover" => {
                if std::env::var("SPILLOVER_VIEW").as_deref() != Ok("popover") {
                    let _ = window.hide();
                }
            }
            _ => {}
        })
        .run(tauri::generate_context!())
        .expect("error while running Spillover");
}
