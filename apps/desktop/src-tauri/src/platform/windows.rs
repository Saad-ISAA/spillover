// Windows is not built yet; these keep the shell compiling there and mark what to finish.
use std::process::Command;

pub const NAME: &str = "windows";
pub const CLI_NAME: &str = "spillover.exe";
pub const LAUNCHER_NAME: &str = "spillover-launch.exe";
pub const TRAY_MENU_ON_LEFT_CLICK: bool = false;

pub fn open_terminal(argv: &[String]) -> Result<(), String> {
    Command::new("cmd")
        .args(["/C", "start", "", "cmd", "/K"])
        .args(argv)
        .spawn()
        .map(|_| ())
        .map_err(|e| e.to_string())
}

pub fn open(path: &str) -> Result<(), String> {
    Command::new("explorer").arg(path).spawn().map(|_| ()).map_err(|e| e.to_string())
}

pub fn reveal(path: &str) -> Result<(), String> {
    Command::new("explorer").arg(path).spawn().map(|_| ()).map_err(|e| e.to_string())
}

pub fn app_icon(_editor: &str) -> Option<String> {
    None
}
