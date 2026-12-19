//! Edit plans from a subscription AI CLI the owner is already signed in to (claude, codex, agy): no API key, no
//! per-call billing here. The app writes the usual exchange folder (bundle.json / edit.json / SKILL.md / references),
//! runs the CLI in it non-interactively, then validates the edit.json it wrote. Analysis itself stays local.
use crate::exchange::{self, Brief, Clip, Source};
use std::path::{Path, PathBuf};

/// (id, label) in the order the screen offers them.
pub const ENGINES: [(&str, &str); 3] = [("claude", "Claude"), ("codex", "Codex"), ("agy", "Antigravity")];

/// Models each CLI accepts for `--model` on this PC (checked 2026-12-13: `claude --help` aliases, `~/.codex/models_cache.json`
/// visible slugs, `agy models`). "" = the CLI's own setting (no `--model`). ponytail: fixed list, re-check when a CLI updates.
pub const MODELS: [(&str, &[&str]); 3] = [
    ("claude", &["sonnet", "opus", "fable"]),
    ("codex", &["gpt-6.2-sol", "gpt-6.2-astra", "gpt-6.1-sol", "gpt-6-luna"]),
    ("agy", &["gemini-4-neon-high", "gemini-4-carbon-high", "claude-opus-5-5-high", "claude-sonnet-5-5-medium"]),
];

/// A long edit (many sources, image reading) takes minutes; past this the CLI is stopped.
const TIMEOUT: u64 = 900;

/// Set by the screen's cancel button; the running CLI (and its children) is killed on the next check.
static CANCEL: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

pub fn cancel() {
    CANCEL.store(true, std::sync::atomic::Ordering::Relaxed);
}

/// The CLI's executable on PATH. ponytail: `.exe` only (a `.cmd` shim needs `cmd /c`); codex also ships a codex.exe.
pub fn find(name: &str) -> Option<PathBuf> {
    std::env::split_paths(&std::env::var_os("PATH")?).map(|d| d.join(format!("{name}.exe"))).find(|p| p.is_file())
}

/// Installed engines, as (id, label, models).
pub fn installed() -> Vec<(&'static str, &'static str, &'static [&'static str])> {
    ENGINES.into_iter().filter(|(id, _)| find(id).is_some()).map(|(id, l)| (id, l, MODELS.iter().find(|m| m.0 == id).unwrap().1)).collect()
}

fn prompt(brief: &Brief) -> String {
    let req = brief.request.trim();
    format!(
        "Follow SKILL.md in the current folder: read bundle.json and the reference images, then rewrite edit.json as the cut plan \
         for a vlog of about {:.0} seconds. {}{}A video's referenceImage is its scene sheet: use sceneSeconds for exact cell times, sceneStepSec is null for adaptive sampling, \
         row by row, each cell's yellow number is the second it shows; its analysis.subtitles are in seconds (startSec/endSec) on the same clock. \
         For each video pick its most fun span (a person's reaction or laugh, a line said to its end, the peak of a movement, \
         an action that starts and finishes in one shot) and give a one-line reason in the clip's \"reason\". \
         Spans are 2-3 s; use 4-8 s only for a sentence or more of speech, laughter or a reaction, an action followed from start to finish, \
         or scenery revealed slowly. Never end a span mid-sentence. Photos stay about 1.3 s. \
         Photos share contact sheets: a photo's referenceImage is a photos_sheet_N.jpg grid of up to 12 photos \
         (4 per row, row by row) and its sheetCell is the yellow number in the top-left of its cell. \
         For every video clip that has speech, put the bundle's subtitles inside its range into subtitleText, corrected into natural Korean: \
         fix typos, doubled syllables and broken spacing from context, keep the meaning, do not invent lines. \
         Write only edit.json in this folder; do not ask questions, do not touch other files.",
        brief.target.max(2.0),
        if req.is_empty() { String::new() } else { format!("The owner's request (bundle.json \"request\"): \"{req}\". ") },
        if brief.pinned.is_empty() { "" } else { "Timeline clips marked \"pinned\" in bundle.json are fixed: include each with the same start and duration, in the same relative order. " }
    )
}

/// Non-interactive arguments that let the CLI edit files in `dir` (its working directory) and nothing more.
pub fn args(engine: &str, model: &str, dir: &Path, brief: &Brief) -> Result<Vec<String>, String> {
    if !model.is_empty() && !MODELS.iter().any(|(e, m)| *e == engine && m.contains(&model)) {
        return Err(format!("{engine}에서 쓸 수 없는 모델입니다: {model}"));
    }
    let p = prompt(brief);
    let d = dir.to_string_lossy().into_owned();
    let mut v: Vec<&str> = match engine {
        // stream-json: one line per step, so the screen can show what it is doing
        "claude" => vec!["-p", &p, "--permission-mode", "acceptEdits", "--verbose", "--output-format", "stream-json"],
        "codex" => vec!["exec", "--skip-git-repo-check", "-s", "workspace-write", "-C", &d, &p],
        "agy" => vec!["-p", &p, "--mode", "accept-edits", "--add-dir", &d],
        _ => return Err("알 수 없는 AI".into()),
    };
    if !model.is_empty() {
        let at = (engine == "codex") as usize; // codex takes it after `exec`
        v.splice(at..at, ["--model", model]);
    }
    Ok(v.into_iter().map(String::from).collect())
}

/// One short line about what the CLI is doing: its last output line, a stream-json step shown as its tool or text.
pub fn status(log: &str) -> String {
    let Some(l) = log.lines().map(str::trim).filter(|l| !l.is_empty()).last() else { return String::new() };
    let s = match serde_json::from_str::<serde_json::Value>(l) {
        Ok(v) => match v["message"]["content"].as_array().and_then(|c| c.last()) {
            Some(c) if c["type"] == "tool_use" => format!("{} {}", c["name"].as_str().unwrap_or(""), c["input"]["file_path"].as_str().and_then(|f| Path::new(f).file_name()?.to_str()).unwrap_or("")),
            Some(c) => c["text"].as_str().unwrap_or("").to_string(),
            None => v["type"].as_str().unwrap_or("").to_string(),
        },
        Err(_) => l.to_string(),
    };
    s.trim().chars().take(80).collect()
}

/// Writes the exchange folder under `root`, runs `exe` there and returns the validated clips of its edit.json.
/// `progress` gets the CLI's current step about twice a second; `cancel()` stops it.
pub fn edit_with(exe: &Path, args: impl Fn(&Path) -> Vec<String>, root: &Path, sources: &[Source], timeline: &[Clip], brief: &Brief, secs: u64, mut progress: impl FnMut(&str)) -> Result<Vec<Clip>, String> {
    CANCEL.store(false, std::sync::atomic::Ordering::Relaxed);
    let name = exe.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
    let dir = PathBuf::from(exchange::export(root, &chrono::Local::now().format("%Y%m%d-%H%M%S%.3f").to_string(), sources, timeline, brief)?);
    // Providers tokenize differently. Bound both serialized input and visual references before launching a CLI.
    let bytes = ["bundle.json", "edit.json"].iter().map(|p| dir.join(p).metadata().map(|m| m.len())).collect::<Result<Vec<_>, _>>().map_err(|e| e.to_string())?;
    let images = std::fs::read_dir(&dir).map_err(|e| e.to_string())?.flatten().filter(|e| !matches!(e.path().extension().and_then(|x| x.to_str()), Some("json" | "md"))).count();
    // Approximate text at three UTF-8 bytes/token and reserve 1,024 tokens per sheet.
    let estimated_tokens = bytes.iter().sum::<u64>().div_ceil(3) + 1024 * images as u64;
    if estimated_tokens > 128_000 || images > 64 {
        return Err("AI 입력 한도를 넘었어요. 컷 수를 줄이거나 로컬 편집안을 선택하세요.".into());
    }
    let file = dir.join("edit.json");
    let before = std::fs::read_to_string(&file).map_err(|e| e.to_string())?;
    let a = args(&dir);
    crate::ff::run_watch(Some(&dir), exe, &a.iter().map(String::as_str).collect::<Vec<_>>(), secs, |log| {
        progress(&status(log));
        !CANCEL.load(std::sync::atomic::Ordering::Relaxed)
    }).map_err(|e| {
        if e.contains("초과") { format!("{name}: {}분 안에 끝나지 않아 멈췄습니다", secs / 60) } else if e.contains("취소") { "취소했습니다".into() } else { format!("{name}: {e}") }
    })?;
    let after = std::fs::read_to_string(&file).map_err(|e| e.to_string())?;
    if after == before {
        return Err(format!("{name}가 편집안을 만들지 않았습니다 ({})", dir.display()));
    }
    let pinned: Vec<&Clip> = brief.pinned.iter().filter_map(|&i| timeline.get(i)).collect();
    exchange::import_ai(&after, sources, &pinned).map_err(|e| format!("{name} 편집안 오류: {e}"))
}

pub fn edit(engine: &str, model: &str, root: &Path, sources: &[Source], timeline: &[Clip], brief: &Brief, progress: impl FnMut(&str)) -> Result<Vec<Clip>, String> {
    let label = ENGINES.iter().find(|e| e.0 == engine).ok_or("알 수 없는 AI")?.1;
    let exe = find(engine).ok_or(format!("{label} CLI({engine})가 설치되어 있지 않습니다"))?;
    args(engine, model, Path::new("."), brief)?;
    edit_with(&exe, |d| args(engine, model, d, brief).unwrap(), root, sources, timeline, brief, TIMEOUT, progress)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sources(dir: &Path) -> Vec<Source> {
        let photo = dir.join("p.jpg");
        std::fs::write(&photo, "x").unwrap();
        let s = |path: &Path, kind: &str, duration: f64| Source { path: path.to_string_lossy().into(), kind: kind.into(), taken_at: String::new(), duration, reference: None, speech: vec![], candidates: vec![] };
        vec![s(&photo, "photo", 0.0), s(&dir.join("v.mp4"), "video", 30.0)]
    }

    fn brief(target: f64, request: &str) -> Brief {
        Brief { target, request: request.into(), pinned: vec![] }
    }

    #[test]
    fn each_engine_runs_headless_and_may_only_edit_its_folder() {
        let d = Path::new("C:/x");
        let b = brief(60.0, "");
        let a = args("claude", "", d, &b).unwrap();
        assert_eq!(a[0], "-p");
        assert!(a.windows(2).any(|w| w == ["--permission-mode", "acceptEdits"]) && a.windows(2).any(|w| w == ["--output-format", "stream-json"]));
        assert!(a[1].contains("SKILL.md") && a[1].contains("60 seconds") && a[1].contains("sheetCell") && a[1].contains("subtitleText") && a[1].contains("sceneStepSec") && a[1].contains("reason"));
        assert!(!a[1].contains("request") && !a[1].contains("pinned"), "no request, no mention");
        assert!(args("claude", "", d, &Brief { pinned: vec![0], ..brief(60.0, "") }).unwrap()[1].contains("pinned"));
        assert!(!a.contains(&"--model".to_string()), "default model: no --model");
        let a = args("codex", "", d, &b).unwrap();
        assert!(a.windows(2).any(|w| w == ["-s", "workspace-write"]) && a.windows(2).any(|w| w == ["-C", "C:/x"]));
        assert!(!a.iter().any(|x| x.contains("dangerously")));
        let a = args("agy", "", d, &b).unwrap();
        assert!(a.windows(2).any(|w| w == ["--mode", "accept-edits"]) && !a.iter().any(|x| x.contains("dangerously")));
        assert!(args("gpt", "", d, &b).is_err());
        // detection: something always on PATH is found, a made-up name is not
        assert!(find("cmd").is_some() && find("autovlog-no-such-cli").is_none());
    }

    #[test]
    fn request_length_and_model_reach_the_cli() {
        let d = Path::new("C:/x");
        let b = brief(120.0, " 잔잔하게, 바다 장면 위주 ");
        let a = args("claude", "opus", d, &b).unwrap();
        assert_eq!(&a[..2], ["--model", "opus"]);
        let p = a.iter().find(|x| x.contains("SKILL.md")).unwrap();
        assert!(p.contains("120 seconds") && p.contains("\"잔잔하게, 바다 장면 위주\""), "{p}");
        assert_eq!(&args("codex", "gpt-6.2-sol", d, &b).unwrap()[..3], ["exec", "--model", "gpt-6.2-sol"]);
        assert_eq!(&args("agy", "gemini-4-neon-high", d, &b).unwrap()[..2], ["--model", "gemini-4-neon-high"]);
        assert!(args("claude", "gpt-6.2-sol", d, &b).is_err(), "another CLI's model");
        assert!(args("claude", "--dangerously-skip-permissions", d, &b).is_err());
    }

    #[test]
    fn status_shows_the_current_step() {
        assert_eq!(status("starting\n  reading bundle.json  \n\n"), "reading bundle.json");
        let tool = r#"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Write","input":{"file_path":"C:\\a\\edit.json"}}]}}"#;
        assert_eq!(status(tool), "Write edit.json");
        assert_eq!(status(r#"{"type":"assistant","message":{"content":[{"type":"text","text":"컷을 고르는 중"}]}}"#), "컷을 고르는 중");
        assert_eq!(status(r#"{"type":"system","subtype":"init"}"#), "system");
        assert_eq!(status(""), "");
    }

    // A fake CLI (cmd.exe running a script) stands in for the AI: no real model is called.
    #[test]
    fn fake_cli_edit_lands_and_failures_say_why() {
        let root = std::env::temp_dir().join("autovlog_ai_test");
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        let src = sources(&root);
        let cmd = find("cmd").unwrap();
        // the fake copies a prepared answer over edit.json, as the AI would write it
        let script = |body: String| move |d: &Path| { std::fs::write(d.join("ai.cmd"), &body).unwrap(); vec!["/c".to_string(), d.join("ai.cmd").to_string_lossy().into()] };
        let answer = |start: i64| {
            let j = serde_json::json!({"version": 1, "projectId": exchange::project_id(&src), "clips": [{"sourceId": src[1].path, "startMs": start, "durationMs": 3000, "subtitleText": "맞춤법 고친 자막"}]});
            let f = root.join(format!("answer{start}.json"));
            std::fs::write(&f, j.to_string()).unwrap();
            format!("@copy /y \"{}\" edit.json", f.display())
        };
        let timeline = [Clip { source_id: src[0].path.clone(), start: 0.0, dur: 2.0, subtitle: None, reason: None }];
        let b = brief(30.0, "");
        let huge = brief(30., &"가".repeat(130_000));
        let err = edit_with(&cmd, |_| panic!("must reject before CLI launch"), &root, &src, &timeline, &huge, 30, |_| {}).unwrap_err();
        assert!(err.contains("입력 한도"));
        let clips = edit_with(&cmd, script(answer(5000)), &root, &src, &timeline, &b, 30, |_| {}).unwrap();
        assert_eq!(clips, vec![Clip { source_id: src[1].path.clone(), start: 5.0, dur: 3.0, subtitle: Some("맞춤법 고친 자막".into()), reason: None }]);
        // the CLI ran but left edit.json alone
        assert!(edit_with(&cmd, script("@echo done".into()), &root, &src, &timeline, &b, 30, |_| {}).unwrap_err().contains("만들지 않았습니다"));
        // a range past the video's end becomes the local pick (no candidates here: the first 2.5 s)
        let fixed = edit_with(&cmd, script(answer(29000)), &root, &src, &timeline, &b, 30, |_| {}).unwrap();
        assert_eq!((fixed[0].start, fixed[0].dur, fixed[0].reason.as_deref()), (0.0, 2.5, Some("로컬 후보")));
        // a failing and a hanging CLI
        assert!(edit_with(&cmd, script("@exit /b 3".into()), &root, &src, &timeline, &b, 30, |_| {}).is_err());
        let t = std::time::Instant::now();
        let e = edit_with(&cmd, script("@ping -n 30 127.0.0.1 > nul".into()), &root, &src, &timeline, &b, 1, |_| {}).unwrap_err();
        assert!(e.contains("멈췄습니다") && t.elapsed().as_secs() < 10, "{e}");
        assert!(edit("claude-x", "", &root, &src, &timeline, &b, |_| {}).is_err());
    }

    /// Cancel kills the CLI and what it started: a grandchild that keeps appending to a file must stop.
    #[test]
    fn cancel_stops_the_cli_and_its_children() {
        let root = std::env::temp_dir().join("autovlog_ai_cancel");
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        let src = sources(&root);
        let (cmd, beat) = (find("cmd").unwrap(), root.join("beat.txt"));
        let lp = root.join("loop.cmd");
        std::fs::write(&lp, format!("@echo off\r\n:a\r\necho step>>\"{}\"\r\necho working\r\nping -n 2 127.0.0.1 >nul\r\ngoto a\r\n", beat.display())).unwrap();
        let lp2 = lp.clone();
        let args = move |_: &Path| vec!["/c".to_string(), "cmd".into(), "/c".into(), lp2.to_string_lossy().into()];
        std::thread::spawn(|| { std::thread::sleep(std::time::Duration::from_millis(2500)); cancel(); });
        let mut seen = vec![];
        let t = std::time::Instant::now();
        let e = edit_with(&cmd, args, &root, &src, &[], &brief(30.0, ""), 60, |s| seen.push(s.to_string())).unwrap_err();
        assert!(e.contains("취소") && t.elapsed().as_secs() < 6, "{e}");
        assert!(seen.iter().any(|s| s == "working"), "progress shows the CLI output: {seen:?}");
        let n = std::fs::read_to_string(&beat).unwrap().lines().count();
        std::thread::sleep(std::time::Duration::from_millis(2500));
        assert_eq!(std::fs::read_to_string(&beat).unwrap().lines().count(), n, "grandchild still running");
    }
}
