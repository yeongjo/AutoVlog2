//! File exchange for Codex/Claude editing (format ported from the Dart AiEditExchange): the app writes
//! `bundle.json` + `edit.json` + `SKILL.md` + reference images into a folder; an edited `edit.json` is
//! validated and applied. No model call and no upload happens here.
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::path::Path;

#[derive(Deserialize, Serialize, Clone)]
pub struct Source {
    pub path: String,
    pub kind: String, // "photo" | "video"
    pub taken_at: String,
    /// seconds (0 for photos)
    pub duration: f64,
    /// a local image the AI can look at (photo itself, or a frame of the video proxy)
    pub reference: Option<String>,
    pub speech: Vec<crate::speech::Seg>,
    pub candidates: Vec<crate::analysis::Candidate>,
}

#[derive(Deserialize, Serialize, Clone, Debug, PartialEq)]
pub struct Clip {
    #[serde(rename = "sourceId")]
    pub source_id: String,
    pub start: f64,
    pub dur: f64,
    pub subtitle: Option<String>,
}

/// What the owner asked for: target length (seconds) and a one-line request (mood, scenes to stress; may be empty).
#[derive(Deserialize, Clone, Default)]
pub struct Brief {
    pub target: f64,
    #[serde(default)]
    pub request: String,
}

const SKILL: &str = include_str!("../../tools/autovlog-edit/SKILL.md");

/// Stable id of a media set: an edit made for another set is rejected on import.
pub fn project_id(sources: &[Source]) -> String {
    use std::hash::{Hash, Hasher};
    let mut p: Vec<&str> = sources.iter().map(|s| s.path.as_str()).collect();
    p.sort();
    let mut h = std::collections::hash_map::DefaultHasher::new();
    p.hash(&mut h);
    format!("{:016x}", h.finish())
}

fn ms(s: f64) -> i64 {
    (s * 1000.0).round() as i64
}

pub fn export(parent: &Path, name: &str, sources: &[Source], timeline: &[Clip], brief: &Brief) -> Result<String, String> {
    let dir = parent.join(name);
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    let id = project_id(sources);
    let refs: Vec<Option<&str>> = sources.iter().map(|s| s.reference.as_deref().filter(|r| Path::new(r).exists())).collect();
    // photos go into numbered contact sheets (one image instead of up to 12); videos keep their own frame strip
    let photos: Vec<usize> = (0..sources.len()).filter(|&i| sources[i].kind == "photo" && refs[i].is_some()).collect();
    let mut cell = vec![None; sources.len()];
    for (n, group) in photos.chunks(SHEET_COLS * SHEET_ROWS).enumerate() {
        let f = format!("photos_sheet_{n}.jpg");
        let paths: Vec<&str> = group.iter().map(|&i| refs[i].unwrap()).collect();
        if group.len() > 1 && contact_sheet(&paths, &dir.join(&f)).is_ok() {
            for (k, &i) in group.iter().enumerate() {
                cell[i] = Some((f.clone(), k + 1));
            }
        }
    }
    let mut media = vec![];
    for (i, s) in sources.iter().enumerate() {
        let (reference, sheet_cell) = match &cell[i] {
            Some((f, k)) => (Some(f.clone()), Some(*k)),
            // one photo, a video, or a sheet ffmpeg could not make: the image is copied as is
            None => (refs[i].map(|r| {
                let f = format!("reference_{i}.{}", Path::new(r).extension().and_then(|e| e.to_str()).unwrap_or("jpg"));
                std::fs::copy(r, dir.join(&f)).map(|_| f)
            }).transpose().map_err(|e| e.to_string())?, None),
        };
        media.push(json!({
            "source": {"path": s.path, "type": s.kind, "duration": ms(s.duration), "takenAt": s.taken_at},
            "analysis": {
                "highlights": s.candidates.iter().map(|c| json!({"startMs": ms(c.start), "endMs": ms(c.end), "score": c.score})).collect::<Vec<_>>(),
                "subtitles": s.speech.iter().map(|g| json!({"startMs": ms(g.start), "endMs": ms(g.end), "text": g.text})).collect::<Vec<_>>(),
            },
            "referenceImage": reference,
            "sheetCell": sheet_cell,
        }));
    }
    let clips = |with_sub: bool| -> Vec<Value> {
        timeline.iter().map(|c| {
            let mut v = json!({"sourceId": c.source_id, "startMs": ms(c.start), "durationMs": ms(c.dur)});
            if with_sub {
                if let Some(t) = &c.subtitle { v["subtitleText"] = json!(t); }
            }
            v
        }).collect()
    };
    let w = |f: &str, v: Value| std::fs::write(dir.join(f), serde_json::to_string_pretty(&v).unwrap()).map_err(|e| e.to_string());
    w("bundle.json", json!({"version": 1, "projectId": id, "targetDurationMs": ms(brief.target), "request": brief.request.trim(), "media": media, "timeline": {"clips": clips(true)}}))?;
    w("edit.json", json!({"version": 1, "projectId": id, "clips": clips(false)}))?;
    std::fs::write(dir.join("SKILL.md"), SKILL).map_err(|e| e.to_string())?;
    Ok(dir.to_string_lossy().into_owned())
}

const SHEET_COLS: usize = 4;
const SHEET_ROWS: usize = 3;
/// 4x384 + 3x6 gap = 1554px wide: under the ~1568px long side vision models keep without downscaling.
const CELL: (usize, usize) = (384, 288);
const GAP: usize = 6;

/// Tiles photos (at most 12) into one JPEG, row by row, each cell labeled with its 1-based number in the top-left.
pub fn contact_sheet(photos: &[&str], out: &Path) -> Result<(), String> {
    let (w, h) = CELL;
    let mut a: Vec<String> = vec!["-y".into(), "-v".into(), "error".into()];
    let mut graph = String::new();
    for (k, p) in photos.iter().enumerate() {
        a.extend(["-i".into(), p.to_string()]);
        graph += &format!(
            "[{k}:v]scale={w}:{h}:force_original_aspect_ratio=decrease,pad={w}:{h}:-1:-1,setsar=1,format=yuvj420p,\
             drawtext=fontfile='C\\:/Windows/Fonts/arialbd.ttf':text='{}':x=6:y=6:fontsize=44:fontcolor=yellow:box=1:boxcolor=black@0.75:boxborderw=8[c{k}];",
            k + 1
        );
    }
    let layout: Vec<String> = (0..photos.len()).map(|k| format!("{}_{}", k % SHEET_COLS * (w + GAP), k / SHEET_COLS * (h + GAP))).collect();
    graph += &format!("{}xstack=inputs={}:layout={}:fill=gray", (0..photos.len()).map(|k| format!("[c{k}]")).collect::<String>(), photos.len(), layout.join("|"));
    a.extend(["-filter_complex".into(), graph, "-frames:v".into(), "1".into(), "-q:v".into(), "3".into(), out.to_string_lossy().into_owned()]);
    crate::ff::ffmpeg(&a.iter().map(String::as_str).collect::<Vec<_>>()).map(|_| ())
}

/// Validates an edited `edit.json` against the known sources and returns the clips in play order.
pub fn import(text: &str, sources: &[Source]) -> Result<Vec<Clip>, String> {
    let v: Value = serde_json::from_str(text).map_err(|_| "편집안이 올바른 JSON이 아닙니다.".to_string())?;
    let list = v["clips"].as_array().filter(|l| !l.is_empty() && v["version"] == 1 && v["projectId"] == project_id(sources));
    let list = list.ok_or("편집안 버전, 프로젝트 또는 clips를 확인해 주세요.")?;
    list.iter().map(|e| {
        let (id, start, dur) = (e["sourceId"].as_str(), e["startMs"].as_i64(), e["durationMs"].as_i64());
        let (Some(id), Some(start), Some(dur)) = (id, start, dur) else { return Err("클립의 소스, 시작 시간 또는 길이가 잘못되었습니다.".to_string()) };
        if start < 0 || dur <= 0 || e.get("subtitleText").is_some_and(|t| !t.is_string()) {
            return Err("클립의 시작 시간, 길이 또는 자막이 잘못되었습니다.".into());
        }
        let s = sources.iter().find(|s| s.path == id).ok_or_else(|| format!("분석된 소스가 아닙니다: {id}"))?;
        if s.kind == "photo" && start != 0 {
            return Err("사진의 시작 시간은 0이어야 합니다.".into());
        }
        if s.kind == "video" && (start + dur) as f64 > s.duration * 1000.0 + 1.0 {
            return Err(format!("영상 길이를 벗어난 구간입니다: {id}"));
        }
        Ok(Clip { source_id: id.into(), start: start as f64 / 1000.0, dur: dur as f64 / 1000.0, subtitle: e["subtitleText"].as_str().map(String::from) })
    }).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    fn src(path: &str, kind: &str, dur: f64) -> Source {
        Source { path: path.into(), kind: kind.into(), taken_at: String::new(), duration: dur, reference: None, speech: vec![], candidates: vec![] }
    }

    #[test]
    fn export_then_import_roundtrip_and_rejections() {
        let sources = vec![src("a.mp4", "video", 10.0), src("b.jpg", "photo", 0.0)];
        let tl = vec![Clip { source_id: "b.jpg".into(), start: 0.0, dur: 2.0, subtitle: None }, Clip { source_id: "a.mp4".into(), start: 3.0, dur: 4.0, subtitle: Some("안녕".into()) }];
        let d = std::env::temp_dir().join("autovlog_exchange_test");
        let _ = std::fs::remove_dir_all(&d);
        let dir = export(&d, "e", &sources, &tl, &Brief { target: 6.0, request: " 밝게, 바다 위주 ".into() }).unwrap();
        let b: Value = serde_json::from_str(&std::fs::read_to_string(Path::new(&dir).join("bundle.json")).unwrap()).unwrap();
        assert_eq!((b["targetDurationMs"].as_i64(), b["request"].as_str()), (Some(6000), Some("밝게, 바다 위주")));
        for f in ["bundle.json", "edit.json", "SKILL.md"] {
            assert!(Path::new(&dir).join(f).exists(), "{f}");
        }
        // the unedited edit.json (no subtitles) returns the same order and ranges
        let got = import(&std::fs::read_to_string(Path::new(&dir).join("edit.json")).unwrap(), &sources).unwrap();
        assert_eq!(got.iter().map(|c| (c.source_id.as_str(), c.start, c.dur)).collect::<Vec<_>>(), vec![("b.jpg", 0.0, 2.0), ("a.mp4", 3.0, 4.0)]);
        let id = project_id(&sources);
        let edit = |clip: &str| format!(r#"{{"version":1,"projectId":"{id}","clips":[{clip}]}}"#);
        assert!(import(&edit(r#"{"sourceId":"a.mp4","startMs":8000,"durationMs":3000}"#), &sources).is_err(), "past the end");
        assert!(import(&edit(r#"{"sourceId":"x.mp4","startMs":0,"durationMs":1000}"#), &sources).is_err(), "unknown source");
        assert!(import(&edit(r#"{"sourceId":"b.jpg","startMs":500,"durationMs":1000}"#), &sources).is_err(), "photo offset");
        assert!(import(&edit(r#"{"sourceId":"a.mp4","startMs":0,"durationMs":0}"#), &sources).is_err(), "zero length");
        assert!(import(&edit(r#"{"sourceId":"a.mp4","startMs":0,"durationMs":1000,"subtitleText":"씬"}"#), &sources).unwrap()[0].subtitle.as_deref() == Some("씬"));
        assert!(import("not json", &sources).is_err());
        assert!(import(&format!(r#"{{"version":1,"projectId":"other","clips":[{{"sourceId":"a.mp4","startMs":0,"durationMs":1000}}]}}"#), &sources).is_err(), "other project");
    }

    #[test]
    fn photos_share_numbered_sheets_and_import_still_validates() {
        let d = std::env::temp_dir().join("autovlog_sheet_test");
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        let mut sources = vec![];
        for k in 0..14 {
            let p = d.join(format!("p{k}.jpg"));
            let size = if k % 2 == 0 { "800x600" } else { "600x900" }; // landscape and portrait
            crate::ff::ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", &format!("testsrc=s={size}"), "-frames:v", "1", p.to_str().unwrap()]).unwrap();
            sources.push(Source { reference: Some(p.to_string_lossy().into()), ..src(&p.to_string_lossy(), "photo", 0.0) });
        }
        let vid = d.join("v.jpg");
        std::fs::copy(d.join("p0.jpg"), &vid).unwrap();
        sources.push(Source { reference: Some(vid.to_string_lossy().into()), ..src("v.mp4", "video", 10.0) });
        let tl = vec![Clip { source_id: sources[13].path.clone(), start: 0.0, dur: 2.0, subtitle: None }];
        let dir = PathBuf::from(export(&d, "e", &sources, &tl, &Brief { target: 10.0, ..Default::default() }).unwrap());
        let b: Value = serde_json::from_str(&std::fs::read_to_string(dir.join("bundle.json")).unwrap()).unwrap();
        let m = |i: usize| (b["media"][i]["referenceImage"].as_str().unwrap().to_string(), b["media"][i]["sheetCell"].as_u64());
        assert_eq!(m(0), ("photos_sheet_0.jpg".into(), Some(1)));
        assert_eq!(m(11), ("photos_sheet_0.jpg".into(), Some(12)));
        assert_eq!(m(13), ("photos_sheet_1.jpg".into(), Some(2)));
        assert_eq!(m(14), ("reference_14.jpg".into(), None), "video keeps its own strip");
        let dims = |f: &str| {
            let v = crate::ff::ffprobe_json(&["-show_streams", dir.join(f).to_str().unwrap()]).unwrap();
            (v["streams"][0]["width"].as_u64().unwrap(), v["streams"][0]["height"].as_u64().unwrap())
        };
        assert_eq!(dims("photos_sheet_0.jpg"), (1554, 876));
        assert_eq!(dims("photos_sheet_1.jpg"), (774, 288));
        assert!(!dir.join("reference_0.jpg").exists());
        let got = import(&std::fs::read_to_string(dir.join("edit.json")).unwrap(), &sources).unwrap();
        assert_eq!(got[0].source_id, sources[13].path);
        // a single photo is sent as itself
        let dir = PathBuf::from(export(&d, "one", &sources[..1], &tl[..0], &Brief::default()).unwrap());
        let b: Value = serde_json::from_str(&std::fs::read_to_string(dir.join("bundle.json")).unwrap()).unwrap();
        assert_eq!((b["media"][0]["referenceImage"].as_str(), b["media"][0]["sheetCell"].as_u64()), (Some("reference_0.jpg"), None));
    }
}
