//! Reads photos and videos of one day and orders them by capture time.
use chrono::{DateTime, Local, NaiveDateTime, TimeZone, Utc};
use serde::Serialize;
use std::path::Path;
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
pub fn files(folder: &Path) -> Vec<std::path::PathBuf> {
    let skip = |e: &walkdir::DirEntry| e.depth() > 0 && e.file_type().is_dir() && matches!(e.file_name().to_string_lossy().to_lowercase().as_str(), "export" | "thmbnl");
    WalkDir::new(folder).into_iter().filter_entry(|e| !skip(e)).flatten().filter(|e| e.file_type().is_file()).map(|e| e.into_path()).collect()
}

/// Every photo and video under `folder` (any depth), in capture order.
/// Photos come from the day's export folder when there is one (the owner's pick); the export folder and
/// Sony's video thumbnails (`THMBNL`) are never read as photos of their own.
pub fn scan(folder: &str) -> Vec<Media> {
    let mut v: Vec<(NaiveDateTime, Media)> = vec![];
    let ext = |p: &Path| p.extension().and_then(|e| e.to_str()).unwrap_or("").to_lowercase();
    let all = files(Path::new(folder));
    let export = crate::photos::export_dir(Path::new(folder));
    let photos = match &export {
        Some(d) => WalkDir::new(d).max_depth(1).into_iter().flatten().filter(|e| e.file_type().is_file()).map(|e| e.into_path()).collect(),
        None => all.clone(),
    };
    for p in photos.iter().filter(|p| ["jpg", "jpeg", "png"].contains(&ext(p).as_str())) {
        let t = photo_time(p);
        v.push((t, mk("photo", p, t, 2.0)));
    }
    for p in all.iter().filter(|p| ["mp4", "mov"].contains(&ext(p).as_str())) {
        let (t, d) = video_info(p);
        v.push((t, mk("video", p, t, d)));
    }
    v.sort_by(|a, b| a.0.cmp(&b.0).then_with(|| a.1.path.cmp(&b.1.path)));
    v.into_iter().map(|x| x.1).collect()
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
}
