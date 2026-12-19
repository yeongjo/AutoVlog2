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
    /// what the AI looks at: the photo itself, or the video's proxy (made into a per-second scene sheet)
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
    /// the AI's one-line reason for this span ("로컬 후보" when its span was invalid and replaced)
    #[serde(default)]
    pub reason: Option<String>,
}

/// What the owner asked for: target length (seconds) and a one-line request (mood, scenes to stress; may be empty).
#[derive(Deserialize, Clone, Default)]
pub struct Brief {
    pub target: f64,
    #[serde(default)]
    pub request: String,
    /// timeline clips (by index) the owner pinned: the AI is told to keep them, and the screen puts them back if it did not
    #[serde(default)]
    pub pinned: Vec<usize>,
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

/// Seconds rounded to 0.1, for the bundle's per-second analysis (matches the scene sheet's numbers).
fn sec(s: f64) -> f64 {
    (s * 10.0).round() / 10.0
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
        let scene = (s.kind == "video").then_some(refs[i]).flatten().and_then(|p| {
            let f = format!("scenes_{i}.jpg");
            let times = samples(s);
            sheet(p, &times, &dir.join(&f)).ok().map(|_| (f, times))
        });
        let (reference, sheet_cell) = match &cell[i] {
            Some((f, k)) => (Some(f.clone()), Some(*k)),
            None if s.kind == "video" => (scene.as_ref().map(|x| x.0.clone()), None),
            // one photo, or a sheet ffmpeg could not make: the image is copied as is
            None => (refs[i].map(|r| {
                let f = format!("reference_{i}.{}", Path::new(r).extension().and_then(|e| e.to_str()).unwrap_or("jpg"));
                std::fs::copy(r, dir.join(&f)).map(|_| f)
            }).transpose().map_err(|e| e.to_string())?, None),
        };
        media.push(json!({
            "source": {"path": s.path, "type": s.kind, "duration": ms(s.duration), "takenAt": s.taken_at},
            "analysis": {
                "highlights": s.candidates.iter().take(16).map(|c| json!({"startSec": sec(c.start), "endSec": sec(c.end), "score": sec(c.score * 10.0) / 10.0})).collect::<Vec<_>>(),
                "subtitles": speech_sample(s).map(|g| json!({"startSec": sec(g.start), "endSec": sec(g.end), "text": g.text})).collect::<Vec<_>>(),
            },
            "referenceImage": reference,
            "sheetCell": sheet_cell,
            "sceneStepSec": scene.as_ref().filter(|x| x.1 == scene_secs(s.duration)).map(|_| scene_step(s.duration)),
            "sceneSeconds": scene.map(|x| x.1),
        }));
    }
    let clips = |with_sub: bool| -> Vec<Value> {
        timeline.iter().enumerate().map(|(i, c)| {
            let mut v = json!({"sourceId": c.source_id, "startMs": ms(c.start), "durationMs": ms(c.dur)});
            if with_sub {
                if let Some(t) = &c.subtitle { v["subtitleText"] = json!(t); }
                if brief.pinned.contains(&i) { v["pinned"] = json!(true); }
            }
            v
        }).collect()
    };
    let w = |f: &str, v: Value| std::fs::write(dir.join(f), serde_json::to_string_pretty(&v).unwrap()).map_err(|e| e.to_string());
    w("bundle.json", json!({"version": 1, "projectId": id, "targetDurationMs": ms(brief.target), "request": brief.request.trim(), "media": media, "timeline": {"clips": clips(true)}}))?;
    w("edit.json", json!({"version": 1, "projectId": id, "clips": clips(false)}))?;
    std::fs::write(dir.join("SKILL.md"), SKILL).map_err(|e| e.to_string())?;
    // token budget check: bundle size and how many images the AI gets (one sheet per video, one per 12 photos)
    let bytes = std::fs::metadata(dir.join("bundle.json")).map_or(0, |m| m.len());
    let images = std::fs::read_dir(&dir).map_or(0, |d| d.flatten().filter(|e| e.path().extension().is_some_and(|x| x == "jpg" || x == "png")).count());
    let line = format!("{} bundle.json {bytes} bytes, {images} images, {} sources\n", dir.display(), sources.len());
    use std::io::Write;
    let _ = std::fs::OpenOptions::new().create(true).append(true).open(parent.join("exchange.log")).and_then(|mut f| f.write_all(line.as_bytes()));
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

/// Scene sheet: at most this many cells (8 x 6 of 192x108 + 4px gaps = 1564px wide, under ~1568px).
const SCENE_COLS: usize = 8;
const SCENE_CELLS: usize = 48;
const SCENE_CELL: (usize, usize) = (192, 108);

/// Seconds between scene-sheet cells: 1, or more for a video longer than SCENE_CELLS seconds.
pub fn scene_step(duration: f64) -> usize {
    ((duration / SCENE_CELLS as f64).ceil() as usize).max(1)
}

/// The second each scene-sheet cell shows, row by row (its yellow label).
pub fn scene_secs(duration: f64) -> Vec<usize> {
    let step = scene_step(duration);
    let n = ((duration / step as f64).ceil() as usize).clamp(1, SCENE_CELLS);
    (0..n).map(|k| k * step).collect()
}

// Keep speech around the top picks first, then cover the remaining clock.
fn speech_sample(s: &Source) -> impl Iterator<Item = &crate::speech::Seg> {
    let mut ids = std::collections::BTreeSet::new();
    let n = s.speech.len();
    for i in 0..n.min(48) { ids.insert(i * (n - 1) / n.clamp(2, 48).saturating_sub(1)); }
    for c in s.candidates.iter().take(16) {
        for (i, _) in s.speech.iter().enumerate().filter(|(_,g)| g.end > c.start && g.start < c.end).take(1) {
            ids.insert(i);
        }
    }
    ids.into_iter().map(|i| &s.speech[i])
}

fn samples(s: &Source) -> Vec<usize> {
    if s.duration <= SCENE_CELLS as f64 || s.candidates.is_empty() { return scene_secs(s.duration); }
    let mut times = std::collections::BTreeSet::new();
    let last = s.duration.ceil() as usize - 1;
    for i in 0..32 { times.insert(i * last / 31); }
    for c in s.candidates.iter().take(16) {
        times.insert((((c.start + c.end) / 2.) as usize).min(last));
    }
    times.into_iter().collect()
}

#[cfg(test)]
pub fn scene_sheet(video: &str, duration: f64, out: &Path) -> Result<usize, String> {
    sheet(video, &scene_secs(duration), out).map(|_| scene_step(duration))
}

fn sheet(video: &str, times: &[usize], out: &Path) -> Result<(), String> {
    let n = times.len();
    let select = times.iter().map(|t| format!("eq(n,{t})")).collect::<Vec<_>>().join("+");
    let (w, h) = SCENE_CELL;
    let (cols, rows) = (n.min(SCENE_COLS), n.div_ceil(SCENE_COLS));
    // keyframes only (the proxy has one every 12 frames): a frame is at most ~0.2 s off its label
    let vf = format!(
        "fps=1:round=up,select='{select}',scale={w}:{h}:force_original_aspect_ratio=decrease,pad={w}:{h}:-1:-1,setsar=1,format=yuvj420p,\
         drawtext=fontfile='C\\:/Windows/Fonts/arialbd.ttf':text='%{{eif\\:t\\:d}}':x=4:y=4:fontsize=26:fontcolor=yellow:box=1:boxcolor=black@0.75:boxborderw=4,\
         tile={cols}x{rows}:padding=4:color=gray"
    );
    crate::ff::ffmpeg(&["-y", "-v", "error", "-skip_frame", "nokey", "-i", video, "-an", "-vf", &vf, "-frames:v", "1", "-q:v", "3", out.to_str().unwrap()]).map(|_| ())
}

/// Shortest AI pick kept as is (the longest is `speech::MAX_LEN`).
const AI_MIN: f64 = 2.0;

/// A video's local pick: its best recommended span, else its start.
pub fn local_pick(s: &Source) -> (f64, f64) {
    s.candidates.first().map_or((0.0, crate::analysis::WINDOW.min(s.duration)), |c| (c.start, c.end))
}

/// Validates an edited `edit.json` against the known sources and returns the clips in play order.
pub fn import(text: &str, sources: &[Source]) -> Result<Vec<Clip>, String> {
    read(text, sources, None)
}

/// Like `import`, for a subscription AI's answer: a video span outside the video or outside 2–8 s becomes the
/// video's local pick, and every video span is kept off mid-sentence (`speech::protect`). `pinned` spans pass as they are.
pub fn import_ai(text: &str, sources: &[Source], pinned: &[&Clip]) -> Result<Vec<Clip>, String> {
    read(text, sources, Some(pinned))
}

fn read(text: &str, sources: &[Source], ai: Option<&[&Clip]>) -> Result<Vec<Clip>, String> {
    let v: Value = serde_json::from_str(text).map_err(|_| "편집안이 올바른 JSON이 아닙니다.".to_string())?;
    let list = v["clips"].as_array().filter(|l| !l.is_empty() && v["version"] == 1 && v["projectId"] == project_id(sources));
    let list = list.ok_or("편집안 버전, 프로젝트 또는 clips를 확인해 주세요.")?;
    list.iter().map(|e| {
        let (id, start, dur) = (e["sourceId"].as_str(), e["startMs"].as_i64(), e["durationMs"].as_i64());
        let (Some(id), Some(start), Some(dur)) = (id, start, dur) else { return Err("클립의 소스, 시작 시간 또는 길이가 잘못되었습니다.".to_string()) };
        if e.get("subtitleText").is_some_and(|t| !t.is_string()) {
            return Err("클립의 시작 시간, 길이 또는 자막이 잘못되었습니다.".into());
        }
        let s = sources.iter().find(|s| s.path == id).ok_or_else(|| format!("분석된 소스가 아닙니다: {id}"))?;
        let (subtitle, reason) = (e["subtitleText"].as_str().map(String::from), e["reason"].as_str().map(String::from));
        let kept = ai.is_some_and(|p| p.iter().any(|c| c.source_id == id && (ms(c.start) - start).abs() <= 1 && (ms(c.dur) - dur).abs() <= 1));
        if ai.is_some() && !kept && s.kind == "video" {
            let (a, d) = (start as f64 / 1000.0, dur as f64 / 1000.0);
            let fits = a >= 0.0 && a + d <= s.duration + 0.001 && (AI_MIN - 0.05..=crate::speech::MAX_LEN + 0.05).contains(&d);
            let (a, b) = if fits { (a, a + d) } else { local_pick(s) };
            let (a, b) = crate::speech::protect(a, b, &s.speech, s.duration);
            // a replaced span drops the AI's caption: it was written for other words
            return Ok(if fits { Clip { source_id: id.into(), start: a, dur: b - a, subtitle, reason } }
                else { Clip { source_id: id.into(), start: a, dur: b - a, subtitle: None, reason: Some("로컬 후보".into()) } });
        }
        if start < 0 || dur <= 0 {
            return Err("클립의 시작 시간, 길이 또는 자막이 잘못되었습니다.".into());
        }
        if s.kind == "photo" && start != 0 {
            return Err("사진의 시작 시간은 0이어야 합니다.".into());
        }
        if s.kind == "video" && (start + dur) as f64 > s.duration * 1000.0 + 1.0 {
            return Err(format!("영상 길이를 벗어난 구간입니다: {id}"));
        }
        Ok(Clip { source_id: id.into(), start: start as f64 / 1000.0, dur: dur as f64 / 1000.0, subtitle, reason })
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
        let tl = vec![Clip { source_id: "b.jpg".into(), start: 0.0, dur: 2.0, subtitle: None, reason: None }, Clip { source_id: "a.mp4".into(), start: 3.0, dur: 4.0, subtitle: Some("안녕".into()), reason: None }];
        let d = std::env::temp_dir().join("autovlog_exchange_test");
        let _ = std::fs::remove_dir_all(&d);
        let dir = export(&d, "e", &sources, &tl, &Brief { target: 6.0, request: " 밝게, 바다 위주 ".into(), pinned: vec![1] }).unwrap();
        let b: Value = serde_json::from_str(&std::fs::read_to_string(Path::new(&dir).join("bundle.json")).unwrap()).unwrap();
        assert_eq!((b["targetDurationMs"].as_i64(), b["request"].as_str()), (Some(6000), Some("밝게, 바다 위주")));
        assert_eq!((b["timeline"]["clips"][0]["pinned"].as_bool(), b["timeline"]["clips"][1]["pinned"].as_bool()), (None, Some(true)));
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
        let vid = d.join("v.mp4");
        crate::ff::ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "testsrc=s=320x180:r=24:d=10", "-c:v", "libx264", "-g", "12", vid.to_str().unwrap()]).unwrap();
        sources.push(Source { reference: Some(vid.to_string_lossy().into()), ..src("v.mp4", "video", 10.0) });
        let tl = vec![Clip { source_id: sources[13].path.clone(), start: 0.0, dur: 2.0, subtitle: None, reason: None }];
        let dir = PathBuf::from(export(&d, "e", &sources, &tl, &Brief { target: 10.0, ..Default::default() }).unwrap());
        let b: Value = serde_json::from_str(&std::fs::read_to_string(dir.join("bundle.json")).unwrap()).unwrap();
        let m = |i: usize| (b["media"][i]["referenceImage"].as_str().unwrap().to_string(), b["media"][i]["sheetCell"].as_u64());
        assert_eq!(m(0), ("photos_sheet_0.jpg".into(), Some(1)));
        assert_eq!(m(11), ("photos_sheet_0.jpg".into(), Some(12)));
        assert_eq!(m(13), ("photos_sheet_1.jpg".into(), Some(2)));
        assert_eq!(m(14), ("scenes_14.jpg".into(), None), "a video gets its own scene sheet");
        assert_eq!(b["media"][14]["sceneStepSec"].as_u64(), Some(1));
        let dims = |f: &str| {
            let v = crate::ff::ffprobe_json(&["-show_streams", dir.join(f).to_str().unwrap()]).unwrap();
            (v["streams"][0]["width"].as_u64().unwrap(), v["streams"][0]["height"].as_u64().unwrap())
        };
        assert_eq!(dims("photos_sheet_0.jpg"), (1554, 876));
        assert_eq!(dims("photos_sheet_1.jpg"), (774, 288));
        assert_eq!(dims("scenes_14.jpg"), (1564, 220));
        assert!(std::fs::read_to_string(d.join("exchange.log")).unwrap().contains("3 images, 15 sources"), "two photo sheets + one scene sheet");
        assert!(!dir.join("reference_0.jpg").exists());
        let got = import(&std::fs::read_to_string(dir.join("edit.json")).unwrap(), &sources).unwrap();
        assert_eq!(got[0].source_id, sources[13].path);
        // a single photo is sent as itself
        let dir = PathBuf::from(export(&d, "one", &sources[..1], &tl[..0], &Brief::default()).unwrap());
        let b: Value = serde_json::from_str(&std::fs::read_to_string(dir.join("bundle.json")).unwrap()).unwrap();
        assert_eq!((b["media"][0]["referenceImage"].as_str(), b["media"][0]["sheetCell"].as_u64()), (Some("reference_0.jpg"), None));
    }

    #[test]
    fn long_video_keeps_coverage_and_picks_within_budget() {
        let mut s = src("a", "video", 3600.);
        s.candidates = crate::analysis::candidates(&Default::default(), &Default::default(), &[], s.duration);
        assert!(s.candidates.iter().any(|c| c.start > 3000.));
        let times = samples(&s);
        assert!(times.len() <= 48 && times.contains(&1) && times.contains(&3599));
        s.speech = (0..900).map(|i| crate::speech::Seg { start: i as f64, end: i as f64 + 1., text: String::new() }).collect();
        assert!(speech_sample(&s).count() <= 64);
    }

    #[test]
    fn scene_sheet_cells_map_to_seconds() {
        assert_eq!(scene_secs(10.0), (0..10).collect::<Vec<_>>());
        assert_eq!(scene_secs(10.5), (0..=10).collect::<Vec<_>>());
        assert_eq!(scene_secs(48.0).len(), 48);
        assert_eq!((scene_step(100.0), scene_secs(100.0).len(), *scene_secs(100.0).last().unwrap()), (3, 34, 99));
        assert_eq!((scene_step(3000.0), scene_secs(3000.0).len()), (63, 48), "long video: wider step, never more than 48 cells");
        assert_eq!(scene_secs(0.4), vec![0]);
        // a real sheet: even seconds black, odd seconds white, so cell k must have k's parity
        let d = std::env::temp_dir().join("autovlog_scene_test");
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        let (v, out) = (d.join("v.mp4"), d.join("scenes.jpg"));
        crate::ff::ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "color=c=black:s=320x180:r=24:d=10,format=yuv420p,geq=lum='mod(floor(T),2)*255':cb=128:cr=128",
            "-c:v", "libx264", "-g", "12", v.to_str().unwrap()]).unwrap();
        assert_eq!(scene_sheet(v.to_str().unwrap(), 10.0, &out).unwrap(), 1);
        let probe = crate::ff::ffprobe_json(&["-show_streams", out.to_str().unwrap()]).unwrap();
        assert_eq!((probe["streams"][0]["width"].as_u64(), probe["streams"][0]["height"].as_u64()), (Some(1564), Some(220)));
        for k in 0..10 {
            let (x, y) = (k % 8 * 196 + 120, k / 8 * 112 + 50); // cell center-right, clear of the label
            let (meta, _) = crate::ff::ffmpeg(&["-v", "error", "-i", out.to_str().unwrap(), "-vf", &format!("crop=40:40:{x}:{y},signalstats,metadata=mode=print:file=-"), "-f", "null", "-"]).unwrap();
            let yavg: f64 = meta.lines().find_map(|l| l.strip_prefix("lavfi.signalstats.YAVG=")).unwrap().trim().parse().unwrap();
            assert_eq!(yavg > 128.0, k % 2 == 1, "cell {k}: {yavg}");
        }
    }

    #[test]
    fn ai_spans_outside_rules_fall_back_to_the_local_pick() {
        let seg = crate::speech::Seg { start: 11.0, end: 14.0, text: "말".into() };
        let cand = crate::analysis::Candidate { start: 10.0, end: 12.5, ..Default::default() };
        let sources = vec![Source { speech: vec![seg], candidates: vec![cand], ..src("a.mp4", "video", 30.0) }, src("b.jpg", "photo", 0.0)];
        let id = project_id(&sources);
        let pinned = Clip { source_id: "a.mp4".into(), start: 20.0, dur: 1.2, subtitle: None, reason: None };
        let get = |clip: &str| import_ai(&format!(r#"{{"version":1,"projectId":"{id}","clips":[{clip}]}}"#), &sources, &[&pinned]).unwrap().remove(0);
        let kept = get(r#"{"sourceId":"a.mp4","startMs":5000,"durationMs":3000,"reason":"웃음","subtitleText":"하하"}"#);
        assert_eq!((kept.start, kept.dur, kept.reason.as_deref(), kept.subtitle.as_deref()), (5.0, 3.0, Some("웃음"), Some("하하")));
        // too long, too short, past the end, negative: the best candidate 10–12.5, run on to the sentence end (14)
        for bad in [r#""startMs":0,"durationMs":12000"#, r#""startMs":0,"durationMs":1000"#, r#""startMs":29000,"durationMs":3000"#, r#""startMs":-500,"durationMs":3000"#] {
            let c = get(&format!(r#"{{"sourceId":"a.mp4",{bad},"subtitleText":"엉뚱"}}"#));
            assert_eq!((c.start, c.dur, c.reason.as_deref(), c.subtitle.as_deref()), (10.0, 4.0, Some("로컬 후보"), None), "{bad}");
        }
        // an AI span ending mid-sentence is protected too
        assert_eq!(get(r#"{"sourceId":"a.mp4","startMs":10000,"durationMs":2000}"#).dur, 4.0);
        // a pinned span comes back untouched even when it breaks the 2–8 s rule
        assert_eq!(get(r#"{"sourceId":"a.mp4","startMs":20000,"durationMs":1200}"#).dur, 1.2);
        // photos and unknown sources stay strict; the manual import still refuses a bad range
        assert!(import_ai(&format!(r#"{{"version":1,"projectId":"{id}","clips":[{{"sourceId":"b.jpg","startMs":500,"durationMs":1300}}]}}"#), &sources, &[]).is_err());
        assert!(import(&format!(r#"{{"version":1,"projectId":"{id}","clips":[{{"sourceId":"a.mp4","startMs":29000,"durationMs":3000}}]}}"#), &sources).is_err());
    }
}
