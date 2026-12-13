//! Render history (`renders.json`): every MP4 the app rendered, per day folder, with its YouTube link once uploaded,
//! so a render can still be uploaded after the app was closed. A new render deletes the folder's older files;
//! an uploaded one keeps its link (file gone). Files in `out/` the history never knew (older versions) are left alone.
use crate::session::norm;
use serde::{Deserialize, Serialize};
use std::path::Path;

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Render {
    pub folder: String,
    pub file: String,
    /// when it was rendered, ms since the epoch
    pub at: u64,
    pub duration: f64,
    #[serde(default)]
    pub url: Option<String>,
    /// the file was deleted; only the link is left
    #[serde(default)]
    pub gone: bool,
}

static LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

/// Reads the history, drops what no longer exists on disk (keeping the link of an uploaded one), applies `f`, saves.
fn edit<T>(dir: &Path, f: impl FnOnce(&mut Vec<Render>) -> T) -> Result<T, String> {
    let _g = LOCK.lock().map_err(|e| e.to_string())?;
    let file = dir.join("renders.json");
    let mut list: Vec<Render> = std::fs::read_to_string(&file).ok().and_then(|s| serde_json::from_str(&s).ok()).unwrap_or_default();
    list.retain_mut(|r| {
        r.gone |= !Path::new(&r.file).exists();
        !r.gone || r.url.is_some()
    });
    let out = f(&mut list);
    let tmp = file.with_extension("json.tmp");
    std::fs::write(&tmp, serde_json::to_string(&list).unwrap()).and_then(|_| std::fs::rename(&tmp, &file)).map_err(|e| e.to_string())?;
    Ok(out)
}

/// The whole history, newest first.
pub fn all(dir: &Path) -> Result<Vec<Render>, String> {
    edit(dir, |l| {
        let mut l = l.clone();
        l.sort_by(|a, b| b.at.cmp(&a.at));
        l
    })
}

/// One folder's renders, newest first.
pub fn of(dir: &Path, folder: &str) -> Result<Vec<Render>, String> {
    Ok(all(dir)?.into_iter().filter(|r| norm(&r.folder) == norm(folder)).collect())
}

/// Records a finished render and deletes the folder's earlier files. A file that cannot be deleted (open in a player)
/// stays listed and is tried again after the next render.
pub fn add(dir: &Path, new: Render) -> Result<(), String> {
    edit(dir, |l| {
        for r in l.iter_mut().filter(|r| !r.gone && norm(&r.folder) == norm(&new.folder)) {
            r.gone = std::fs::remove_file(&r.file).is_ok();
        }
        l.retain(|r| !r.gone || r.url.is_some());
        l.push(new);
    })
}

/// The YouTube link of an uploaded render.
pub fn uploaded(dir: &Path, file: &str, url: &str) -> Result<(), String> {
    edit(dir, |l| l.iter_mut().filter(|r| norm(&r.file) == norm(file)).for_each(|r| r.url = Some(url.into())))
}

/// Deletes a render's file (if still there) and its record.
pub fn remove(dir: &Path, file: &str) -> Result<(), String> {
    edit(dir, |l| {
        let Some(i) = l.iter().position(|r| norm(&r.file) == norm(file)) else { return Ok(()) };
        if !l[i].gone {
            std::fs::remove_file(&l[i].file).map_err(|e| format!("지우지 못했어요 (재생 중인지 확인): {e}"))?;
        }
        l.remove(i);
        Ok(())
    })?
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_new_render_keeps_only_the_last_file_and_uploaded_links() {
        let d = std::env::temp_dir().join("autovlog_renders_test");
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        let mk = |n: &str, folder: &str, at: u64| {
            let f = d.join(n);
            std::fs::write(&f, "x").unwrap();
            add(&d, Render { folder: folder.into(), file: f.to_string_lossy().into(), at, duration: 60.0, url: None, gone: false }).unwrap();
            f
        };
        let a1 = mk("a1.mp4", r"C:\v\260725", 1);
        uploaded(&d, &a1.to_string_lossy().to_uppercase(), "https://youtu.be/x").unwrap();
        let a2 = mk("a2.mp4", r"C:\v\260725", 2);
        let b1 = mk("b1.mp4", r"C:\v\260101", 3);
        let a3 = mk("a3.mp4", "c:/v/260725/", 4);
        // a1 (uploaded) keeps its link without a file, a2 is gone entirely, the other folder is untouched
        let l = of(&d, r"C:\v\260725").unwrap();
        assert_eq!(l.iter().map(|r| (r.at, r.gone, r.url.is_some())).collect::<Vec<_>>(), [(4, false, false), (1, true, true)]);
        assert!(!a1.exists() && !a2.exists() && a3.exists() && b1.exists());
        // a file deleted outside the app drops out; removing deletes file + record
        std::fs::remove_file(&b1).unwrap();
        assert!(of(&d, r"C:\v\260101").unwrap().is_empty());
        remove(&d, &a3.to_string_lossy()).unwrap();
        assert!(!a3.exists());
        assert_eq!(all(&d).unwrap().len(), 1);
    }
}
