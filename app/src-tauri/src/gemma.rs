//! Gemma scene scoring through llama.cpp's `llama-cli` (external command; it takes `--image` since llama.cpp b12927, whose `llama-mtmd-cli` crashes at start on Windows), reusing the model files the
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

/// Runtime: `AUTOVLOG_LLAMA_CLI`, else `%LOCALAPPDATA%\AutoVlog\llama`, else PATH. Model: `%LOCALAPPDATA%\AutoVlog\models`.
pub fn find() -> Option<Setup> {
    let root = crate::ff::tools_dir()?;
    let on_path = || std::env::split_paths(&std::env::var_os("PATH")?).map(|d| d.join("llama-cli.exe")).find(|p| p.exists());
    let cli = std::env::var_os("AUTOVLOG_LLAMA_CLI").map(PathBuf::from).or_else(|| Some(root.join("llama/llama-cli.exe")).filter(|p| p.exists())).or_else(on_path)?;
    let d = root.join("models");
    (d.join(MODEL).exists() && d.join(MMPROJ).exists()).then(|| Setup { cli, model: d.join(MODEL), mmproj: d.join(MMPROJ) })
}

/// llama-cli prints a banner, then `> <prompt>`, the reply, and a `[ Prompt: ..` stats line; keep only the reply
/// (the echoed prompt itself contains the digits 0 and 10).
fn answer(stdout: &str) -> String {
    let lines: Vec<&str> = stdout.lines().collect();
    let from = lines.iter().rposition(|l| l.starts_with('>')).map_or(0, |i| i + 1);
    lines[from..].iter().take_while(|l| !l.starts_with("[ Prompt")).copied().collect::<Vec<_>>().join("\n")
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
        cmd.args(["-m", s.model.to_str()?, "--mmproj", s.mmproj.to_str()?, "--image", img.to_str()?, "-p", PROMPT, "-n", "8", "--temp", "0", "-st", "-rea", "off", "--simple-io", "-co", "off", "--log-disable"]);
        #[cfg(windows)]
        std::os::windows::process::CommandExt::creation_flags(&mut cmd, 0x0800_0000);
        let out = cmd.output().ok()?;
        let _ = std::fs::remove_file(&img);
        parse_score(&answer(&String::from_utf8_lossy(&out.stdout)))
    }).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn answer_skips_banner_and_echoed_prompt() {
        let out = "Loading model...\r\n> 0부터 10까지 숫자 하나만 답하세요.\r\n5\r\n\r\n[ Prompt: 112.8 t/s ]\r\n\r\nExiting...";
        assert_eq!(parse_score(&answer(out)), Some(0.5));
    }

    #[test]
    fn parses_answers() {
        assert_eq!(parse_score("7"), Some(0.7));
        assert_eq!(parse_score("점수는 8/10 입니다"), Some(0.8));
        assert_eq!(parse_score("모르겠어요"), None);
        assert_eq!(parse_score("99"), None);
    }

    /// Real run: `cargo test gemma_real -- --ignored --nocapture` (needs the tools in %LOCALAPPDATA%\AutoVlog and a cached analysis).
    #[test]
    #[ignore]
    fn gemma_real() {
        let g = find().expect("llama-cli/model missing");
        let cache = std::path::PathBuf::from(std::env::var("APPDATA").unwrap()).join("com.autovlog.app/cache");
        let a: crate::analysis::Analysis = std::fs::read_dir(&cache).unwrap().filter_map(|e| e.ok()).filter(|e| e.file_name().to_string_lossy().len() == 21 && e.path().extension().is_some_and(|x| x == "json"))
            .filter_map(|e| serde_json::from_str::<crate::analysis::Analysis>(&std::fs::read_to_string(e.path()).ok()?).ok()).max_by_key(|a| a.candidates.len()).expect("no cached analysis");
        let work = std::env::temp_dir();
        let sc = score(&g, &a.proxy, &a.candidates, &work);
        for (c, d) in a.candidates.iter().zip(&sc) { println!("{:.1}-{:.1}s base {:.2} gemma {:?}", c.start, c.end, c.score, d); }
        assert!(sc.iter().any(|d| d.is_some()));
    }
}
