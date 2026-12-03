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

/// ffmpeg that is killed after `secs` (an `apad` chain was seen to stall on sources whose audio starts late); Err on timeout or failure.
pub fn ffmpeg_timeout(args: &[&str], secs: u64) -> Result<(), String> {
    let mut c = Command::new("ffmpeg");
    c.args(args).stdin(std::process::Stdio::null()).stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null());
    #[cfg(windows)]
    std::os::windows::process::CommandExt::creation_flags(&mut c, 0x0800_0000);
    let mut child = c.spawn().map_err(|e| format!("ffmpeg 실행 실패: {e}"))?;
    let end = std::time::Instant::now() + std::time::Duration::from_secs(secs);
    loop {
        if let Some(st) = child.try_wait().map_err(|e| e.to_string())? {
            return if st.success() { Ok(()) } else { Err(format!("ffmpeg 실패: {st}")) };
        }
        if std::time::Instant::now() >= end {
            let _ = child.kill();
            let _ = child.wait();
            return Err(format!("ffmpeg {secs}초 초과로 중단"));
        }
        std::thread::sleep(std::time::Duration::from_millis(50));
    }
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
