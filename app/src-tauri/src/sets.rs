//! Sets: several shooting folders edited as one video (`sets.json` in app data). A set's id stands wherever a folder is
//! expected (session, versions, renders, scan…), so a set and a single folder take the same path; `folders` turns either
//! into the real folders. Folders of one date (`261107` + `2026-11-07`) become a set by themselves when their row is
//! opened; such a same-day set starts from the edit one of its folders already has.
use crate::session::{self, norm};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::path::{Path, PathBuf};

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Set {
    pub id: String,
    /// "" = named after its dates
    #[serde(default)]
    pub name: String,
    pub folders: Vec<String>,
    /// when it last took over the edits of its folders, ms since the epoch
    #[serde(default)]
    pub at: u64,
}

impl Set {
    pub fn title(&self) -> String {
        if self.name.is_empty() { label(&self.folders) } else { self.name.clone() }
    }
}

/// What the screen shows for an open project, set or folder.
#[derive(Serialize, Debug)]
pub struct Info {
    pub name: String,
    pub set: bool,
    pub folders: Vec<String>,
    /// those not there now (an unplugged drive)
    pub missing: Vec<String>,
}

static LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());
const UNKNOWN: &str = "묶음을 찾을 수 없어요";

pub fn is_set(key: &str) -> bool {
    key.starts_with("set:")
}

pub fn basename(folder: &str) -> String {
    folder.trim_end_matches(['/', '\\']).rsplit(['/', '\\']).next().unwrap_or("").to_string()
}

/// (YYYYMMDD, the rest) of a folder name that starts with a date: `260522 제주`, `2026-10-03`, `260415_체육관꽃`.
fn split_date(name: &str) -> Option<(String, &str)> {
    let digits = |s: &str| !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit());
    let long = name.get(..10).filter(|s| {
        let b = s.as_bytes();
        matches!(b[4], b'-' | b'.' | b'_') && b[7] == b[4] && digits(&s[..4]) && digits(&s[5..7]) && digits(&s[8..])
    }).map(|s| ([&s[..4], &s[5..7], &s[8..]].concat(), 10));
    let (key, n) = long
        .or_else(|| name.get(..8).filter(|s| digits(s)).map(|s| (s.to_string(), 8)))
        .or_else(|| name.get(..6).filter(|s| digits(s)).map(|s| (format!("20{s}"), 6)))?;
    let rest = &name[n..];
    (!rest.starts_with(|c: char| c.is_ascii_digit()) && chrono::NaiveDate::parse_from_str(&key, "%Y%m%d").is_ok()).then_some((key, rest))
}

/// The date a folder name starts with as YYYYMMDD, "" without one.
pub fn date_key(name: &str) -> String {
    split_date(name).map_or(String::new(), |x| x.0)
}

/// Every folder is of the same date.
pub fn same_day(folders: &[String]) -> bool {
    let d = folders.first().map_or(String::new(), |f| date_key(&basename(f)));
    !d.is_empty() && folders.iter().all(|f| date_key(&basename(f)) == d)
}

/// The default name: a folder's own, a date with whatever its folders add to it (`260530 v`), or the range of dates.
pub fn label(folders: &[String]) -> String {
    let names: Vec<String> = folders.iter().map(|f| basename(f)).collect();
    let mut days: Vec<String> = names.iter().map(|n| date_key(n)).filter(|d| !d.is_empty()).collect();
    days.sort();
    days.dedup();
    match (&names[..], &days[..]) {
        ([], _) => String::new(),
        ([one], _) => one.clone(),
        (_, []) => format!("{} 외 {}", names[0], names.len() - 1),
        (_, [day]) => {
            let mut out = vec![day[2..].to_string()];
            for n in &names {
                let rest = split_date(n).map_or(n.as_str(), |x| x.1).trim_matches([' ', '_', '-', '.']).to_string();
                if !rest.is_empty() && !out.contains(&rest) { out.push(rest); }
            }
            out.join(" ")
        }
        (_, [first, .., last]) => format!("{}–{}", &first[2..], &last[2..]),
    }
}

/// Unreadable is an error, never an empty list: the next save would drop every set.
pub fn all(dir: &Path) -> Result<Vec<Set>, String> {
    match std::fs::read_to_string(dir.join("sets.json")) {
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(vec![]),
        r => serde_json::from_str(&r.map_err(|e| e.to_string())?).map_err(|e| format!("묶음 목록을 읽지 못했어요: {e}")),
    }
}

fn save(dir: &Path, sets: &[Set]) -> Result<(), String> {
    std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    session::write(&dir.join("sets.json"), &serde_json::to_string_pretty(sets).map_err(|e| e.to_string())?)
}

/// The real folders behind a project key: a set's, or the folder itself.
pub fn folders(dir: &Path, key: &str) -> Result<Vec<String>, String> {
    if !is_set(key) { return Ok(vec![key.to_string()]); }
    all(dir)?.into_iter().find(|s| s.id == key).map(|s| s.folders).ok_or(UNKNOWN.into())
}

/// The keys a project's renders are recorded under: a same-day set also counts those its folders made on their own.
pub fn keys(key: &str, folders: &[String]) -> Vec<String> {
    let mut out = vec![key.to_string()];
    if is_set(key) && same_day(folders) { out.extend_from_slice(folders); }
    out
}

pub fn info(dir: &Path, key: &str) -> Result<Info, String> {
    let set = if is_set(key) { Some(all(dir)?.into_iter().find(|s| s.id == key).ok_or(UNKNOWN)?) } else { None };
    let folders = set.as_ref().map_or_else(|| vec![key.to_string()], |s| s.folders.clone());
    Ok(Info {
        name: set.as_ref().map_or_else(|| basename(key), Set::title),
        set: set.is_some(),
        missing: folders.iter().filter(|f| !Path::new(f).is_dir()).cloned().collect(),
        folders,
    })
}

/// The given folders once each, by date and name.
fn tidy(folders: Vec<String>) -> Vec<String> {
    let mut out: Vec<String> = vec![];
    for f in folders.into_iter().filter(|f| !f.trim().is_empty() && !is_set(f)) {
        if !out.iter().any(|g| norm(g) == norm(&f)) { out.push(f); }
    }
    out.sort_by_cached_key(|f| { let n = basename(f); (date_key(&n), n) });
    out
}

pub fn overlaps(a: &[String], b: &[String]) -> bool {
    a.iter().any(|f| b.iter().any(|g| norm(f) == norm(g)))
}

/// The set of exactly these folders, made when there is none. Folders of one date join the set that date already has.
pub fn open(dir: &Path, picked: Vec<String>) -> Result<Set, String> {
    let _g = LOCK.lock().map_err(|e| e.to_string())?;
    let picked = tidy(picked);
    if picked.is_empty() { return Err("폴더를 고르세요".into()); }
    let mut sets = all(dir)?;
    let day = same_day(&picked);
    let at = sets.iter().position(|s| s.folders.len() == picked.len() && s.folders.iter().all(|f| overlaps(std::slice::from_ref(f), &picked)))
        .or_else(|| sets.iter().position(|s| day && same_day(&s.folders) && overlaps(&s.folders, &picked)));
    let i = match at {
        Some(i) => {
            sets[i].folders = tidy([sets[i].folders.clone(), picked].concat());
            i
        }
        None => {
            let mut n = session::now();
            while sets.iter().any(|s| s.id == format!("set:{n}")) { n += 1; }
            sets.push(Set { id: format!("set:{n}"), name: String::new(), folders: picked, at: 0 });
            sets.len() - 1
        }
    };
    if day && session::load(dir, Some(&sets[i].id)).is_none() {
        adopt(dir, &sets[i])?;
        sets[i].at = session::now();
    }
    save(dir, &sets)?;
    Ok(sets[i].clone())
}

/// A same-day set without an edit takes the latest one its folders have; the others, and all their earlier versions,
/// become versions of the set. The folders' own files stay as they are.
fn adopt(dir: &Path, set: &Set) -> Result<(), String> {
    let mut versions = vec![];
    let mut first = true;
    for p in session::recent(dir).into_iter().filter(|p| overlaps(std::slice::from_ref(&p.folder), &set.folders)) {
        versions.extend(crate::versions::list(dir, &p.folder)?);
        let Some(mut v) = session::load(dir, Some(&p.folder)).and_then(|s| serde_json::from_str::<Value>(&s).ok()) else { continue };
        if first {
            v["folder"] = set.id.clone().into();
            session::store(dir, &set.id, &v.to_string())?;
            first = false;
        } else {
            let mut cuts = v["cuts"].take();
            for c in cuts.as_array_mut().into_iter().flatten().filter_map(Value::as_object_mut) {
                for k in ["analysis", "speech", "onsets"] { c.remove(k); }
            }
            versions.push(serde_json::json!({ "at": p.modified, "kind": format!("{} 편집", p.name), "cuts": cuts }));
        }
    }
    let had = crate::versions::list(dir, &set.id)?;
    versions.sort_by_key(|v| v["at"].as_u64());
    for mut v in versions.into_iter().filter(|v| !had.iter().any(|h| h["at"] == v["at"] && h["cuts"] == v["cuts"])) {
        v["folder"] = set.id.clone().into();
        crate::versions::add(dir, v)?;
    }
    Ok(())
}

/// Renames a set ("" = back to its dates) and changes its folders; the edit is the screen's to adjust.
pub fn update(dir: &Path, id: &str, name: &str, folders: Vec<String>) -> Result<Info, String> {
    {
        let _g = LOCK.lock().map_err(|e| e.to_string())?;
        let mut sets = all(dir)?;
        let s = sets.iter_mut().find(|s| s.id == id).ok_or(UNKNOWN)?;
        let folders = tidy(folders);
        if folders.is_empty() { return Err("폴더가 하나는 있어야 해요".into()); }
        s.name = name.trim().chars().take(60).collect();
        // the default name stays the default, so it keeps following the dates
        if s.name == label(&s.folders) || s.name == label(&folders) { s.name.clear(); }
        s.folders = folders;
        save(dir, &sets)?;
    }
    info(dir, id)
}

/// Unties a set taken off the start screen. A same-day one stays: its folders are one row anyway, with its renders.
pub fn forget(dir: &Path, id: &str) -> Result<(), String> {
    let _g = LOCK.lock().map_err(|e| e.to_string())?;
    let mut sets = all(dir)?;
    let n = sets.len();
    sets.retain(|s| s.id != id || same_day(&s.folders));
    if sets.len() == n { return Ok(()); }
    crate::renders::release(dir, id)?;
    save(dir, &sets)
}

/// Unties a set that was opened but never got an edit (its first reading was stopped).
pub fn forget_unused(dir: &Path, id: &str) -> Result<(), String> {
    if is_set(id) && session::load(dir, Some(id)).is_none() { forget(dir, id) } else { Ok(()) }
}

/// The folder of `folders` this file is in (its export folders count), the deepest one when they are nested.
pub fn home<'a>(folders: &'a [String], path: &str) -> Option<&'a String> {
    let p = norm(path);
    let inside = |d: &Path| p.starts_with(&(norm(&d.to_string_lossy()) + "/"));
    folders.iter().filter(|f| inside(Path::new(f)) || crate::photos::export_dirs(Path::new(f)).iter().any(|d: &PathBuf| inside(d))).max_by_key(|f| norm(f).len())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn temp(tag: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("autovlog_sets_{tag}_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d
    }
    fn v(list: &[&str]) -> Vec<String> {
        list.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn dates_and_default_names() {
        for (name, key) in [("260522", "20260522"), ("2026-10-03", "20261003"), ("260415_체육관꽃", "20260415"), ("260530 v", "20260530"), ("20260530", "20260530"),
            ("260530_2", "20260530"), ("여행", ""), ("269999", ""), ("2605301", ""), ("2026-10-031", "")] {
            assert_eq!(date_key(name), key, "{name}");
        }
        assert_eq!(label(&v(&["C:/cam/260530 v/"])), "260530 v");
        assert_eq!(label(&v(&["C:/cam/2026-11-07", "C:/cam/261107"])), "261107");
        assert_eq!(label(&v(&["C:/cam/260522", "C:/cam/2026-05-22 제주"])), "260522 제주");
        assert_eq!(label(&v(&["C:/cam/2026-07-26", "C:/cam/260724", "C:/cam/260725"])), "260724–260726");
        assert_eq!(label(&v(&["C:/cam/가", "C:/cam/나"])), "가 외 1");
    }

    #[test]
    fn a_set_is_kept_renamed_and_changes_folders() {
        let d = temp("keep");
        let s = open(&d, v(&["C:/cam/260725", "C:/cam/260724"])).unwrap();
        assert_eq!((s.title().as_str(), &s.folders), ("260724–260725", &v(&["C:/cam/260724", "C:/cam/260725"])));
        // the same folders written another way are the same set; others are another one
        assert_eq!(open(&d, v(&[r"c:\CAM\260724\", "C:/cam/260725"])).unwrap().id, s.id);
        assert_ne!(open(&d, v(&["C:/cam/260724", "C:/cam/260726"])).unwrap().id, s.id);
        // the default name follows the dates, a given one stays
        let add = |name: &str, f: &[&str]| update(&d, &s.id, name, v(f)).unwrap().name;
        assert_eq!(add("260724–260725", &["C:/cam/260724", "C:/cam/260725", "C:/cam/260727"]), "260724–260727");
        assert_eq!(add("제주", &["C:/cam/260724", "C:/cam/260727"]), "제주");
        assert_eq!(folders(&d, &s.id).unwrap().len(), 2);
        assert!(update(&d, &s.id, "x", vec![]).is_err());
        assert_eq!(folders(&d, "C:/cam/260724").unwrap(), ["C:/cam/260724"], "a folder stands for itself");
        // a first reading that is stopped unties the set again, but never one with an edit
        session::store(&d, &s.id, &json!({ "folder": s.id, "cuts": [{ "path": "x" }] }).to_string()).unwrap();
        forget_unused(&d, &s.id).unwrap();
        assert!(folders(&d, &s.id).is_ok() && session::load(&d, Some(&s.id)).is_some());
        session::forget(&d, &s.id).unwrap();
        forget_unused(&d, &s.id).unwrap();
        assert!(folders(&d, &s.id).is_err());
        // an unreadable list is never overwritten
        std::fs::write(d.join("sets.json"), "{broken").unwrap();
        assert!(open(&d, v(&["C:/a", "C:/b"])).is_err());
        assert_eq!(std::fs::read_to_string(d.join("sets.json")).unwrap(), "{broken");
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn a_same_day_set_takes_over_the_edits_of_its_folders() {
        let d = temp("adopt");
        let (a, b) = (d.join("cam/261107").to_string_lossy().to_string(), d.join("cam/2026-11-07").to_string_lossy().to_string());
        let edit = |f: &str, start: f64| json!({ "folder": f, "bgm": "m.mp3", "cuts": [{ "kind": "video", "path": format!("{f}/C1.MP4"), "start": start, "end": start + 2.0, "analysis": { "proxy": "p" } }] }).to_string();
        session::save(&d, &edit(&b, 1.0)).unwrap();
        std::thread::sleep(std::time::Duration::from_millis(20));
        session::save(&d, &edit(&a, 7.0)).unwrap();
        crate::versions::add(&d, json!({ "folder": a, "at": 5, "kind": "AI 편집", "cuts": [{ "path": "old" }] })).unwrap();
        let before = std::fs::read_to_string(d.join("session.json")).unwrap();
        let s = open(&d, vec![a.clone(), b.clone()]).unwrap();
        let get = |key: &str| serde_json::from_str::<Value>(&session::load(&d, Some(key)).unwrap()).unwrap();
        assert_eq!((get(&s.id)["cuts"][0]["start"].as_f64(), get(&s.id)["bgm"].as_str()), (Some(7.0), Some("m.mp3")), "the latest edit");
        let old = crate::versions::list(&d, &s.id).unwrap();
        assert_eq!(old.iter().map(|v| v["kind"].as_str().unwrap()).collect::<Vec<_>>(), ["AI 편집", "2026-11-07 편집"]);
        assert_eq!(old[1]["cuts"][0]["start"], 1.0);
        // the folders' own edits still open, but the start screen lists the day once until one of them is edited again
        assert_eq!((get(&a)["cuts"][0]["start"].as_f64(), get(&b)["cuts"][0]["start"].as_f64()), (Some(7.0), Some(1.0)));
        assert_eq!(std::fs::read_to_string(d.join("session.json")).unwrap(), before);
        assert_eq!(session::recent(&d).iter().map(|p| p.name.as_str()).collect::<Vec<_>>(), ["261107"]);
        std::thread::sleep(std::time::Duration::from_millis(20));
        session::save(&d, &edit(&b, 3.0)).unwrap();
        assert_eq!(session::recent(&d).len(), 2);
        // opened again: the set's own edit, nothing taken over twice; a third folder of the day joins it
        session::save(&d, &edit(&s.id, 9.0)).unwrap();
        let again = open(&d, vec![b, a, d.join("cam/261107 v").to_string_lossy().into()]).unwrap();
        assert_eq!((again.id.as_str(), again.folders.len(), again.title().as_str()), (s.id.as_str(), 3, "261107 v"));
        assert_eq!(get(&s.id)["cuts"][0]["start"], 9.0);
        assert_eq!(crate::versions::list(&d, &s.id).unwrap().len(), 2);
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn a_file_belongs_to_its_folder_or_that_folders_export() {
        let f = v(&[r"C:\p\cam\260724", r"C:\p\cam\260725"]);
        assert_eq!(home(&f, "c:/p/cam/260725/v/C1.MP4"), Some(&f[1]));
        assert_eq!(home(&f, r"C:\p\export\260724\a.jpg"), Some(&f[0]));
        assert_eq!(home(&f, r"C:\p\cam\260724 v\C1.MP4"), None);
    }

    /// Two days with a video of the same name, from the set to the finished MP4: read, analyzed, saved, opened again with
    /// one folder away, rendered; the picture shows both days in order.
    #[test]
    fn a_set_renders_both_days_in_order() {
        let d = temp("render");
        let clip = |day: &str, color: &str, at: &str| {
            let p = d.join("cam").join(day).join("C0001.MP4");
            std::fs::create_dir_all(p.parent().unwrap()).unwrap();
            crate::ff::ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", &format!("color=c={color}:s=320x180:r=30:d=3"), "-f", "lavfi", "-i", "sine=f=300:d=3", "-metadata", &format!("creation_time={at}"),
                "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", p.to_str().unwrap()]).unwrap();
            p.parent().unwrap().to_string_lossy().to_string()
        };
        let (blue, red) = (clip("260725", "blue", "2026-07-25T03:00:00Z"), clip("260724", "red", "2026-07-24T03:00:00Z"));
        let set = open(&d, vec![blue.clone(), red.clone()]).unwrap();
        let list = crate::photos::material(&folders(&d, &set.id).unwrap(), &[], None);
        assert_eq!(list.iter().map(|m| home(&set.folders, &m.path).unwrap()).collect::<Vec<_>>(), [&red, &blue]);
        let found: Vec<_> = list.iter().map(|m| crate::analysis::analyze(&m.path, m.duration, &d.join("cache")).unwrap()).collect();
        assert_ne!(found[0].proxy, found[1].proxy, "same name, another proxy");
        let cuts: Vec<Value> = list.iter().zip(&found).map(|(m, a)| json!({ "kind": m.kind, "path": m.path, "start": 0.5, "end": 2.5, "analysis": a })).collect();
        session::save(&d, &json!({ "folder": set.id, "cuts": cuts }).to_string()).unwrap();
        // one day's drive is unplugged: the set still opens with every cut
        std::fs::rename(&blue, d.join("away")).unwrap();
        let p = &session::recent(&d)[0];
        assert_eq!((p.name.as_str(), p.missing, p.cuts, info(&d, &set.id).unwrap().missing), ("260724–260725", false, 2, vec![blue.clone()]));
        std::fs::rename(d.join("away"), &blue).unwrap();
        let back: Value = serde_json::from_str(&session::load(&d, Some(&set.id)).unwrap()).unwrap();
        let cuts: Vec<crate::render::Cut> = back["cuts"].as_array().unwrap().iter().map(|c| {
            serde_json::from_value(json!({ "kind": c["kind"], "path": c["path"], "start": c["start"], "dur": c["end"].as_f64().unwrap() - c["start"].as_f64().unwrap() })).unwrap()
        }).collect();
        let out = d.join("o.mp4");
        let r = crate::render::render(&cuts, None, &out, &d.join("work"), |_, _, _| {}).unwrap();
        assert!(r.decode_ok && (r.duration - 4.0).abs() < 0.1, "{} {}", r.duration, r.decode_error);
        let rgb = |t: &str| {
            let raw = d.join("p.rgb");
            crate::ff::ffmpeg(&["-y", "-v", "error", "-ss", t, "-i", out.to_str().unwrap(), "-frames:v", "1", "-vf", "scale=1:1,format=rgb24", "-f", "rawvideo", raw.to_str().unwrap()]).unwrap();
            std::fs::read(raw).unwrap()
        };
        let (first, last) = (rgb("1"), rgb("3"));
        assert!(first[0] > 180 && first[2] < 80 && last[2] > 180 && last[0] < 80, "{first:?} {last:?}");
        let _ = std::fs::remove_dir_all(&d);
    }
}
