//! RapidRAW link through its files and command line only (RapidRAW is AGPL; no code of it is used here).
//! - `<file>.rrdata`: RapidRAW's JSON sidecar, one per image file. Top-level `rating` (0..5) and `flag` ("pick" | "reject").
//!   Everything else in it (adjustments, history, fields of newer versions) is kept as it is.
//! - `<stem>.xmp` / `<file>.xmp`: `xmp:Rating` (-1 = rejected). Only existing XMP files are updated; RapidRAW's own
//!   "create XMP if missing" setting decides about new ones.
//! - `RapidRAW.exe a.jpg b.jpg` opens the files in the running window (or starts one);
//!   `RapidRAW.exe export <file> --output <file.jpg>` develops one image without a window, with its sidecar edits.
use serde_json::{json, Value};
use std::path::{Path, PathBuf};
use std::time::SystemTime;

/// A person's rating as the sidecars hold it.
#[derive(Clone, Copy, Debug, Default, PartialEq, serde::Serialize)]
pub struct Mark {
    pub rating: u8,
    pub rejected: bool,
}

pub fn rrdata(file: &Path) -> PathBuf {
    let mut name = file.file_name().unwrap_or_default().to_os_string();
    name.push(".rrdata");
    file.with_file_name(name)
}

/// The XMP sidecars of one shot (`DSC1.xmp` is shared by `DSC1.JPG` and `DSC1.ARW`), existing ones only.
fn xmps(files: &[PathBuf]) -> Vec<PathBuf> {
    let mut out: Vec<PathBuf> = vec![];
    for f in files {
        let mut long = f.file_name().unwrap_or_default().to_os_string();
        long.push(".xmp");
        for x in [f.with_extension("xmp"), f.with_file_name(long)] {
            if x.is_file() && !out.iter().any(|o| o.as_os_str().eq_ignore_ascii_case(x.as_os_str())) {
                out.push(x);
            }
        }
    }
    out
}

fn modified(p: &Path) -> Option<SystemTime> {
    p.metadata().and_then(|m| m.modified()).ok()
}

fn read_json(p: &Path) -> Option<Value> {
    serde_json::from_str(&std::fs::read_to_string(p).ok()?).ok()
}

fn mark_of_rrdata(v: &Value) -> Mark {
    // RapidRAW before 1.7 kept the rating inside `adjustments`; it reads that as a fallback too
    let rating = v["rating"].as_u64().or_else(|| v["adjustments"]["rating"].as_u64()).unwrap_or(0).min(5) as u8;
    Mark { rating, rejected: v["flag"] == "reject" }
}

fn xmp_rating(text: &str) -> Option<i32> {
    // element form <xmp:Rating>3</xmp:Rating> or attribute form xmp:Rating="3"
    let at = text.find("xmp:Rating")? + "xmp:Rating".len();
    let rest = text[at..].trim_start_matches(|c: char| c == '>' || c == '=' || c == '"' || c == '\'' || c.is_whitespace());
    let end = rest.find(|c: char| !(c == '-' || c.is_ascii_digit())).unwrap_or(rest.len());
    rest[..end].parse().ok()
}

/// The person's rating of a shot: the newest of its sidecars wins (RapidRAW, PhotoPick and AutoVlog each write
/// some of them). None when no sidecar says anything.
pub fn read(files: &[PathBuf]) -> Option<Mark> {
    let mut found: Vec<(SystemTime, Mark)> = vec![];
    for f in files {
        let side = rrdata(f);
        if let (Some(t), Some(v)) = (modified(&side), read_json(&side)) {
            found.push((t, mark_of_rrdata(&v)));
        }
    }
    for x in xmps(files) {
        if let (Some(t), Some(r)) = (modified(&x), std::fs::read_to_string(&x).ok().and_then(|s| xmp_rating(&s))) {
            found.push((t, Mark { rating: r.clamp(0, 5) as u8, rejected: r < 0 }));
        }
    }
    found.into_iter().max_by_key(|(t, _)| *t).map(|(_, m)| m)
}

/// RapidRAW has edits for this file. ponytail: any saved adjustment counts, even one set back to its default
/// (RapidRAW's own test compares against its develop defaults); erring this way only develops an untouched JPG in RapidRAW.
pub fn edited(file: &Path) -> bool {
    read_json(&rrdata(file)).is_some_and(|v| v["adjustments"].as_object().is_some_and(|a| a.keys().any(|k| k != "rating" && k != "sectionVisibility")))
}

/// Writes through a temp file and a rename, so RapidRAW (which does the same) never reads half a file.
fn write_atomic(p: &Path, data: &[u8]) -> Result<(), String> {
    let mut tmp = p.as_os_str().to_os_string();
    tmp.push(".autovlog-tmp");
    let tmp = PathBuf::from(tmp);
    std::fs::write(&tmp, data).and_then(|_| std::fs::rename(&tmp, p)).map_err(|e| {
        let _ = std::fs::remove_file(&tmp);
        format!("{}: {e}", p.display())
    })
}

/// The rrdata text with this mark; every other field stays as it was.
pub fn set_rrdata(old: Option<&str>, m: Mark) -> Result<String, String> {
    let mut v: Value = match old {
        Some(s) => serde_json::from_str(s).map_err(|e| format!("RapidRAW 파일을 읽지 못했어요: {e}"))?,
        None => json!({ "version": 1, "rating": 0, "adjustments": null, "tags": null }),
    };
    let o = v.as_object_mut().ok_or("RapidRAW 파일 형식이 달라요")?;
    o.insert("rating".into(), m.rating.into());
    if m.rejected {
        o.insert("flag".into(), "reject".into());
    } else if o.get("flag").is_some_and(|f| f == "reject") {
        o.remove("flag");
    }
    // a stale rating inside `adjustments` (RapidRAW before 1.7) must not contradict the new one
    if let Some(a) = o.get_mut("adjustments").and_then(Value::as_object_mut) {
        if a.contains_key("rating") { a.insert("rating".into(), m.rating.into()); }
    }
    serde_json::to_string_pretty(&v).map_err(|e| e.to_string())
}

/// The XMP text with `xmp:Rating` set (-1 = rejected); the rest of the packet is untouched.
pub fn set_xmp(text: &str, m: Mark) -> String {
    let value = if m.rejected { -1 } else { m.rating as i32 };
    if let Some(at) = text.find("xmp:Rating") {
        let start = at + "xmp:Rating".len();
        let rest = &text[start..];
        let lead = rest.len() - rest.trim_start_matches(|c: char| c == '>' || c == '=' || c == '"' || c == '\'' || c.is_whitespace()).len();
        let num = rest[lead..].find(|c: char| !(c == '-' || c.is_ascii_digit())).unwrap_or(rest.len() - lead);
        return format!("{}{value}{}", &text[..start + lead], &text[start + lead + num..]);
    }
    let Some(at) = text.find("<rdf:Description") else { return text.to_string() };
    let ns = if text.contains("xmlns:xmp=") { "" } else { " xmlns:xmp='http://ns.adobe.com/xap/1.0/'" };
    let at = at + "<rdf:Description".len();
    format!("{}{ns} xmp:Rating='{value}'{}", &text[..at], &text[at..])
}

/// Saves a person's rating into the shot's sidecars: every existing rrdata and XMP, and a new rrdata next to each
/// file when there is none yet (not for "no rating", which leaves no trace where there was none).
pub fn write(files: &[PathBuf], m: Mark) -> Result<(), String> {
    for f in files {
        let side = rrdata(f);
        // RapidRAW may save the same file meanwhile: write only what was read just now, else read again
        for attempt in 0.. {
            let before = modified(&side);
            let old = std::fs::read_to_string(&side).ok();
            if old.is_none() && m == Mark::default() { break; }
            let new = set_rrdata(old.as_deref(), m)?;
            if modified(&side) == before || attempt == 2 {
                write_atomic(&side, new.as_bytes())?;
                break;
            }
        }
    }
    for x in xmps(files) {
        let text = std::fs::read_to_string(&x).map_err(|e| e.to_string())?;
        let new = set_xmp(&text, m);
        if new != text { write_atomic(&x, new.as_bytes())?; }
    }
    Ok(())
}

/// RapidRAW.exe: `RAPIDRAW_PATH`, then the per-user install, then Program Files.
pub fn exe() -> Option<PathBuf> {
    let env = std::env::var_os("RAPIDRAW_PATH").map(PathBuf::from);
    let user = std::env::var_os("LOCALAPPDATA").map(|d| PathBuf::from(d).join("RapidRAW/RapidRAW.exe"));
    let prog = std::env::var_os("ProgramFiles").map(|d| PathBuf::from(d).join("RapidRAW/RapidRAW.exe"));
    [env, user, prog].into_iter().flatten().find(|p| p.is_file())
}

/// Windows' command line holds 32,767 characters; files past that are left out. Returns how many go.
pub fn fit(files: &[String]) -> usize {
    let mut len = 300; // the program path and quotes
    files.iter().take_while(|f| { len += f.len() + 3; len < 32_000 }).count()
}

/// Opens the files in RapidRAW (its running window takes them). Returns how many were passed.
pub fn open(files: &[String]) -> Result<usize, String> {
    let exe = exe().ok_or("RapidRAW가 설치되어 있지 않아요")?;
    let n = fit(files);
    std::process::Command::new(exe).args(&files[..n]).spawn().map_err(|e| e.to_string())?;
    Ok(n)
}

/// Develops `source` (with its rrdata edits, or RapidRAW's defaults for a RAW without any) into the JPG `out`,
/// without a window. Waits up to 5 minutes.
pub fn export(source: &Path, out: &Path) -> Result<(), String> {
    let exe = exe().ok_or("RapidRAW가 설치되어 있지 않아요")?;
    let mut c = std::process::Command::new(exe);
    c.arg("export").arg(source).arg("--output").arg(out)
        .args(["--format", "jpeg", "--quality", "92", "--keep-metadata", "--on-conflict", "overwrite"])
        .stdin(std::process::Stdio::null()).stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null());
    let mut child = c.spawn().map_err(|e| format!("RapidRAW 실행 실패: {e}"))?;
    let until = std::time::Instant::now() + std::time::Duration::from_secs(300);
    let status = loop {
        if let Some(s) = child.try_wait().map_err(|e| e.to_string())? { break s; }
        if std::time::Instant::now() > until {
            let _ = child.kill();
            return Err("RapidRAW 내보내기가 5분 넘게 걸려 멈췄어요".into());
        }
        std::thread::sleep(std::time::Duration::from_millis(200));
    };
    if !status.success() || !out.is_file() {
        return Err(format!("RapidRAW 내보내기 실패 ({status})"));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rrdata_round_trip_keeps_unknown_fields_and_order() {
        let old = r#"{"version":1,"rating":2,"flag":"pick","adjustments":{"exposure":0.5,"rating":2},"tags":["user:a"],"snapshots":[{"id":"x"}],"futureField":{"k":[1,2]}}"#;
        let new = set_rrdata(Some(old), Mark { rating: 5, rejected: false }).unwrap();
        let v: Value = serde_json::from_str(&new).unwrap();
        assert_eq!(v["rating"], 5);
        assert_eq!(v["flag"], "pick", "a pick is not ours to drop");
        assert_eq!(v["adjustments"], json!({"exposure":0.5,"rating":5}));
        assert_eq!(v["futureField"], json!({"k":[1,2]}));
        assert_eq!(v["snapshots"], json!([{"id":"x"}]));
        let keys: Vec<&String> = v.as_object().unwrap().keys().collect();
        assert_eq!(keys, ["version", "rating", "flag", "adjustments", "tags", "snapshots", "futureField"]);
        assert_eq!(mark_of_rrdata(&v), Mark { rating: 5, rejected: false });
        // reject, then un-reject
        let r: Value = serde_json::from_str(&set_rrdata(Some(&new), Mark { rating: 0, rejected: true }).unwrap()).unwrap();
        assert_eq!((r["flag"].as_str(), r["rating"].as_u64()), (Some("reject"), Some(0)));
        let u: Value = serde_json::from_str(&set_rrdata(Some(&r.to_string()), Mark { rating: 3, rejected: false }).unwrap()).unwrap();
        assert!(u.get("flag").is_none());
        assert!(set_rrdata(Some("{broken"), Mark::default()).is_err(), "a sidecar we cannot read is never overwritten");
    }

    #[test]
    fn xmp_rating_is_read_and_replaced_in_both_forms() {
        let el = "<rdf:Description rdf:about=''\n  xmlns:xmp='http://ns.adobe.com/xap/1.0/'>\n  <xmp:Rating>1</xmp:Rating>\n <xmp:Label>Red</xmp:Label></rdf:Description>";
        assert_eq!(xmp_rating(el), Some(1));
        let five = set_xmp(el, Mark { rating: 5, rejected: false });
        assert_eq!(five, el.replace(">1<", ">5<"));
        assert_eq!(xmp_rating(&set_xmp(el, Mark { rating: 0, rejected: true })), Some(-1));
        let attr = r#"<rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="4" xmp:Label="x"/>"#;
        assert_eq!(xmp_rating(attr), Some(4));
        assert_eq!(set_xmp(attr, Mark { rating: 2, rejected: false }), attr.replace("\"4\"", "\"2\""));
        let none = "<x:xmpmeta><rdf:RDF><rdf:Description rdf:about=''/></rdf:RDF></x:xmpmeta>";
        let added = set_xmp(none, Mark { rating: 3, rejected: false });
        assert!(added.contains("xmlns:xmp=") && xmp_rating(&added) == Some(3));
    }

    #[test]
    fn newest_sidecar_wins_and_writes_reach_every_sidecar() {
        let d = std::env::temp_dir().join("autovlog_rr_test");
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        let (jpg, raw) = (d.join("DSC1.JPG"), d.join("DSC1.ARW"));
        std::fs::write(&jpg, "x").unwrap();
        std::fs::write(&raw, "x").unwrap();
        let files = vec![jpg.clone(), raw.clone()];
        assert_eq!(read(&files), None);
        std::fs::write(d.join("DSC1.xmp"), "<rdf:Description xmlns:xmp='http://ns.adobe.com/xap/1.0/'><xmp:Rating>2</xmp:Rating></rdf:Description>").unwrap();
        assert_eq!(read(&files), Some(Mark { rating: 2, rejected: false }));
        std::thread::sleep(std::time::Duration::from_millis(30));
        std::fs::write(rrdata(&jpg), r#"{"version":1,"rating":4,"adjustments":null,"custom":1}"#).unwrap();
        assert_eq!(read(&files), Some(Mark { rating: 4, rejected: false }), "RapidRAW changed it later");
        write(&files, Mark { rating: 5, rejected: false }).unwrap();
        assert_eq!(read_json(&rrdata(&jpg)).unwrap()["custom"], 1);
        assert_eq!(read_json(&rrdata(&raw)).unwrap()["rating"], 5, "a new rrdata for the RAW too");
        assert_eq!(xmp_rating(&std::fs::read_to_string(d.join("DSC1.xmp")).unwrap()), Some(5));
        assert_eq!(read(&files), Some(Mark { rating: 5, rejected: false }));
        assert!(!edited(&jpg));
        std::fs::write(rrdata(&jpg), r#"{"version":1,"rating":5,"adjustments":{"exposure":1.0}}"#).unwrap();
        assert!(edited(&jpg));
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn long_selections_are_cut_to_the_command_line_limit() {
        let files: Vec<String> = (0..1000).map(|i| format!("C:/photos/2026/day/DSC{i:05}.JPG")).collect();
        let n = fit(&files);
        assert!(n > 500 && n < 1000);
        assert_eq!(fit(&files[..10]), 10);
    }
}
