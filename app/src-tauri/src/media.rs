//! Reads photos and videos of one day and orders them by capture time.
use chrono::{DateTime, Local, NaiveDateTime, TimeZone, Utc};
use crate::{session::norm, sets::{basename, date_key}};
use serde::Serialize;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use walkdir::WalkDir;

#[derive(Serialize, Clone)]
pub struct Media {
    pub id: String,
    pub kind: &'static str, // "photo" | "video"
    pub path: String,
    pub taken_at: String,
    pub duration: f64,
    pub excluded: bool,
}

/// MP4 creation_time is UTC; EXIF is already local. Both end up as local wall-clock time.
pub fn utc_to_local<Tz: TimeZone>(utc: DateTime<Utc>, tz: &Tz) -> NaiveDateTime {
    utc.with_timezone(tz).naive_local()
}

fn mtime(p: &Path) -> NaiveDateTime {
    let t = p.metadata().and_then(|m| m.modified()).ok();
    t.map(|t| utc_to_local(DateTime::<Utc>::from(t), &Local)).unwrap_or_default()
}

pub fn photo_time(p: &Path) -> NaiveDateTime {
    let parse = || {
        let f = std::fs::File::open(p).ok()?;
        let e = exif::Reader::new().read_from_container(&mut std::io::BufReader::new(f)).ok()?;
        let v = e.get_field(exif::Tag::DateTimeOriginal, exif::In::PRIMARY)?.display_value().to_string();
        NaiveDateTime::parse_from_str(&v, "%Y-%m-%d %H:%M:%S").ok()
    };
    parse().unwrap_or_else(|| mtime(p))
}

fn video_info(p: &Path) -> (NaiveDateTime, f64) {
    let j = crate::ff::ffprobe_json(&["-show_entries", "format=duration:format_tags=creation_time", p.to_str().unwrap_or("")])
        .unwrap_or_default();
    let dur = j["format"]["duration"].as_str().and_then(|s| s.parse().ok()).unwrap_or(0.0);
    let t = j["format"]["tags"]["creation_time"].as_str().and_then(|s| DateTime::parse_from_rfc3339(s).ok());
    (t.map(|t| utc_to_local(t.with_timezone(&Utc), &Local)).unwrap_or_else(|| mtime(p)), dur)
}

/// Every file under `folder` (any depth) except the export folder and Sony's video thumbnails (`THMBNL`).
pub fn files(folder: &Path) -> Vec<PathBuf> {
    let skip = |e: &walkdir::DirEntry| e.depth() > 0 && e.file_type().is_dir() && matches!(e.file_name().to_string_lossy().to_lowercase().as_str(), "export" | "thmbnl");
    WalkDir::new(folder).into_iter().filter_entry(|e| !skip(e)).take_while(|_| !crate::ff::stopped()).flatten().filter(|e| e.file_type().is_file()).map(|e| e.into_path()).collect()
}

fn ext(p: &Path) -> String {
    p.extension().and_then(|e| e.to_str()).unwrap_or("").to_lowercase()
}

pub fn is_video(p: &Path) -> bool {
    matches!(ext(p).as_str(), "mp4" | "mov")
}

/// (name, size): what makes two files of one day the same file.
fn stamp(p: &Path) -> (String, u64) {
    (p.file_name().unwrap_or_default().to_string_lossy().to_lowercase(), p.metadata().map_or(0, |m| m.len()))
}

/// The files of each folder, a file stored in several folders of the same date (same name and size) only once. The copy
/// kept is the one in `known` (an edit uses it), else one with a person's stars, else the first folder's. A shot
/// (JPG + RAW) stays together. Within one folder, and between days, equal names are different files: cameras count from 1
/// again and RAWs of one camera are often equally long.
pub fn unique(folders: &[String], known: &[String]) -> Vec<Vec<PathBuf>> {
    let mut seen = HashSet::new();
    let mut all: Vec<Vec<PathBuf>> = folders.iter().map(|f| files(Path::new(f)).into_iter().filter(|p| seen.insert(norm(&p.to_string_lossy()))).collect()).collect();
    if folders.len() < 2 {
        return all;
    }
    let known: HashSet<String> = known.iter().map(|p| norm(p)).collect();
    struct Unit { home: usize, files: Vec<PathBuf>, stamps: Vec<(String, u64)> }
    let mut kept: HashMap<(String, String), Vec<Unit>> = HashMap::new();
    let mut spare: HashSet<PathBuf> = HashSet::new();
    let rank = |u: &Unit| (u.files.iter().any(|p| known.contains(&norm(&p.to_string_lossy()))), crate::rapidraw::read(&u.files).is_some_and(|m| m.rating > 0 || m.rejected), u.files.len());
    for (home, list) in all.iter().enumerate() {
        let day = date_key(&basename(&folders[home]));
        if day.is_empty() { continue; }
        for files in list.iter().filter(|p| is_video(p)).map(|p| vec![p.clone()]).chain(crate::cull::group(list.clone())) {
            let u = Unit { home, stamps: files.iter().map(|p| stamp(p)).collect(), files };
            let stem = u.files[0].file_stem().unwrap_or_default().to_string_lossy().to_lowercase();
            let rivals = kept.entry((day.clone(), stem)).or_default();
            let twin = rivals.iter_mut().find(|k| {
                let mut both = k.stamps.iter().flat_map(|a| u.stamps.iter().filter(move |b| a.0 == b.0).map(move |b| a.1 == b.1)).peekable();
                k.home != home && both.peek().is_some() && both.all(|same| same)
            });
            match twin {
                Some(k) if rank(&u) > rank(k) => spare.extend(std::mem::replace(k, u).files),
                Some(_) => spare.extend(u.files),
                None => rivals.push(u),
            }
        }
    }
    all.iter_mut().for_each(|v| v.retain(|p| !spare.contains(p)));
    all
}

/// Every photo and video of the folders, one list per date in capture order, and whether its photos are the owner's pick:
/// they come from the export folders of that date when there are any. The export folder and Sony's video thumbnails
/// (`THMBNL`) are never read as photos of their own.
pub fn parts(folders: &[String], known: &[String]) -> Vec<(Vec<Media>, bool)> {
    let mut days: Vec<(String, Vec<PathBuf>, Vec<PathBuf>)> = vec![];
    for (folder, files) in folders.iter().zip(unique(folders, known)) {
        let day = Some(date_key(&basename(folder))).filter(|d| !d.is_empty()).unwrap_or_else(|| norm(folder));
        let i = days.iter().position(|d| d.0 == day).unwrap_or_else(|| { days.push((day, vec![], vec![])); days.len() - 1 });
        days[i].1.extend(files);
        days[i].2.extend(crate::photos::export_dir(Path::new(folder)));
    }
    days.into_iter().map(|(_, all, exports)| {
        let mut seen = HashSet::new();
        let picked: Vec<PathBuf> = exports.iter().flat_map(|d| WalkDir::new(d).max_depth(1)).flatten().filter(|e| e.file_type().is_file()).map(|e| e.into_path())
            .filter(|p| exports.len() < 2 || seen.insert(stamp(p))).collect();
        let mut v: Vec<(NaiveDateTime, Media)> = vec![];
        for p in (if exports.is_empty() { &all } else { &picked }).iter().filter(|p| ["jpg", "jpeg", "png"].contains(&ext(p).as_str())) {
            if crate::ff::stopped() { break; }
            let t = photo_time(p);
            v.push((t, mk("photo", p, t, 2.0)));
        }
        for p in all.iter().filter(|p| is_video(p)) {
            if crate::ff::stopped() { break; }
            let (t, d) = video_info(p);
            v.push((t, mk("video", p, t, d)));
        }
        v.sort_by(|a, b| a.0.cmp(&b.0).then_with(|| a.1.path.cmp(&b.1.path)));
        (v.into_iter().map(|x| x.1).collect(), !exports.is_empty())
    }).collect()
}

#[cfg(test)]
pub fn scan(folder: &str) -> Vec<Media> {
    parts(&[folder.to_string()], &[]).remove(0).0
}

fn mk(kind: &'static str, p: &Path, t: NaiveDateTime, duration: f64) -> Media {
    let path = p.to_string_lossy().into_owned();
    Media { excluded: false, id: path.clone(), kind, path, taken_at: t.format("%Y-%m-%d %H:%M:%S").to_string(), duration }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn utc_crossing_midnight_becomes_next_day_kst() {
        let kst = chrono::FixedOffset::east_opt(9 * 3600).unwrap();
        let u = DateTime::parse_from_rfc3339("2026-08-07T15:30:00Z").unwrap().with_timezone(&Utc);
        assert_eq!(utc_to_local(u, &kst).to_string(), "2026-08-08 00:30:00");
    }

    #[test]
    fn one_folder_brings_in_photos_and_videos() {
        let root = std::env::temp_dir().join("autovlog_one_folder_test");
        let _ = std::fs::remove_dir_all(&root);
        let day = root.join("260101");
        for d in ["DCIM/100MSDCF", "PRIVATE/M4ROOT/CLIP", "PRIVATE/M4ROOT/THMBNL"] {
            std::fs::create_dir_all(day.join(d)).unwrap();
        }
        for f in ["a.JPG", "b.png", "DCIM/100MSDCF/c.jpeg", "d.MP4", "PRIVATE/M4ROOT/CLIP/e.mov", "PRIVATE/M4ROOT/THMBNL/eT01.JPG", "f.ARW", "g.txt"] {
            std::fs::write(day.join(f), "x").unwrap();
        }
        let names = |kind: &str| {
            let mut v: Vec<String> = scan(day.to_str().unwrap()).into_iter().filter(|m| m.kind == kind).map(|m| Path::new(&m.path).file_name().unwrap().to_string_lossy().into_owned()).collect();
            v.sort();
            v
        };
        assert_eq!(names("photo"), ["a.JPG", "b.png", "c.jpeg"]);
        assert_eq!(names("video"), ["d.MP4", "e.mov"]);
        // with an export folder, its photos replace the camera photos; videos stay
        std::fs::create_dir_all(day.join("export")).unwrap();
        std::fs::write(day.join("export/x.jpg"), "x").unwrap();
        assert_eq!(names("photo"), ["x.jpg"]);
        assert_eq!(names("video"), ["d.MP4", "e.mov"]);
    }

    #[test]
    fn folders_of_a_set_merge_in_time_order_without_copies() {
        let root = std::env::temp_dir().join(format!("autovlog_set_media_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let put = |f: &str, text: &str, minute: u64| {
            let p = root.join("cam").join(f);
            std::fs::create_dir_all(p.parent().unwrap()).unwrap();
            std::fs::write(&p, text).unwrap();
            let t = std::time::UNIX_EPOCH + std::time::Duration::from_secs(1_790_000_000 + minute * 60);
            std::fs::File::options().write(true).open(&p).unwrap().set_modified(t).unwrap();
        };
        // one day in two folders: C1 stored twice, C2 with the same name but another size, and a shot stored twice
        put("261107/v/C1.MP4", "same", 1);
        put("2026-11-07/C1.MP4", "same", 1);
        put("261107/v/C2.MP4", "one", 4);
        put("2026-11-07/C2.MP4", "other", 2);
        put("261107/a.JPG", "shot", 3);
        put("2026-11-07/a.JPG", "shot", 3);
        put("2026-11-07/a.ARW", "raw", 3);
        // the next day counts from C1 again, equally long: another file
        put("261108/C1.MP4", "same", 90);
        put("261108/b.JPG", "x", 0); // a clock set wrong still sorts by time
        let f = |n: &str| root.join("cam").join(n).to_string_lossy().to_string();
        let folders = [f("261108"), f("261107"), f("2026-11-07")];
        let get = |known: &[String], only: Option<&[String]>| -> Vec<String> {
            crate::photos::material(&folders, known, only).iter().map(|m| m.path.replace('\\', "/").split("/cam/").last().unwrap().to_string()).collect()
        };
        assert_eq!(get(&[], None), ["261108/b.JPG", "261107/v/C1.MP4", "2026-11-07/C2.MP4", "2026-11-07/a.JPG", "261107/v/C2.MP4", "261108/C1.MP4"]);
        // the copy an edit uses stays the one offered; a folder added later brings only its own files
        assert_eq!(get(&[f("2026-11-07/C1.MP4").to_uppercase()], None)[1], "2026-11-07/C1.MP4");
        assert_eq!(get(&[], Some(&[f("261108")])), ["261108/b.JPG", "261108/C1.MP4"]);
        // stars on one copy win over the fuller shot
        std::fs::write(root.join("cam/261107/a.JPG.rrdata"), r#"{"rating":5}"#).unwrap();
        assert_eq!(get(&[], None)[3], "261107/a.JPG");
        // an export folder of either spelling is the whole day's pick, not the next day's
        std::fs::create_dir_all(root.join("export/261107")).unwrap();
        std::fs::write(root.join("export/261107/pick.jpg"), "x").unwrap();
        let photos: Vec<String> = crate::photos::material(&folders, &[], None).into_iter().filter(|m| m.kind == "photo").map(|m| basename(&m.path)).collect();
        assert_eq!(photos, ["b.JPG", "pick.jpg"]);
        // a missing folder leaves the rest
        std::fs::remove_dir_all(root.join("cam/261108")).unwrap();
        assert_eq!(get(&[], None).len(), 4, "three videos and the pick");
        let _ = std::fs::remove_dir_all(&root);
    }
}
