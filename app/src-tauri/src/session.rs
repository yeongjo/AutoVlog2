//! The edit session: one JSON document written by the screen (folder, BGM, cut list with analysis).
//! The latest one is `session.json`; each folder also keeps its own in `sessions/`, so reopening a folder picks up
//! where it was left. Written to a temp file and renamed, so a crash mid-save never destroys the previous session.
use serde_json::Value;
use std::path::{Path, PathBuf};

/// Case and slash differences name the same Windows folder.
pub fn norm(folder: &str) -> String {
    folder.trim().replace('\\', "/").trim_end_matches('/').to_lowercase()
}

/// ponytail: readable name, so two folders differing only in punctuation share a file; `load` checks the folder inside.
pub fn file_name(folder: &str) -> String {
    norm(folder).chars().map(|c| if c.is_alphanumeric() { c } else { '_' }).collect::<String>() + ".json"
}

fn folder_file(dir: &Path, folder: &str) -> PathBuf {
    dir.join("sessions").join(file_name(folder))
}

pub fn write(file: &Path, json: &str) -> Result<(), String> {
    let tmp = file.with_extension("json.tmp");
    std::fs::write(&tmp, json).and_then(|_| std::fs::rename(&tmp, file)).map_err(|e| e.to_string())
}

/// ms since the epoch
pub fn now() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_millis() as u64)
}

/// Writes one folder's (or set's) own file, not the latest session.
pub fn store(dir: &Path, folder: &str, json: &str) -> Result<(), String> {
    std::fs::create_dir_all(dir.join("sessions")).map_err(|e| e.to_string())?;
    write(&folder_file(dir, folder), json)
}

pub fn save(dir: &Path, json: &str) -> Result<(), String> {
    let v = serde_json::from_str::<Value>(json).map_err(|e| format!("세션 형식 오류: {e}"))?;
    write(&dir.join("session.json"), json)?;
    match v["folder"].as_str().filter(|f| !f.trim().is_empty()) {
        Some(f) => store(dir, f, json),
        None => Ok(()),
    }
}

/// The latest session, or with `folder` that folder's own (falling back to the latest when it was that folder,
/// for sessions saved before per-folder files). A source that is gone (an unplugged drive) keeps its cut: the next
/// autosave writes back what is returned here. None when there is no readable session or it has no cuts.
pub fn load(dir: &Path, folder: Option<&str>) -> Option<String> {
    let read = |file: PathBuf| -> Option<Value> { serde_json::from_str(&std::fs::read_to_string(file).ok()?).ok() };
    let v = match folder {
        None => read(dir.join("session.json"))?,
        Some(f) => [folder_file(dir, f), dir.join("session.json")].into_iter().filter_map(read).find(|v| v["folder"].as_str().is_some_and(|g| norm(g) == norm(f)))?,
    };
    v["cuts"].as_array().is_some_and(|c| !c.is_empty()).then(|| v.to_string())
}

/// One card of the start screen.
#[derive(serde::Serialize, Clone, Debug)]
pub struct Project {
    /// a folder or a set's id (sets.rs)
    pub folder: String,
    pub name: String,
    /// the real folders behind it
    pub folders: Vec<String>,
    pub cuts: usize,
    pub duration: f64,
    /// last save, ms since the epoch
    pub modified: u64,
    /// the source folder is gone (every one of a set's)
    pub missing: bool,
    /// the first cut: (photo | video, file to show, second to show for a video's proxy)
    pub thumb: Option<(String, String, f64)>,
    /// its last render's file is still there / one of its renders is on YouTube (filled from the render history)
    pub rendered: bool,
    pub uploaded: bool,
}

/// Every folder edited before, newest save first: the per-folder files, plus `session.json` when its folder has none
/// (sessions saved before per-folder files). A folder whose edit a same-day set took over is listed again only when it
/// was edited on its own since.
pub fn recent(dir: &Path) -> Vec<Project> {
    let files = std::fs::read_dir(dir.join("sessions")).into_iter().flatten().flatten().map(|e| e.path())
        .filter(|p| p.extension().is_some_and(|x| x == "json")).chain([dir.join("session.json")]);
    let sets = crate::sets::all(dir).unwrap_or_default();
    let mut out: Vec<Project> = Vec::new();
    for file in files {
        let Some(v) = std::fs::read_to_string(&file).ok().and_then(|s| serde_json::from_str::<Value>(&s).ok()) else { continue };
        let Some(folder) = v["folder"].as_str().filter(|f| !f.trim().is_empty()) else { continue };
        if out.iter().any(|p| norm(&p.folder) == norm(folder)) {
            continue;
        }
        let cuts = v["cuts"].as_array().cloned().unwrap_or_default();
        let thumb = cuts.first().and_then(|c| match (c["kind"].as_str(), c["analysis"]["proxy"].as_str()) {
            (Some("video"), Some(proxy)) => Some(("video".into(), proxy.into(), c["start"].as_f64().unwrap_or(0.0))),
            (Some("photo"), _) => Some(("photo".into(), c["path"].as_str()?.into(), 0.0)),
            _ => None,
        });
        let modified = std::fs::metadata(&file).and_then(|m| m.modified()).ok()
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map_or(0, |d| d.as_millis() as u64);
        let set = sets.iter().find(|s| s.id == folder);
        let folders = set.map_or_else(|| vec![folder.to_string()], |s| s.folders.clone());
        out.push(Project {
            name: set.map_or_else(|| crate::sets::basename(folder), crate::sets::Set::title),
            missing: !folders.iter().any(|f| Path::new(f).is_dir()),
            folder: folder.into(),
            folders,
            duration: cuts.iter().map(|c| c["end"].as_f64().unwrap_or(0.0) - c["start"].as_f64().unwrap_or(0.0)).sum(),
            cuts: cuts.len(),
            modified,
            thumb,
            rendered: false,
            uploaded: false,
        });
    }
    let taken: Vec<_> = sets.iter().filter(|s| crate::sets::same_day(&s.folders) && out.iter().any(|p| p.folder == s.id)).collect();
    out.retain(|p| !taken.iter().any(|s| p.modified <= s.at && s.folders.iter().any(|f| norm(f) == norm(&p.folder))));
    out.sort_by(|a, b| b.modified.cmp(&a.modified));
    out
}

/// Takes a folder off the start screen: deletes only its saved edit (and `session.json` when that is the same folder).
pub fn forget(dir: &Path, folder: &str) -> Result<(), String> {
    for file in [folder_file(dir, folder), dir.join("session.json")] {
        let same = std::fs::read_to_string(&file).ok().and_then(|s| serde_json::from_str::<Value>(&s).ok())
            .is_some_and(|v| v["folder"].as_str().is_some_and(|g| norm(g) == norm(folder)));
        if same {
            std::fs::remove_file(&file).map_err(|e| e.to_string())?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn roundtrip_keeps_missing_sources_and_rejects_garbage() {
        let d = std::env::temp_dir().join("autovlog_session_test");
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        let here = d.join("a.jpg");
        std::fs::write(&here, "x").unwrap();
        let doc = serde_json::json!({ "bgm": "m.wav", "bgmStart": 3.2, "bgmEnd": 95.5, "folder": d,
            "cuts": [{ "path": d.join("gone.mp4"), "start": 2, "end": 5, "caption": "안녕", "pinned": true }, { "path": here, "start": 1.5 }, { "path": d.join("gone.jpg"), "start": 0 }],
            "excluded": [{ "path": d.join("gone2.mp4"), "analysis": { "proxy": "p.mp4" } }] });
        save(&d, &doc.to_string()).unwrap();
        // open -> autosave -> open again: every cut and pool entry is as it was, with some or all sources gone
        for _ in 0..2 {
            for folder in [None, d.to_str()] {
                let back = load(&d, folder).unwrap();
                assert_eq!(serde_json::from_str::<Value>(&back).unwrap(), doc);
                save(&d, &back).unwrap();
            }
            let _ = std::fs::remove_file(&here);
        }
        assert!(save(&d, "not json").is_err());
        assert!(load(&d, None).is_some()); // the failed save left the old session intact
        save(&d, r#"{"cuts":[]}"#).unwrap();
        assert!(load(&d, None).is_none());
    }

    #[test]
    fn each_folder_comes_back_with_its_own_edit() {
        let d = std::env::temp_dir().join("autovlog_session_folders_test");
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        let (a, b) = (d.join("A"), d.join("B"));
        for f in [&a, &b] {
            std::fs::create_dir_all(f).unwrap();
            std::fs::write(f.join("c.mp4"), "x").unwrap();
        }
        let doc = |f: &Path, start: f64, end: Value| serde_json::json!({ "folder": f, "bgm": "m.mp3", "bgmStart": 0, "bgmEnd": end, "cuts": [{ "path": f.join("c.mp4"), "start": start, "end": start + 4.0 }] }).to_string();
        save(&d, &doc(&a, 21.0, 165.0.into())).unwrap();
        save(&d, &doc(&b, 3.0, Value::Null)).unwrap();
        // reopening A (spelled differently) gives A's cuts and end pin, while the latest session stays B
        let a2 = a.to_str().unwrap().to_uppercase().replace('\\', "/") + "/";
        let back: Value = serde_json::from_str(&load(&d, Some(&a2)).unwrap()).unwrap();
        assert_eq!((back["cuts"][0]["start"].as_f64(), back["bgmEnd"].as_f64()), (Some(21.0), Some(165.0)));
        let latest: Value = serde_json::from_str(&load(&d, None).unwrap()).unwrap();
        assert_eq!(latest["cuts"][0]["start"], 3.0);
        assert!(load(&d, Some(d.join("never").to_str().unwrap())).is_none());
        // a session saved before per-folder files is still found for its own folder
        std::fs::remove_dir_all(d.join("sessions")).unwrap();
        assert!(load(&d, Some(b.to_str().unwrap())).is_some() && load(&d, Some(a.to_str().unwrap())).is_none());
    }

    #[test]
    fn recent_lists_newest_first_and_marks_gone_folders() {
        let d = std::env::temp_dir().join("autovlog_session_recent_test");
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        let (a, gone) = (d.join("260725"), d.join("260101"));
        std::fs::create_dir_all(&a).unwrap();
        let doc = |f: &Path, kind: &str| serde_json::json!({ "folder": f, "cuts": [
            { "kind": kind, "path": f.join("c"), "start": 2.0, "end": 6.0, "analysis": { "proxy": "p.mp4" } },
            { "kind": "photo", "path": f.join("d.jpg"), "start": 0.0, "end": 2.5 }] }).to_string();
        save(&d, &doc(&gone, "photo")).unwrap();
        std::thread::sleep(std::time::Duration::from_millis(20));
        save(&d, &doc(&a, "video")).unwrap(); // session.json is now A too: listed once
        let r = recent(&d);
        assert_eq!(r.iter().map(|p| (Path::new(&p.folder).file_name().unwrap().to_str().unwrap(), p.missing)).collect::<Vec<_>>(), [("260725", false), ("260101", true)]);
        assert_eq!((r[0].cuts, r[0].duration), (2, 6.5));
        assert_eq!(r[0].thumb, Some(("video".into(), "p.mp4".into(), 2.0)));
        assert_eq!(r[1].thumb.as_ref().unwrap().0, "photo");
        // forgetting A removes its file and the latest session (also A), not the folder itself
        forget(&d, a.to_str().unwrap()).unwrap();
        assert_eq!(recent(&d).len(), 1);
        assert!(a.is_dir() && !d.join("session.json").exists());
    }
}

// Never prune a manual edit or replace the last open project during a batch.
pub fn batch(dir: &Path, folder: &str, json: Option<&str>) -> Result<Option<String>, String> {
    let dest = folder_file(dir, folder);
    for file in [&dest, &dir.join("session.json")] {
        let raw = match std::fs::read_to_string(file) {
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => continue,
            result => result.map_err(|e| e.to_string())?,
        };
        let v: Value = serde_json::from_str(&raw).map_err(|e| e.to_string())?;
        if v["folder"].as_str().is_some_and(|f| norm(f) == norm(folder)) {
            if json.is_some() || !v["cuts"].as_array().is_some_and(|cuts| !cuts.is_empty() &&
                cuts.iter().all(|c| c["path"].as_str().is_some_and(|p| Path::new(p).is_file()))) {
                return Err("기존 편집과 원본 파일을 확인해 주세요".into());
            }
            return Ok(Some(raw));
        }
        if file == &dest {
            return Err("다른 프로젝트와 저장 이름이 겹칩니다".into());
        }
    }
    if let Some(raw) = json {
        let v: Value = serde_json::from_str(raw).map_err(|e| e.to_string())?;
        if v["folder"] != folder || !v["cuts"].as_array().is_some_and(|a| !a.is_empty()) {
            return Err("저장할 편집이 없습니다".into());
        }
        std::fs::create_dir_all(dir.join("sessions")).map_err(|e| e.to_string())?;
        let tmp = dest.with_extension(format!("{}.batch.tmp", std::process::id()));
        std::fs::write(&tmp, raw).map_err(|e| e.to_string())?;
        // Publish only if no editor saved this project in the meantime.
        let result = std::fs::hard_link(&tmp, dest);
        let _ = std::fs::remove_file(tmp);
        result.map_err(|e| e.to_string())?;
    }
    Ok(None)
}

#[test]
fn batch_preserves_manual_and_latest() {
    let d = std::env::temp_dir().join(format!("av-batch-{}", std::process::id()));
    std::fs::create_dir_all(&d).unwrap();
    let src = d.join("sample");
    std::fs::write(&src, "test").unwrap();
    let doc = |f: &str| serde_json::json!({"folder":f,"cuts":[{"path":src,"start":3}]}).to_string();
    save(&d, &doc("manual")).unwrap();
    assert!(batch(&d, "manual", Some(&doc("manual"))).is_err());
    batch(&d, "new", Some(&doc("new"))).unwrap();
    assert_eq!(batch(&d, "new", None).unwrap(), Some(doc("new")));
    assert_eq!(load(&d, None), Some(doc("manual")));
    std::fs::remove_file(src).unwrap();
    assert!(batch(&d, "new", None).is_err());
    std::fs::remove_dir_all(d).unwrap();
}
