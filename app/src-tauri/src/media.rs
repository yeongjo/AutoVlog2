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
}

/// MP4 creation_time is UTC; EXIF is already local. Both end up as local wall-clock time.
pub fn utc_to_local<Tz: TimeZone>(utc: DateTime<Utc>, tz: &Tz) -> NaiveDateTime {
    utc.with_timezone(tz).naive_local()
}

fn mtime(p: &Path) -> NaiveDateTime {
    let t = p.metadata().and_then(|m| m.modified()).ok();
    t.map(|t| utc_to_local(DateTime::<Utc>::from(t), &Local)).unwrap_or_default()
}

fn photo_time(p: &Path) -> NaiveDateTime {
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

pub fn scan(photos: &str, videos: &str) -> Vec<Media> {
    let mut v: Vec<(NaiveDateTime, Media)> = vec![];
    let ext = |p: &Path| p.extension().and_then(|e| e.to_str()).unwrap_or("").to_lowercase();
    for e in WalkDir::new(photos).max_depth(1).into_iter().flatten().filter(|e| e.file_type().is_file()) {
        if ["jpg", "jpeg", "png"].contains(&ext(e.path()).as_str()) {
            let t = photo_time(e.path());
            v.push((t, mk("photo", e.path(), t, 2.0)));
        }
    }
    for e in WalkDir::new(videos).into_iter().flatten().filter(|e| e.file_type().is_file()) {
        if ["mp4", "mov"].contains(&ext(e.path()).as_str()) {
            let (t, d) = video_info(e.path());
            v.push((t, mk("video", e.path(), t, d)));
        }
    }
    v.sort_by(|a, b| a.0.cmp(&b.0).then_with(|| a.1.path.cmp(&b.1.path)));
    v.into_iter().map(|x| x.1).collect()
}

fn mk(kind: &'static str, p: &Path, t: NaiveDateTime, duration: f64) -> Media {
    let path = p.to_string_lossy().into_owned();
    Media { id: path.clone(), kind, path, taken_at: t.format("%Y-%m-%d %H:%M:%S").to_string(), duration }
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
}
