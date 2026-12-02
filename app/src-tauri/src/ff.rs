//! ffmpeg / ffprobe as external commands.
use std::process::{Command, Output};

fn cmd(exe: &str, args: &[String]) -> Result<Output, String> {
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
