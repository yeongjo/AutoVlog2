//! Edit plans from a subscription AI CLI the owner is already signed in to (claude, codex, agy): no API key, no
//! per-call billing here. The app writes the usual exchange folder (bundle.json / edit.json / SKILL.md / references),
//! runs the CLI in it non-interactively, then validates the edit.json it wrote. Analysis itself stays local.
use crate::exchange::{self, Clip, Source};
use std::path::{Path, PathBuf};

/// (id, label) in the order the screen offers them.
pub const ENGINES: [(&str, &str); 3] = [("claude", "Claude"), ("codex", "Codex"), ("agy", "Antigravity")];

/// A long edit (many sources, image reading) takes minutes; past this the CLI is stopped.
const TIMEOUT: u64 = 900;

/// The CLI's executable on PATH. ponytail: `.exe` only (a `.cmd` shim needs `cmd /c`); codex also ships a codex.exe.
pub fn find(name: &str) -> Option<PathBuf> {
    std::env::split_paths(&std::env::var_os("PATH")?).map(|d| d.join(format!("{name}.exe"))).find(|p| p.is_file())
}

/// Installed engines, as (id, label).
pub fn installed() -> Vec<(&'static str, &'static str)> {
    ENGINES.into_iter().filter(|(id, _)| find(id).is_some()).collect()
}

fn prompt(target: f64) -> String {
    format!(
        "Follow SKILL.md in the current folder: read bundle.json and the reference images, then rewrite edit.json as the cut plan \
         for a vlog of about {:.0} seconds. For a video, its reference image is a strip of 14 frames evenly spaced over the whole \
         video, left to right. Photos share contact sheets: a photo's referenceImage is a photos_sheet_N.jpg grid of up to 12 photos \
         (4 per row, row by row) and its sheetCell is the yellow number in the top-left of its cell. Write only edit.json in this folder; do not ask questions, do not touch other files.",
        target.max(10.0)
    )
}

/// Non-interactive arguments that let the CLI edit files in `dir` (its working directory) and nothing more.
pub fn args(engine: &str, dir: &Path, target: f64) -> Option<Vec<String>> {
    let p = prompt(target);
    let d = dir.to_string_lossy().into_owned();
    let v: Vec<&str> = match engine {
        "claude" => vec!["-p", &p, "--permission-mode", "acceptEdits"],
        "codex" => vec!["exec", "--skip-git-repo-check", "-s", "workspace-write", "-C", &d, &p],
        "agy" => vec!["-p", &p, "--mode", "accept-edits", "--add-dir", &d],
        _ => return None,
    };
    Some(v.into_iter().map(String::from).collect())
}

/// Writes the exchange folder under `root`, runs `exe` there and returns the validated clips of its edit.json.
pub fn edit_with(exe: &Path, args: impl Fn(&Path) -> Vec<String>, root: &Path, sources: &[Source], timeline: &[Clip], target: f64, secs: u64) -> Result<Vec<Clip>, String> {
    let name = exe.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
    let dir = PathBuf::from(exchange::export(root, &chrono::Local::now().format("%Y%m%d-%H%M%S").to_string(), sources, timeline, target)?);
    let file = dir.join("edit.json");
    let before = std::fs::read_to_string(&file).map_err(|e| e.to_string())?;
    let a = args(&dir);
    crate::ff::run_timeout_in(Some(&dir), exe, &a.iter().map(String::as_str).collect::<Vec<_>>(), secs).map_err(|e| {
        if e.contains("초과") { format!("{name}: {}분 안에 끝나지 않아 멈췄습니다", secs / 60) } else { format!("{name}: {e}") }
    })?;
    let after = std::fs::read_to_string(&file).map_err(|e| e.to_string())?;
    if after == before {
        return Err(format!("{name}가 편집안을 만들지 않았습니다 ({})", dir.display()));
    }
    exchange::import(&after, sources).map_err(|e| format!("{name} 편집안 오류: {e}"))
}

pub fn edit(engine: &str, root: &Path, sources: &[Source], timeline: &[Clip], target: f64) -> Result<Vec<Clip>, String> {
    let label = ENGINES.iter().find(|e| e.0 == engine).ok_or("알 수 없는 AI")?.1;
    let exe = find(engine).ok_or(format!("{label} CLI({engine})가 설치되어 있지 않습니다"))?;
    edit_with(&exe, |d| args(engine, d, target).unwrap(), root, sources, timeline, target, TIMEOUT)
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

    #[test]
    fn each_engine_runs_headless_and_may_only_edit_its_folder() {
        let d = Path::new("C:/x");
        let a = args("claude", d, 60.0).unwrap();
        assert_eq!((a[0].as_str(), &a[2..]), ("-p", &["--permission-mode".to_string(), "acceptEdits".into()][..]));
        assert!(a[1].contains("SKILL.md") && a[1].contains("60 seconds") && a[1].contains("sheetCell"));
        let a = args("codex", d, 60.0).unwrap();
        assert!(a.windows(2).any(|w| w == ["-s", "workspace-write"]) && a.windows(2).any(|w| w == ["-C", "C:/x"]));
        assert!(!a.iter().any(|x| x.contains("dangerously")));
        let a = args("agy", d, 60.0).unwrap();
        assert!(a.windows(2).any(|w| w == ["--mode", "accept-edits"]) && !a.iter().any(|x| x.contains("dangerously")));
        assert!(args("gpt", d, 60.0).is_none());
        // detection: something always on PATH is found, a made-up name is not
        assert!(find("cmd").is_some() && find("autovlog-no-such-cli").is_none());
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
            let j = serde_json::json!({"version": 1, "projectId": exchange::project_id(&src), "clips": [{"sourceId": src[1].path, "startMs": start, "durationMs": 3000}]});
            let f = root.join(format!("answer{start}.json"));
            std::fs::write(&f, j.to_string()).unwrap();
            format!("@copy /y \"{}\" edit.json", f.display())
        };
        let timeline = [Clip { source_id: src[0].path.clone(), start: 0.0, dur: 2.0, subtitle: None }];
        let clips = edit_with(&cmd, script(answer(5000)), &root, &src, &timeline, 30.0, 30).unwrap();
        assert_eq!(clips, vec![Clip { source_id: src[1].path.clone(), start: 5.0, dur: 3.0, subtitle: None }]);
        // the CLI ran but left edit.json alone
        assert!(edit_with(&cmd, script("@echo done".into()), &root, &src, &timeline, 30.0, 30).unwrap_err().contains("만들지 않았습니다"));
        // a range past the video's end is refused by the importer
        assert!(edit_with(&cmd, script(answer(29000)), &root, &src, &timeline, 30.0, 30).unwrap_err().contains("편집안 오류"));
        // a failing and a hanging CLI
        assert!(edit_with(&cmd, script("@exit /b 3".into()), &root, &src, &timeline, 30.0, 30).is_err());
        let t = std::time::Instant::now();
        let e = edit_with(&cmd, script("@ping -n 30 127.0.0.1 > nul".into()), &root, &src, &timeline, 30.0, 1).unwrap_err();
        assert!(e.contains("멈췄습니다") && t.elapsed().as_secs() < 10, "{e}");
        assert!(edit("claude-x", &root, &src, &timeline, 30.0).is_err());
    }
}
