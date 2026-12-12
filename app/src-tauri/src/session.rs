//! The edit session: one JSON document written by the screen (folder, BGM, cut list with analysis).
//! The latest one is `session.json`; each folder also keeps its own in `sessions/`, so reopening a folder picks up
//! where it was left. Written to a temp file and renamed, so a crash mid-save never destroys the previous session.
use serde_json::Value;
use std::path::{Path, PathBuf};

/// Case and slash differences name the same Windows folder.
fn norm(folder: &str) -> String {
    folder.trim().replace('\\', "/").trim_end_matches('/').to_lowercase()
}

/// ponytail: readable name, so two folders differing only in punctuation share a file; `load` checks the folder inside.
fn folder_file(dir: &Path, folder: &str) -> PathBuf {
    dir.join("sessions").join(norm(folder).chars().map(|c| if c.is_alphanumeric() { c } else { '_' }).collect::<String>() + ".json")
}

fn write(file: &Path, json: &str) -> Result<(), String> {
    let tmp = file.with_extension("json.tmp");
    std::fs::write(&tmp, json).and_then(|_| std::fs::rename(&tmp, file)).map_err(|e| e.to_string())
}

pub fn save(dir: &Path, json: &str) -> Result<(), String> {
    let v = serde_json::from_str::<Value>(json).map_err(|e| format!("세션 형식 오류: {e}"))?;
    write(&dir.join("session.json"), json)?;
    match v["folder"].as_str().filter(|f| !f.trim().is_empty()) {
        Some(f) => {
            std::fs::create_dir_all(dir.join("sessions")).map_err(|e| e.to_string())?;
            write(&folder_file(dir, f), json)
        }
        None => Ok(()),
    }
}

/// The latest session, or with `folder` that folder's own (falling back to the latest when it was that folder,
/// for sessions saved before per-folder files). Cuts whose source no longer exists are dropped; None when there is
/// no readable session or nothing is left.
pub fn load(dir: &Path, folder: Option<&str>) -> Option<String> {
    let read = |file: PathBuf| -> Option<Value> { serde_json::from_str(&std::fs::read_to_string(file).ok()?).ok() };
    let mut v = match folder {
        None => read(dir.join("session.json"))?,
        Some(f) => [folder_file(dir, f), dir.join("session.json")].into_iter().filter_map(read).find(|v| v["folder"].as_str().is_some_and(|g| norm(g) == norm(f)))?,
    };
    let cuts = v.get_mut("cuts")?.as_array_mut()?;
    cuts.retain(|c| c["path"].as_str().is_some_and(|p| Path::new(p).exists()));
    (!cuts.is_empty()).then(|| v.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn roundtrip_drops_missing_sources_and_rejects_garbage() {
        let d = std::env::temp_dir().join("autovlog_session_test");
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        let here = d.join("a.jpg");
        std::fs::write(&here, "x").unwrap();
        let doc = serde_json::json!({ "bgm": "m.wav", "bgmStart": 3.2, "bgmEnd": 95.5, "cuts": [{ "path": here, "start": 1.5 }, { "path": d.join("gone.mp4"), "start": 0 }] });
        save(&d, &doc.to_string()).unwrap();
        let back: Value = serde_json::from_str(&load(&d, None).unwrap()).unwrap();
        assert_eq!(back["cuts"].as_array().unwrap().len(), 1);
        assert_eq!(back["cuts"][0]["start"], 1.5);
        assert_eq!(back["bgm"], "m.wav");
        assert_eq!(back["bgmStart"], 3.2);
        assert_eq!(back["bgmEnd"], 95.5);
        assert!(save(&d, "not json").is_err());
        assert_eq!(load(&d, None).is_some(), true); // the failed save left the old session intact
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
}
