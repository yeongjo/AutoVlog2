//! Render history (`renders.json`): every MP4 the app rendered, per day folder, with its YouTube link once uploaded,
//! so a render can still be uploaded after the app was closed. A new render deletes the folder's older files;
//! an uploaded one keeps its link (file gone). MP4s in `out/` the history never knew (made by older versions) are
//! taken in once (`keep`: never deleted by a new render): into the folder whose saved edit has the same length, else as
//! `folder: ""`, the menu's "이전 렌더", which an upload moves into the open folder.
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
    /// Imported or batch output. Only the owner deletes it.
    #[serde(default)]
    pub keep: bool,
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

/// The edited folder an unrecorded render belongs to: the only saved edit as long as the file (renders come out within
/// a few hundredths of the cut total). ponytail: an edit changed after its render no longer matches and the file stays
/// under "이전 렌더"; recording the folder in the MP4's metadata would make it exact.
fn owner(duration: f64, projects: &[crate::session::Project]) -> String {
    let hits: Vec<_> = projects.iter().filter(|p| (p.duration - duration).abs() < 0.25).collect();
    if hits.len() == 1 { hits[0].folder.clone() } else { String::new() }
}

/// Takes the `out/` MP4s the history does not know into it (see the top). A file ffprobe cannot read (still being
/// written) is tried again next time.
fn take_in(dir: &Path, l: &mut Vec<Render>) {
    let known: Vec<String> = l.iter().map(|r| norm(&r.file)).collect();
    let mut projects = None;
    for f in std::fs::read_dir(dir.join("out")).into_iter().flatten().flatten().map(|e| e.path()) {
        let file = f.to_string_lossy().to_string();
        if f.extension().is_none_or(|x| x != "mp4") || known.contains(&norm(&file)) {
            continue;
        }
        let probe = crate::ff::ffprobe_json(&["-show_entries", "format=duration", &file]);
        let Some(duration) = probe.ok().and_then(|j| j["format"]["duration"].as_str()?.parse::<f64>().ok()) else { continue };
        let at = std::fs::metadata(&f).and_then(|m| m.modified()).ok()
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map_or(0, |d| d.as_millis() as u64);
        let folder = owner(duration, projects.get_or_insert_with(|| crate::session::recent(dir)));
        l.push(Render { folder, file, at, duration, url: None, gone: false, keep: true });
    }
}

/// The whole history, newest first.
pub fn all(dir: &Path) -> Result<Vec<Render>, String> {
    edit(dir, |l| {
        take_in(dir, l);
        let mut l = l.clone();
        l.sort_by(|a, b| b.at.cmp(&a.at));
        l
    })
}

/// One project's renders (see `sets::keys`) and those of no known folder (`folder: ""`), newest first.
pub fn of(dir: &Path, keys: &[String]) -> Result<Vec<Render>, String> {
    Ok(all(dir)?.into_iter().filter(|r| r.folder.is_empty() || keys.iter().any(|k| norm(&r.folder) == norm(k))).collect())
}

/// The renders of a set that is untied stay as those of no known folder.
pub fn release(dir: &Path, folder: &str) -> Result<(), String> {
    edit(dir, |l| l.iter_mut().filter(|r| norm(&r.folder) == norm(folder)).for_each(|r| { r.folder.clear(); r.keep = true; }))
}

/// Records a finished render and deletes the folder's earlier files. A file that cannot be deleted (open in a player)
/// stays listed and is tried again after the next render.
pub fn add(dir: &Path, new: Render) -> Result<(), String> {
    edit(dir, |l| {
        l.retain(|r| norm(&r.file) != norm(&new.file)); // taken in by a listing while the render was being checked
        for r in l.iter_mut().filter(|r| !new.keep && !r.gone && !r.keep && norm(&r.folder) == norm(&new.folder)) {
            r.gone = std::fs::remove_file(&r.file).is_ok();
        }
        l.retain(|r| !r.gone || r.url.is_some());
        l.push(new);
    })
}

/// The YouTube link of an uploaded render; one of no known folder joins `folder` (the one open).
pub fn uploaded(dir: &Path, file: &str, url: &str, folder: &str) -> Result<(), String> {
    edit(dir, |l| {
        for r in l.iter_mut().filter(|r| norm(&r.file) == norm(file)) {
            r.url = Some(url.into());
            if r.folder.is_empty() {
                r.folder = folder.into();
            }
        }
    })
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
            add(&d, Render { folder: folder.into(), file: f.to_string_lossy().into(), at, duration: 60.0, url: None, gone: false, keep: false }).unwrap();
            f
        };
        let a1 = mk("a1.mp4", r"C:\v\260725", 1);
        uploaded(&d, &a1.to_string_lossy().to_uppercase(), "https://youtu.be/x", "").unwrap();
        let a2 = mk("a2.mp4", r"C:\v\260725", 2);
        let b1 = mk("b1.mp4", r"C:\v\260101", 3);
        let a3 = mk("a3.mp4", "c:/v/260725/", 4);
        // a1 (uploaded) keeps its link without a file, a2 is gone entirely, the other folder is untouched
        let l = of(&d, &[r"C:\v\260725".into()]).unwrap();
        assert_eq!(l.iter().map(|r| (r.at, r.gone, r.url.is_some())).collect::<Vec<_>>(), [(4, false, false), (1, true, true)]);
        assert!(!a1.exists() && !a2.exists() && a3.exists() && b1.exists());
        // a file deleted outside the app drops out; removing deletes file + record
        std::fs::remove_file(&b1).unwrap();
        assert!(of(&d, &[r"C:\v\260101".into()]).unwrap().is_empty());
        remove(&d, &a3.to_string_lossy()).unwrap();
        assert!(!a3.exists());
        assert_eq!(all(&d).unwrap().len(), 1);
        let manual = mk("manual.mp4", "day", 5);
        let batch = d.join("batch.mp4");
        std::fs::write(&batch, "x").unwrap();
        add(&d, Render { folder: "day".into(), file: batch.to_string_lossy().into(), at: 6, duration: 60.0, url: None, gone: false, keep: true }).unwrap();
        assert!(manual.exists() && batch.exists());
        assert_eq!(of(&d, &["day".into()]).unwrap().len(), 2);
    }

    #[test]
    fn unrecorded_out_files_are_taken_in_and_never_cleaned_up() {
        let d = std::env::temp_dir().join("autovlog_renders_old_test");
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(d.join("out")).unwrap();
        std::fs::create_dir_all(d.join("sessions")).unwrap();
        let mp4 = |n: &str, secs: &str| {
            let f = d.join("out").join(n);
            crate::ff::ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "color=c=black:s=64x64:r=10", "-t", secs, "-pix_fmt", "yuv420p", f.to_str().unwrap()]).unwrap();
            f.to_string_lossy().to_string()
        };
        let edit = |folder: &str, end: f64| serde_json::json!({ "folder": folder, "cuts": [{ "kind": "photo", "path": "x.jpg", "start": 0.0, "end": end }] }).to_string();
        std::fs::write(d.join("sessions/a.json"), edit(r"C:\v\a", 2.0)).unwrap();
        std::fs::write(d.join("sessions/b.json"), edit(r"C:\v\b", 4.0)).unwrap();
        let (a, old) = (mp4("a.mp4", "2"), mp4("old.mp4", "3"));
        std::fs::write(d.join("out/half.mp4"), "not yet an mp4").unwrap();
        // a matches folder a's length; old matches nothing; half (unreadable) waits
        let l = of(&d, &[r"C:\v\a".into()]).unwrap();
        let mut got: Vec<_> = l.iter().map(|r| (r.folder.as_str(), r.keep, (r.duration * 10.0).round())).collect();
        got.sort_by(|x, y| x.0.cmp(y.0));
        assert_eq!(got, [("", true, 30.0), (r"C:\v\a", true, 20.0)]);
        // a new render of folder a deletes none of them
        let new = mp4("new.mp4", "1");
        add(&d, Render { folder: r"C:\v\a".into(), file: new.clone(), at: u64::MAX, duration: 1.0, url: None, gone: false, keep: false }).unwrap();
        assert!(Path::new(&a).exists() && Path::new(&old).exists());
        assert_eq!(all(&d).unwrap().iter().filter(|r| r.file == new).count(), 1);
        // uploading the old one moves it into the open folder
        uploaded(&d, &old, "https://youtu.be/y", r"C:\v\b").unwrap();
        assert_eq!(of(&d, &[r"C:\v\b".into()]).unwrap().iter().map(|r| r.file.as_str()).collect::<Vec<_>>(), [old.as_str()]);
    }
}
