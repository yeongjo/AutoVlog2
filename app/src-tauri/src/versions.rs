//! Edit versions: the cut list as it was right before an AI plan, a compared plan or an earlier version replaced it.
//! One file per folder name in `versions/`, newest last, at most MAX per folder. Each entry names its folder, because
//! two folders differing only in punctuation share a file name (as in session.rs).
use crate::session::{file_name, norm, write};
use serde_json::Value;
use std::path::Path;

const MAX: usize = 30;

fn read(file: &Path) -> Result<Vec<Value>, String> {
    let raw = match std::fs::read_to_string(file) {
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(vec![]),
        r => r.map_err(|e| e.to_string())?,
    };
    match serde_json::from_str(&raw) {
        Ok(v) => Ok(v),
        // an unreadable history is put aside, so new versions can still be kept
        Err(_) => std::fs::rename(file, file.with_extension("json.bad")).map(|_| vec![]).map_err(|e| e.to_string()),
    }
}

fn of(v: &Value, folder: &str) -> bool {
    v["folder"].as_str().is_some_and(|f| norm(f) == norm(folder))
}

pub fn list(dir: &Path, folder: &str) -> Result<Vec<Value>, String> {
    Ok(read(&dir.join("versions").join(file_name(folder)))?.into_iter().filter(|v| of(v, folder)).collect())
}

/// Adds `version` ({folder, at, kind, cuts}); one with the same cuts as the latest is not kept twice.
pub fn add(dir: &Path, version: Value) -> Result<(), String> {
    let folder = version["folder"].as_str().filter(|f| !f.trim().is_empty()).ok_or("폴더가 없습니다")?.to_string();
    if !version["cuts"].as_array().is_some_and(|c| !c.is_empty()) {
        return Err("저장할 컷이 없습니다".into());
    }
    let file = dir.join("versions").join(file_name(&folder));
    let mut all = read(&file)?;
    if all.iter().rev().find(|v| of(v, &folder)).is_some_and(|v| v["cuts"] == version["cuts"]) {
        return Ok(());
    }
    all.push(version);
    let mut extra = all.iter().filter(|v| of(v, &folder)).count().saturating_sub(MAX);
    all.retain(|v| {
        let drop = extra > 0 && of(v, &folder);
        extra -= drop as usize;
        !drop
    });
    std::fs::create_dir_all(dir.join("versions")).map_err(|e| e.to_string())?;
    write(&file, &serde_json::to_string(&all).map_err(|e| e.to_string())?)
}

#[test]
fn versions_are_kept_per_folder_capped_and_survive_a_broken_file() {
    let d = std::env::temp_dir().join(format!("av-versions-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    let v = |f: &str, n: usize| serde_json::json!({"folder": f, "at": n, "kind": "AI 적용", "cuts": [{"path": "a", "start": n}]});
    for n in 0..MAX + 5 { add(&d, v("D:/a-b", n)).unwrap(); }
    add(&d, v("D:/a b", 1)).unwrap(); // same file name, another folder
    add(&d, v("d:\\A-B\\", MAX + 4)).unwrap(); // same cuts as the latest of the first folder
    let mine = list(&d, "D:/a-b").unwrap();
    assert_eq!((mine.len(), &mine[0]["at"], &mine[MAX - 1]["at"]), (MAX, &5.into(), &(MAX + 4).into()));
    assert_eq!(list(&d, "D:/a b").unwrap().len(), 1);
    assert!(add(&d, serde_json::json!({"folder": "x", "cuts": []})).is_err());
    let file = d.join("versions").join(file_name("D:/a-b"));
    std::fs::write(&file, "{broken").unwrap();
    add(&d, v("D:/a-b", 1)).unwrap();
    assert_eq!(list(&d, "D:/a-b").unwrap().len(), 1);
    assert!(file.with_extension("json.bad").exists());
    std::fs::remove_dir_all(d).unwrap();
}
