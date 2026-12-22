//! The start screen's shooting folders: every day folder under a registered root (e.g. `Pictures/cam`) with what is
//! in it and whether it still wants an edit. Only names, sizes, times, MP4 headers and sidecars are read (no proxies,
//! no scores), so the list comes up in seconds; video lengths are cached in app data `overview.json`. Folders of one date
//! (`261107` + `2026-11-07`) are one row, and a file stored in both counts once.
use crate::{analysis::cache_key, renders::Render, session::{norm, Project}, sets::{self, basename, date_key, Set}};
use serde::Serialize;
use std::collections::BTreeMap;
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::time::SystemTime;

#[derive(Serialize, Debug)]
pub struct Day {
    /// the first of `folders`: what the row is known by
    pub folder: String,
    pub folders: Vec<String>,
    /// the set to open instead of the folders, and its name when it spans several days
    pub set: Option<String>,
    pub bundle: Option<String>,
    pub name: String,
    pub videos: usize,
    pub seconds: f64,
    /// shots (`DSC1.JPG` + `DSC1.ARW` = one), and those a person gave 5 stars in the sidecars
    pub photos: usize,
    pub five: usize,
    /// "none" | "editing" | "rendered" | "uploaded"
    pub state: &'static str,
    /// has videos or 5-star photos and no render, or files/stars changed after the last render
    pub todo: bool,
    /// the file the thumbnail is made from (a 5-star photo, else the first photo, else the first video)
    pub cover: Option<String>,
}

/// The "편집할 것 있음" rule. `changed` and `rendered` are ms since the epoch.
pub fn needs_edit(videos: usize, five: usize, rendered: Option<u64>, changed: u64) -> bool {
    (videos > 0 || five > 0) && rendered.is_none_or(|r| changed > r)
}

fn ms(t: SystemTime) -> u64 {
    t.duration_since(SystemTime::UNIX_EPOCH).map_or(0, |d| d.as_millis() as u64)
}

/// (body start, body end) of the first `name` box between `start` and `end`.
fn find_box(f: &mut std::fs::File, mut pos: u64, end: u64, name: &[u8; 4]) -> Option<(u64, u64)> {
    while pos + 8 <= end {
        let mut h = [0u8; 16];
        f.seek(SeekFrom::Start(pos)).ok()?;
        f.read_exact(&mut h[..8]).ok()?;
        let (mut size, mut head) = (u32::from_be_bytes(h[..4].try_into().ok()?) as u64, 8);
        if size == 1 {
            f.read_exact(&mut h[8..]).ok()?;
            (size, head) = (u64::from_be_bytes(h[8..].try_into().ok()?), 16);
        } else if size == 0 {
            size = end - pos;
        }
        if size < head {
            return None;
        }
        if &h[4..8] == name {
            return Some((pos + head, pos + size));
        }
        pos += size;
    }
    None
}

/// Length of an MP4/MOV from its `moov/mvhd` header: a few small reads, where ffprobe takes ~0.2 s a file.
pub fn mp4_seconds(p: &Path) -> Option<f64> {
    let mut f = std::fs::File::open(p).ok()?;
    let len = f.metadata().ok()?.len();
    let (moov, moov_end) = find_box(&mut f, 0, len, b"moov")?;
    let (mvhd, _) = find_box(&mut f, moov, moov_end, b"mvhd")?;
    let mut b = [0u8; 32];
    f.seek(SeekFrom::Start(mvhd)).ok()?;
    f.read_exact(&mut b).ok()?;
    let (scale, dur) = if b[0] == 1 {
        (u32::from_be_bytes(b[20..24].try_into().ok()?), u64::from_be_bytes(b[24..32].try_into().ok()?))
    } else {
        (u32::from_be_bytes(b[12..16].try_into().ok()?), u32::from_be_bytes(b[16..20].try_into().ok()?) as u64)
    };
    (scale > 0).then(|| dur as f64 / scale as f64)
}

fn video_seconds(p: &Path, cache: &BTreeMap<String, f64>, fresh: &mut BTreeMap<String, f64>) -> f64 {
    let key = cache_key(&p.to_string_lossy());
    let s = cache.get(&key).copied().or_else(|| mp4_seconds(p)).unwrap_or_else(|| {
        let j = crate::ff::ffprobe_json(&["-show_entries", "format=duration", &p.to_string_lossy()]).unwrap_or_default();
        j["format"]["duration"].as_str().and_then(|s| s.parse().ok()).unwrap_or(0.0)
    });
    fresh.insert(key, s);
    s
}

fn ext(p: &Path) -> String {
    p.extension().and_then(|e| e.to_str()).unwrap_or("").to_lowercase()
}

/// One date's folders, without their edit state.
fn read_day(folders: Vec<String>, cache: &BTreeMap<String, f64>, fresh: &mut BTreeMap<String, f64>) -> (Day, u64) {
    let files = crate::media::unique(&folders, &[]).concat();
    let mut changed = 0;
    let (mut videos, mut seconds) = (vec![], 0.0);
    for p in &files {
        let x = ext(p);
        let video = crate::media::is_video(p);
        if video || matches!(x.as_str(), "xmp" | "rrdata") || crate::cull::is_photo(p) {
            // created = when it was copied in (a copy keeps the camera's modified time)
            let m = p.metadata().ok();
            let t = m.iter().flat_map(|m| [m.modified().ok(), m.created().ok()]).flatten().map(ms).max().unwrap_or(0);
            changed = changed.max(t);
        }
        if video {
            seconds += video_seconds(p, cache, fresh);
            videos.push(p);
        }
    }
    let shots = crate::cull::group(files.clone());
    let five: Vec<&Vec<PathBuf>> = shots.iter().filter(|s| crate::rapidraw::read(s).is_some_and(|m| m.rating == 5 && !m.rejected)).collect();
    let cover = five.iter().copied().chain(&shots).find_map(|s| crate::cull::picture(s)).or(videos.first().copied());
    let day = Day {
        folder: folders[0].clone(),
        name: sets::label(&folders),
        folders,
        set: None,
        bundle: None,
        videos: videos.len(),
        seconds,
        photos: shots.len(),
        five: five.len(),
        state: "none",
        todo: false,
        cover: cover.map(|p| p.to_string_lossy().into()),
    };
    (day, changed)
}

/// Every day folder right under `root`, newest first, with its edit state from the saved edits and render history: those of
/// the set it belongs to, else its own. `data` holds the duration cache. Err only when the root itself is gone (an unplugged drive).
pub fn list(root: &Path, data: &Path, projects: &[Project], sets: &[Set], history: &[Render]) -> Result<Vec<Day>, String> {
    let dirs = std::fs::read_dir(root).map_err(|_| format!("촬영 폴더를 찾을 수 없어요: {}", root.display()))?;
    let file = data.join("overview.json");
    let cache: BTreeMap<String, f64> = std::fs::read_to_string(&file).ok().and_then(|s| serde_json::from_str(&s).ok()).unwrap_or_default();
    let mut fresh = BTreeMap::new();
    let mut out = vec![];
    let mut rows: BTreeMap<(String, String), Vec<String>> = BTreeMap::new();
    for d in dirs.flatten().map(|e| e.path()).filter(|p| p.is_dir()) {
        let folder = d.to_string_lossy().to_string();
        let name = basename(&folder);
        if name.eq_ignore_ascii_case("export") {
            continue; // `<root>/export/<날짜>` holds the exported 5-star JPGs
        }
        let day = date_key(&name);
        let other = if day.is_empty() { name } else { String::new() };
        rows.entry((day, other)).or_default().push(folder);
    }
    for mut folders in rows.into_values() {
        folders.sort();
        let (mut day, changed) = read_day(folders, &cache, &mut fresh);
        // the latest set over several days wins over the day's own
        let mut sets_of = projects.iter().filter(|p| sets::is_set(&p.folder) && sets::overlaps(&p.folders, &day.folders));
        let bundle = sets_of.clone().find(|p| !sets::same_day(&p.folders));
        day.bundle = bundle.map(|p| p.name.clone());
        day.set = bundle.or_else(|| sets_of.next()).map(|p| p.folder.clone());
        let mut keys: Vec<String> = match bundle {
            Some(p) => vec![p.folder.clone()],
            None => sets.iter().filter(|s| sets::same_day(&s.folders) && sets::overlaps(&s.folders, &day.folders)).map(|s| s.id.clone()).chain(day.folders.clone()).collect(),
        };
        keys.iter_mut().for_each(|k| *k = norm(k));
        let mine: Vec<&Render> = history.iter().filter(|r| keys.contains(&norm(&r.folder))).collect();
        let rendered = mine.iter().map(|r| r.at).max();
        day.state = if mine.iter().any(|r| r.url.is_some()) { "uploaded" }
            else if rendered.is_some() { "rendered" }
            else if projects.iter().any(|p| keys.contains(&norm(&p.folder))) { "editing" }
            else { "none" };
        day.todo = needs_edit(day.videos, day.five, rendered, changed);
        out.push(day);
    }
    if fresh != cache {
        std::fs::create_dir_all(data).and_then(|_| std::fs::write(&file, serde_json::to_string(&fresh).unwrap_or_default())).map_err(|e| e.to_string())?;
    }
    out.sort_by(|a, b| date_key(&b.name).cmp(&date_key(&a.name)).then_with(|| b.name.cmp(&a.name)));
    Ok(out)
}

/// A small JPG of a photo or a video's first second for the list, cached by file content in `dir`.
pub fn thumb(src: &str, dir: &Path) -> Result<String, String> {
    let out = dir.join(format!("{}.jpg", cache_key(src)));
    if !out.is_file() {
        std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
        let o = out.to_string_lossy().to_string();
        let video = matches!(ext(Path::new(src)).as_str(), "mp4" | "mov");
        let seek: &[&str] = if video { &["-ss", "1"] } else { &[] };
        let args = [&["-v", "error", "-y"], seek, &["-i", src, "-frames:v", "1", "-vf", "scale=240:-2", "-q:v", "4", &o]].concat();
        crate::ff::ffmpeg(&args)?;
    }
    Ok(out.to_string_lossy().into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn todo_rule() {
        assert!(needs_edit(2, 0, None, 5), "videos, never rendered");
        assert!(needs_edit(0, 3, None, 5), "5-star photos, never rendered");
        assert!(!needs_edit(0, 0, None, 5), "only unrated photos");
        assert!(!needs_edit(2, 0, Some(10), 5), "rendered after the last change");
        assert!(needs_edit(2, 0, Some(10), 11), "a new file or star after the render");
    }

    /// An MP4 with only the boxes the reader needs: ftyp, an mdat and moov/mvhd (version 0, 1000/s, 12.5 s).
    fn tiny_mp4(p: &Path, version: u8) {
        let bx = |name: &[u8], body: &[u8]| [&((body.len() + 8) as u32).to_be_bytes()[..], name, body].concat();
        let mvhd = if version == 1 {
            [&[1u8, 0, 0, 0][..], &[0; 16], &1000u32.to_be_bytes(), &12500u64.to_be_bytes(), &[0; 80]].concat()
        } else {
            [&[0u8; 12][..], &1000u32.to_be_bytes(), &12500u32.to_be_bytes(), &[0; 80]].concat()
        };
        let data = [bx(b"ftyp", b"isom"), bx(b"mdat", &[7; 300]), bx(b"moov", &bx(b"mvhd", &mvhd))].concat();
        std::fs::write(p, data).unwrap();
    }

    #[test]
    fn reads_day_folders_and_their_state() {
        let root = std::env::temp_dir().join(format!("autovlog_overview_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let data = root.join("data");
        for d in ["cam/260101/PRIVATE/M4ROOT/CLIP", "cam/2026-01-03", "cam/260102", "cam/export/260101", "cam/260101/export"] {
            std::fs::create_dir_all(root.join(d)).unwrap();
        }
        let cam = root.join("cam");
        tiny_mp4(&cam.join("260101/PRIVATE/M4ROOT/CLIP/C1.MP4"), 0);
        tiny_mp4(&cam.join("260101/C2.mov"), 1);
        for f in ["260101/a.JPG", "260101/a.ARW", "260101/b.jpg", "260101/export/x.jpg", "export/260101/y.jpg", "260102/c.JPG", "260102/d.JPG", "2026-01-03/note.txt"] {
            std::fs::write(cam.join(f), "x").unwrap();
        }
        std::fs::write(cam.join("260102/d.JPG.rrdata"), r#"{"rating":5}"#).unwrap();
        std::fs::write(cam.join("260102/c.xmp"), r#"<x xmp:Rating="4"/>"#).unwrap();
        std::fs::write(cam.join("notes.txt"), "x").unwrap();

        let get = |projects: &[Project], history: &[Render]| list(&cam, &data, projects, &[], history).unwrap();
        let days = get(&[], &[]);
        assert_eq!(days.iter().map(|d| d.name.as_str()).collect::<Vec<_>>(), ["2026-01-03", "260102", "260101"]);
        let (empty, starred, clips) = (&days[0], &days[1], &days[2]);
        assert_eq!((clips.videos, clips.photos, clips.five, clips.state, clips.todo), (2, 2, 0, "none", true));
        assert!((clips.seconds - 25.0).abs() < 1e-9, "{}", clips.seconds);
        assert!(clips.cover.as_ref().unwrap().ends_with("a.JPG"));
        assert_eq!((starred.videos, starred.photos, starred.five, starred.todo), (0, 2, 1, true));
        assert!(starred.cover.as_ref().unwrap().ends_with("d.JPG"), "the 5-star photo is the cover");
        assert_eq!((empty.photos, empty.todo, empty.cover.as_deref()), (0, false, None));
        // the lengths are cached by file content
        let cache: BTreeMap<String, f64> = serde_json::from_str(&std::fs::read_to_string(data.join("overview.json")).unwrap()).unwrap();
        assert_eq!(cache.len(), 2);

        let folder = |d: &Day| d.folder.replace('\\', "/").to_uppercase(); // the same folder written another way
        let project = Project { folder: folder(clips), name: String::new(), folders: vec![folder(clips)], cuts: 3, duration: 9.0, modified: 0, missing: false, thumb: None, rendered: false, uploaded: false };
        assert_eq!(get(&[project], &[])[2].state, "editing");
        let render = |at: u64, url: Option<&str>| Render { folder: folder(clips), file: "x.mp4".into(), at, duration: 9.0, url: url.map(Into::into), gone: false, keep: false };
        let later = ms(SystemTime::now()) + 60_000;
        let d = &get(&[], &[render(later, None)])[2];
        assert_eq!((d.state, d.todo), ("rendered", false));
        let d = &get(&[], &[render(1, None), render(later, Some("https://youtu.be/x"))])[2];
        assert_eq!((d.state, d.todo), ("uploaded", false));
        assert!(get(&[], &[render(1, None)])[2].todo, "files changed after an old render");

        // the same date in a second folder joins its row: the copy counts once, the same name in another size as well
        std::fs::create_dir_all(cam.join("2026-01-01 바다")).unwrap();
        std::fs::copy(cam.join("260101/PRIVATE/M4ROOT/CLIP/C1.MP4"), cam.join("2026-01-01 바다/C1.MP4")).unwrap();
        tiny_mp4(&cam.join("2026-01-01 바다/C2.mov"), 0);
        let days = get(&[], &[]);
        assert_eq!(days.len(), 3);
        let twin = &days[2];
        assert_eq!((twin.name.as_str(), twin.folders.len(), twin.videos, twin.photos), ("260101 바다", 2, 3, 2));
        assert!((twin.seconds - 37.5).abs() < 1e-9, "{}", twin.seconds);
        // its state is that of whichever folder was edited; a set over several days takes over all its rows
        let of = |id: &str, name: &str, folders: Vec<String>| Project { folder: id.into(), name: name.into(), folders, cuts: 3, duration: 9.0, modified: 0, missing: false, thumb: None, rendered: false, uploaded: false };
        let own = render(later, None);
        assert_eq!((get(&[], &[own.clone()])[2].state, get(&[], &[own.clone()])[2].set.as_deref()), ("rendered", None));
        let same = of("set:1", "260101", twin.folders.clone());
        let d = &get(&[same.clone()], &[own.clone()])[2];
        assert_eq!((d.set.as_deref(), d.bundle.as_deref(), d.state), (Some("set:1"), None, "rendered"));
        let trip = of("set:2", "여행", vec![twin.folders[0].clone(), days[1].folder.clone()]);
        let rows = get(&[same, trip.clone()], &[own]);
        let row = |d: &Day| (d.set.clone().unwrap_or_default(), d.bundle.clone().unwrap_or_default(), d.state);
        assert_eq!((row(&rows[0]).2, row(&rows[1]), row(&rows[2])), ("none", ("set:2".into(), "여행".into(), "editing"), ("set:2".into(), "여행".into(), "editing")));
        let up = Render { folder: "set:2".into(), ..render(later, Some("https://youtu.be/y")) };
        assert_eq!(get(&[trip], &[up]).iter().map(|d| (d.state, d.todo)).collect::<Vec<_>>(), [("none", false), ("uploaded", false), ("uploaded", false)]);

        // an unplugged drive is an error, not a crash
        assert!(list(&root.join("gone"), &data, &[], &[], &[]).is_err());
        let _ = std::fs::remove_dir_all(&root);
    }
}

/// `AUTOVLOG_CAM=<root> cargo test real_cam -- --ignored --nocapture`: times the list of a real shooting folder
/// (read only; the length cache goes to a temp folder), cold and then cached; with `AUTOVLOG_THUMBS=1` the thumbnails too.
#[cfg(test)]
#[test]
#[ignore]
fn real_cam() {
    let root = PathBuf::from(std::env::var("AUTOVLOG_CAM").expect("AUTOVLOG_CAM"));
    let data = std::env::temp_dir().join(format!("autovlog_cam_timing_{}", std::process::id()));
    for run in ["cold", "cached", "cached", "cached"] {
        let t = std::time::Instant::now();
        let days = list(&root, &data, &[], &[], &[]).unwrap();
        let (v, p, f, todo) = days.iter().fold((0, 0, 0, 0), |a, d| (a.0 + d.videos, a.1 + d.photos, a.2 + d.five, a.3 + d.todo as usize));
        for d in days.iter().filter(|d| d.folders.len() > 1) { println!("one row: {} = {:?}, videos {}, shots {}", d.name, d.folders, d.videos, d.photos); }
        println!("{run}: {} rows in {:?} (videos {v}, shots {p}, 5-star {f}, todo {todo})", days.len(), t.elapsed());
        if std::env::var("AUTOVLOG_THUMBS").is_err() { continue; }
        let t = std::time::Instant::now();
        let made = days.iter().filter_map(|d| d.cover.as_ref()).filter(|c| thumb(c, &data.join("thumbs")).is_ok()).count();
        println!("{run}: {made} thumbnails in {:?}", t.elapsed());
    }
    let _ = std::fs::remove_dir_all(&data);
}
