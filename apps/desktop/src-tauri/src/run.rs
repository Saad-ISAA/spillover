//! Runs the `spillover` program and collects what it prints, with a time limit for the questions
//! the windows ask over and over: one that never answers must not stop all the later ones.

use serde::Serialize;
use std::collections::HashSet;
use std::io::{Read, Write};
use std::process::{Child, Command, ExitStatus, Stdio};
use std::sync::{mpsc, Mutex};
use std::time::{Duration, Instant};

#[derive(Serialize, Debug)]
#[serde(rename_all = "camelCase")]
pub struct CliOutput {
    pub ok: bool,
    pub code: i32,
    pub stdout: String,
    pub stderr: String,
    /// It did not answer within the limit and was stopped.
    pub timed_out: bool,
}

/// Commands that were stopped but have not ended (a program waiting on a dead network folder can't
/// be). The same one is not started again until it has, so they never pile up.
static ENDING: Mutex<Option<HashSet<String>>> = Mutex::new(None);

fn ending<T>(body: impl FnOnce(&mut HashSet<String>) -> T) -> T {
    body(ENDING.lock().unwrap_or_else(|e| e.into_inner()).get_or_insert_with(HashSet::new))
}

/// How long a stopped program, and what it had printed, are waited for.
const END_WAIT: Duration = Duration::from_secs(2);

/// Runs `command` to its end, or for `limit`. Only questions get a limit: a command that changes
/// something is never cut off half-way. `name` tells commands apart.
pub fn run(name: &str, command: &mut Command, stdin: Option<String>, limit: Option<Duration>) -> std::io::Result<CliOutput> {
    if limit.is_some() && ending(|e| e.contains(name)) {
        return Ok(timed_out("The one before it was stopped and has not ended yet.".into()));
    }
    let mut child = command
        .stdin(if stdin.is_some() { Stdio::piped() } else { Stdio::null() })
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()?;
    if let (Some(text), Some(mut pipe)) = (stdin, child.stdin.take()) {
        pipe.write_all(text.as_bytes())?;
    }
    let Some(limit) = limit else {
        let out = child.wait_with_output()?;
        return Ok(finished(out.status, &out.stdout, &out.stderr));
    };
    let deadline = Instant::now() + limit;
    let stdout = collect(child.stdout.take());
    let stderr = collect(child.stderr.take());
    // Its output ends when it does (or when a program it left behind does).
    let printed = stdout.recv_timeout(limit);
    if let (Ok(printed), Some(status)) = (printed, wait_until(&mut child, deadline)?) {
        let errors = stderr.recv_timeout(END_WAIT).unwrap_or_default();
        return Ok(finished(status, &printed, &errors));
    }
    let _ = child.kill();
    if wait_until(&mut child, Instant::now() + END_WAIT)?.is_none() {
        let name = name.to_string();
        ending(|e| e.insert(name.clone()));
        std::thread::spawn(move || {
            let _ = child.wait();
            ending(|e| e.remove(&name));
        });
    }
    let minutes = limit.as_secs().div_ceil(60);
    Ok(timed_out(format!("No answer within {minutes} minute{}, so it was stopped.", if minutes == 1 { "" } else { "s" })))
}

fn finished(status: ExitStatus, stdout: &[u8], stderr: &[u8]) -> CliOutput {
    CliOutput {
        ok: status.success(),
        code: status.code().unwrap_or(-1),
        stdout: String::from_utf8_lossy(stdout).into_owned(),
        stderr: String::from_utf8_lossy(stderr).into_owned(),
        timed_out: false,
    }
}

fn timed_out(why: String) -> CliOutput {
    CliOutput { ok: false, code: -1, stdout: String::new(), stderr: why, timed_out: true }
}

/// Reads a pipe to its end on a thread of its own, so neither pipe can fill up and block.
fn collect(pipe: Option<impl Read + Send + 'static>) -> mpsc::Receiver<Vec<u8>> {
    let (tx, rx) = mpsc::channel();
    std::thread::spawn(move || {
        let mut all = Vec::new();
        if let Some(mut pipe) = pipe {
            let _ = pipe.read_to_end(&mut all);
        }
        let _ = tx.send(all);
    });
    rx
}

/// The exit status once `child` has ended (it is reaped then), or None at `deadline`.
fn wait_until(child: &mut Child, deadline: Instant) -> std::io::Result<Option<ExitStatus>> {
    loop {
        if let Some(status) = child.try_wait()? {
            return Ok(Some(status));
        }
        if Instant::now() >= deadline {
            return Ok(None);
        }
        std::thread::sleep(Duration::from_millis(10));
    }
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;

    fn sh(script: &str) -> Command {
        let mut c = Command::new("/bin/sh");
        c.args(["-c", script]);
        c
    }

    #[test]
    fn a_command_that_never_answers_is_ended_and_reaped() {
        let file = std::env::temp_dir().join(format!("spillover-run-{}", std::process::id()));
        let script = format!("echo $$ > '{}'; exec sleep 30", file.display());
        let started = Instant::now();
        let out = run("hangs", &mut sh(&script), None, Some(Duration::from_millis(700))).unwrap();
        assert!(out.timed_out && !out.ok, "{out:?}");
        assert!(started.elapsed() < Duration::from_secs(10));
        let pid = std::fs::read_to_string(&file).unwrap();
        let _ = std::fs::remove_file(&file);
        // Signal 0 still reaches a process that ended but was not reaped.
        let there = Command::new("/bin/kill").args(["-0", pid.trim()]).stderr(Stdio::null()).status().unwrap();
        assert!(!there.success(), "it is gone");
        // And the next round runs.
        assert_eq!(run("hangs", &mut sh("echo again"), None, Some(Duration::from_secs(20))).unwrap().stdout, "again\n");
    }

    #[test]
    fn one_that_answers_in_time_is_whole() {
        let out = run("long", &mut sh("sleep 0.3; head -c 300000 /dev/zero | tr '\\0' x; head -c 300000 /dev/zero >&2; exit 3"), None, Some(Duration::from_secs(20))).unwrap();
        assert_eq!((out.ok, out.code, out.stdout.len(), out.stderr.len(), out.timed_out), (false, 3, 300_000, 300_000, false));
    }

    #[test]
    fn without_a_limit_it_is_waited_for_and_gets_its_input() {
        let out = run("cat", &mut sh("sleep 0.5; cat"), Some("secret".into()), None).unwrap();
        assert_eq!((out.ok, out.stdout.as_str(), out.timed_out), (true, "secret", false));
    }

    #[test]
    fn one_that_was_stopped_but_has_not_ended_is_not_started_again() {
        ending(|e| e.insert("stuck".into()));
        let out = run("stuck", &mut sh("echo hello"), None, Some(Duration::from_secs(5))).unwrap();
        assert!(out.timed_out && out.stdout.is_empty());
        ending(|e| e.remove("stuck"));
        assert!(run("stuck", &mut sh("echo hello"), None, Some(Duration::from_secs(5))).unwrap().ok);
    }
}
