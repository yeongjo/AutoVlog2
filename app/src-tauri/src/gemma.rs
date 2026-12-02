//! Gemma scene scoring through llama.cpp's `llama-mtmd-cli` (external command), reusing the model files the
//! original app downloaded (gemma-4-E2B-it-Q4_K_M.gguf + mmproj-BF16.gguf). Off when any piece is missing.
use crate::analysis::Candidate;
use crate::ff::ffmpeg;
use std::path::{Path, PathBuf};
use std::process::Command;

const MODEL: &str = "gemma-4-E2B-it-Q4_K_M.gguf";
const MMPROJ: &str = "mmproj-BF16.gguf";
const PROMPT: &str = "이 장면이 브이로그 하이라이트로 얼마나 좋은지 0부터 10까지 숫자 하나만 답하세요.";

pub struct Setup {
    cli: PathBuf,
    model: PathBuf,
    mmproj: PathBuf,
}

/// `AUTOVLOG_LLAMA_MTMD_CLI` or PATH for the runtime; `autovlog_models` under the app data folders (this app's, and the Flutter app's `<CompanyName>/<ProductName>` from windows/runner/Runner.rc) for the model.
pub fn find() -> Option<Setup> {
    let cli = std::env::var_os("AUTOVLOG_LLAMA_MTMD_CLI").map(PathBuf::from).or_else(|| {
        std::env::split_paths(&std::env::var_os("PATH")?).map(|d| d.join("llama-mtmd-cli.exe")).chain(std::env::split_paths(&std::env::var_os("PATH")?).map(|d| d.join("llama-mtmd-cli"))).find(|p| p.exists())
    })?;
    let roaming = PathBuf::from(std::env::var_os("APPDATA")?);
    ["com.autovlog.app", "com.example/autovlog"].iter().map(|d| roaming.join(d).join("autovlog_models"))
        .find(|d| d.join(MODEL).exists() && d.join(MMPROJ).exists())
        .map(|d| Setup { cli, model: d.join(MODEL), mmproj: d.join(MMPROJ) })
}

/// First number in the answer, as 0..1 (`7` -> 0.7, `8/10` -> 0.8).
pub fn parse_score(answer: &str) -> Option<f64> {
    let n: String = answer.chars().skip_while(|c| !c.is_ascii_digit()).take_while(|c| c.is_ascii_digit() || *c == '.').collect();
    n.parse::<f64>().ok().filter(|v| *v <= 10.0).map(|v| v / 10.0)
}

/// Score of each candidate from the frame at its middle; `None` entries failed individually.
pub fn score(s: &Setup, proxy: &str, cands: &[Candidate], work: &Path) -> Vec<Option<f64>> {
    cands.iter().enumerate().map(|(i, c)| {
        let img = work.join(format!("gemma{i}.jpg"));
        ffmpeg(&["-y", "-v", "error", "-ss", &format!("{:.2}", (c.start + c.end) / 2.0), "-i", proxy, "-frames:v", "1", "-vf", "scale=-2:512", img.to_str()?]).ok()?;
        let mut cmd = Command::new(&s.cli);
        cmd.args(["-m", s.model.to_str()?, "--mmproj", s.mmproj.to_str()?, "--image", img.to_str()?, "-p", PROMPT, "-n", "8", "--temp", "0"]);
        #[cfg(windows)]
        std::os::windows::process::CommandExt::creation_flags(&mut cmd, 0x0800_0000);
        let out = cmd.output().ok()?;
        let _ = std::fs::remove_file(&img);
        parse_score(&String::from_utf8_lossy(&out.stdout))
    }).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_answers() {
        assert_eq!(parse_score("7"), Some(0.7));
        assert_eq!(parse_score("점수는 8/10 입니다"), Some(0.8));
        assert_eq!(parse_score("모르겠어요"), None);
        assert_eq!(parse_score("99"), None);
    }
}
