//! ffmpeg / ffprobe as external commands.
use std::process::{Command, Output};

pub(crate) fn cmd(exe: &str, args: &[String]) -> Result<Output, String> {
    let mut c = Command::new(exe);
    c.args(args);
    #[cfg(windows)]
    std::os::windows::process::CommandExt::creation_flags(&mut c, 0x0800_0000); // no console window
    c.output().map_err(|e| format!("{exe} 실행 실패: {e}"))
}

/// Runs ffmpeg; Ok only on exit 0. Returns (stdout, stderr).
pub fn ffmpeg(args: &[&str]) -> Result<(String, String), String> {
    let a: Vec<String> = args.iter().map(|s| s.to_string()).collect();
    let o = cmd("ffmpeg", &a)?;
    let (out, err) = (String::from_utf8_lossy(&o.stdout).into(), String::from_utf8_lossy(&o.stderr).into());
    if o.status.success() { Ok((out, err)) } else { Err(format!("ffmpeg 실패: {}", tail(&err))) }
}

pub fn ffprobe_json(args: &[&str]) -> Result<serde_json::Value, String> {
    let mut a: Vec<String> = vec!["-v".into(), "error".into(), "-of".into(), "json".into()];
    a.extend(args.iter().map(|s| s.to_string()));
    let o = cmd("ffprobe", &a)?;
    serde_json::from_slice(&o.stdout).map_err(|e| format!("ffprobe 결과 오류: {e}"))
}

/// The lines of an external tool's log that say why it died (panic/error lines), or the whole log.
fn failure_lines(log: &str) -> String {
    let hit: Vec<&str> = log.lines().filter(|l| l.contains("panicked") || l.contains("ERROR") || l.contains("rror:")).collect();
    if hit.is_empty() { log.to_string() } else { hit.join("
") }
}

fn tail(s: &str) -> String {
    let t: Vec<&str> = s.lines().rev().take(4).collect();
    t.into_iter().rev().collect::<Vec<_>>().join(" | ")
}

/// Mono 16 kHz signed 16-bit little-endian samples of a file's audio (for onset detection).
pub fn ffmpeg_pcm(path: &str) -> Result<Vec<u8>, String> {
    let a: Vec<String> = ["-v", "error", "-i", path, "-vn", "-ac", "1", "-ar", "16000", "-f", "s16le", "-"].iter().map(|s| s.to_string()).collect();
    let o = cmd("ffmpeg", &a)?;
    if o.status.success() { Ok(o.stdout) } else { Err(format!("ffmpeg 실패: {}", tail(&String::from_utf8_lossy(&o.stderr)))) }
}

/// Fixed home of the external tools the app relies on (`beatenv`, `llama`, `models`): `%LOCALAPPDATA%\AutoVlog`.
pub fn tools_dir() -> Option<std::path::PathBuf> {
    Some(std::path::PathBuf::from(std::env::var_os("LOCALAPPDATA")?).join("AutoVlog"))
}

/// Python for sidecars: `env` var, else the app venv %LOCALAPPDATA%/AutoVlog/beatenv (setup in docs/PROGRESS.md), else `python`.
pub fn venv_python(env: &str) -> String {
    std::env::var(env).ok().or_else(|| tools_dir().map(|d| d.join("beatenv/Scripts/python.exe")).filter(|p| p.exists()).map(|p| p.to_string_lossy().into_owned())).unwrap_or("python".into())
}

/// ffmpeg that is killed after `secs` (an `apad` chain was seen to stall on sources whose audio starts late); Err on timeout or failure.
pub fn ffmpeg_timeout(args: &[&str], secs: u64) -> Result<(), String> {
    run_timeout("ffmpeg", args, secs)
}

/// Any external command, killed after `secs`; Err on timeout or non-zero exit.
/// Output goes to a log file, not a pipe: Gyroflow (Qt) crashes on null handles and a pipe nobody reads would fill up.
pub fn run_timeout(exe: impl AsRef<std::ffi::OsStr>, args: &[&str], secs: u64) -> Result<(), String> {
    run_watch(None, exe, args, secs, |_| true)
}

/// Kills a process and everything it started (a CLI's shell commands, node workers): `Child::kill` stops only the top one.
fn kill_tree(child: &mut std::process::Child) {
    kill_pid(child.id());
    let _ = child.kill();
    let _ = child.wait();
}

/// `kill_tree` for a process held elsewhere (its owner sees the pipes close).
pub fn kill_pid(pid: u32) {
    let mut c = Command::new("taskkill");
    c.args(["/T", "/F", "/PID", &pid.to_string()]).stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null());
    #[cfg(windows)]
    std::os::windows::process::CommandExt::creation_flags(&mut c, 0x0800_0000);
    let _ = c.status();
}

/// `run_timeout` with a working directory and a watcher: about twice a second `tick` gets the output so far
/// and returning false stops the command (and its child processes) with an Err containing "취소".
pub fn run_watch(dir: Option<&std::path::Path>, exe: impl AsRef<std::ffi::OsStr>, args: &[&str], secs: u64, mut tick: impl FnMut(&str) -> bool) -> Result<(), String> {
    static N: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
    let name = exe.as_ref().to_string_lossy().into_owned();
    let log = std::env::temp_dir().join(format!("autovlog-run-{}-{}.log", std::process::id(), N.fetch_add(1, std::sync::atomic::Ordering::Relaxed)));
    let out = std::fs::File::create(&log).map_err(|e| e.to_string())?;
    let err = out.try_clone().map_err(|e| e.to_string())?;
    let mut c = Command::new(exe);
    c.args(args).stdin(std::process::Stdio::null()).stdout(out).stderr(err);
    if let Some(d) = dir {
        c.current_dir(d);
    }
    #[cfg(windows)]
    std::os::windows::process::CommandExt::creation_flags(&mut c, 0x0800_0000);
    let mut child = c.spawn().map_err(|e| format!("{name} 실행 실패: {e}"))?;
    let end = std::time::Instant::now() + std::time::Duration::from_secs(secs);
    let read = || String::from_utf8_lossy(&std::fs::read(&log).unwrap_or_default()).into_owned();
    let r = 'run: {
        for n in 0u64.. {
            if let Some(st) = child.try_wait().map_err(|e| e.to_string())? {
                break 'run if st.success() { Ok(()) } else { Err(format!("{name} 실패: {st} | {}", tail(&failure_lines(&read())))) };
            }
            if std::time::Instant::now() >= end {
                kill_tree(&mut child);
                break 'run Err(format!("{name} {secs}초 초과로 중단"));
            }
            if n % 10 == 9 && !tick(&read()) {
                kill_tree(&mut child);
                break 'run Err(format!("{name} 취소됨"));
            }
            std::thread::sleep(std::time::Duration::from_millis(50));
        }
        unreachable!()
    };
    let _ = std::fs::remove_file(&log);
    r
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stalled_ffmpeg_is_killed() {
        let t = std::time::Instant::now();
        let r = ffmpeg_timeout(&["-v", "error", "-f", "lavfi", "-i", "anullsrc", "-f", "null", "-"], 1);
        assert!(r.unwrap_err().contains("초과") && t.elapsed().as_secs() < 5);
        assert!(ffmpeg_timeout(&["-v", "error", "-f", "lavfi", "-i", "anullsrc", "-t", "0.1", "-f", "null", "-"], 10).is_ok());
    }
}
