// The macOS app is the SwiftUI one; this only keeps the shell compiling on a Mac.
use std::process::Command;

pub const NAME: &str = "macos";
pub const CLI_NAME: &str = "spillover";
pub const LAUNCHER_NAME: &str = "spillover-launch";
pub const TRAY_MENU_ON_LEFT_CLICK: bool = false;

pub fn open_terminal(argv: &[String]) -> Result<(), String> {
    Err(format!("Run this in Terminal: {}", argv.join(" ")))
}

pub fn open(path: &str) -> Result<(), String> {
    Command::new("open").arg(path).spawn().map(|_| ()).map_err(|e| e.to_string())
}

pub fn reveal(path: &str) -> Result<(), String> {
    Command::new("open").args(["-R", path]).spawn().map(|_| ()).map_err(|e| e.to_string())
}

pub fn app_icon(_editor: &str) -> Option<String> {
    None
}
