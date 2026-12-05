//! The edit session: one JSON document written by the screen (folders, BGM, cut list with analysis).
//! Written to a temp file and renamed, so a crash mid-save never destroys the previous session.
use serde_json::Value;
use std::path::Path;

pub fn save(file: &Path, json: &str) -> Result<(), String> {
    serde_json::from_str::<Value>(json).map_err(|e| format!("세션 형식 오류: {e}"))?;
    let tmp = file.with_extension("json.tmp");
    std::fs::write(&tmp, json).and_then(|_| std::fs::rename(&tmp, file)).map_err(|e| e.to_string())
}

/// Cuts whose source no longer exists are dropped; None when there is no readable session or nothing is left.
pub fn load(file: &Path) -> Option<String> {
    let mut v: Value = serde_json::from_str(&std::fs::read_to_string(file).ok()?).ok()?;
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
        std::fs::create_dir_all(&d).unwrap();
        let (file, here) = (d.join("session.json"), d.join("a.jpg"));
        std::fs::write(&here, "x").unwrap();
        let doc = serde_json::json!({ "bgm": "m.wav", "bgmStart": 3.2, "cuts": [{ "path": here, "start": 1.5 }, { "path": d.join("gone.mp4"), "start": 0 }] });
        save(&file, &doc.to_string()).unwrap();
        let back: Value = serde_json::from_str(&load(&file).unwrap()).unwrap();
        assert_eq!(back["cuts"].as_array().unwrap().len(), 1);
        assert_eq!(back["cuts"][0]["start"], 1.5);
        assert_eq!(back["bgm"], "m.wav");
        assert_eq!(back["bgmStart"], 3.2);
        assert!(save(&file, "not json").is_err());
        assert_eq!(load(&file).is_some(), true); // the failed save left the old session intact
    }
}
