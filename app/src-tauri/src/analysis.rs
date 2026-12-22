//! Per-video recommended segments from loudness and motion (ported from the Dart
//! AudioAnalyzer / TemporalHighlightAnalyzer). Analysis runs on a small proxy file,
//! which the editor also uses for preview (4K originals are too heavy for a webview).
use crate::ff::ffmpeg;
use serde::{Deserialize, Serialize};
use std::{collections::BTreeMap, path::{Path, PathBuf}};

/// Default span length: short cuts keep the vlog moving; speech stretches a pick to its sentence end (`speech::protect`).
pub const WINDOW: f64 = 2.5;
const MAX_CANDIDATES: usize = 8;

#[derive(Serialize, Deserialize, Clone, Debug, Default)]
pub struct Candidate {
    pub start: f64,
    pub end: f64,
    pub score: f64,
    pub audio: f64,
    pub motion: f64,
    /// Gemma scene score 0..1 (0 when Gemma is off)
    #[serde(default)]
    pub desc: f64,
    /// CLIP aesthetic score of the span's middle frame, 0..1 (0 when the CLIP model is off)
    #[serde(default)]
    pub aesthetic: f64,
    /// mean hand-shake 0..1 over the span
    #[serde(default)]
    pub shake: f64,
}

#[derive(Serialize, Deserialize, Clone)]
pub struct Analysis {
    pub proxy: String,
    pub candidates: Vec<Candidate>,
    /// scene-cut times (s) from scdet; candidates avoid straddling them
    #[serde(default)]
    pub cuts: Vec<f64>,
    /// per-second loudness / motion / hand-shake (0..1), for scoring any span the user picks
    #[serde(default)]
    pub audio: Vec<f64>,
    #[serde(default)]
    pub motion: Vec<f64>,
    #[serde(default)]
    pub shake: Vec<f64>,
    /// the video has a gyro track (Gyroflow can stabilize it)
    #[serde(default)]
    pub gyro: bool,
    /// bump when scoring changes so old caches are recomputed
    #[serde(default)]
    pub version: u32,
}

pub const VERSION: u32 = 7;
/// seconds of gap kept between recommended spans, so back-to-back picks collapse into the better one
const GAP: f64 = 3.0;

/// Per-second bins as a dense list.
fn dense(m: &BTreeMap<usize, f64>, secs: usize) -> Vec<f64> {
    (0..secs).map(|s| m.get(&s).copied().unwrap_or(0.0)).collect()
}

/// Mean of a per-second list over [start, end).
pub fn span_mean(b: &[f64], start: f64, end: f64) -> f64 {
    crate::shake::mean(b, start, end)
}

/// The cached analysis of a video, if any (even an older version: its bins and proxy are still usable).
pub fn cached(path: &str, cache: &Path) -> Option<Analysis> {
    std::fs::read_to_string(cache.join(format!("{}.json", cache_key(path)))).ok().and_then(|s| serde_json::from_str(&s).ok())
}

/// Seconds -> relative loudness 0..1 from `astats` + `ametadata=print` logs.
pub fn audio_bins(log: &str) -> BTreeMap<usize, f64> {
    let mut points: Vec<(f64, f64)> = vec![]; // (time, rms dB; -inf for silence)
    let mut time = None;
    for line in log.lines() {
        if let Some(i) = line.find("pts_time:") {
            time = line[i + 9..].split_whitespace().next().and_then(|s| s.parse::<f64>().ok());
        }
        if let Some(i) = line.find("Overall.RMS_level=") {
            let v = line[i + 18..].trim();
            let rms = if v == "-inf" { Some(f64::NEG_INFINITY) } else { v.parse::<f64>().ok() };
            if let (Some(t), Some(r)) = (time.take(), rms) {
                points.push((t, r));
            }
        }
    }
    let peak = points.iter().map(|p| p.1).filter(|r| r.is_finite()).fold(f64::NEG_INFINITY, f64::max);
    if !peak.is_finite() {
        return BTreeMap::new();
    }
    let mut acc: BTreeMap<usize, (f64, f64)> = BTreeMap::new();
    for (t, r) in points {
        let e = if r.is_finite() { 10f64.powf((r - peak) / 10.0) } else { 0.0 };
        let a = acc.entry(t as usize).or_default();
        a.0 += e;
        a.1 += 1.0;
    }
    let bins: BTreeMap<usize, f64> = acc.into_iter().map(|(s, (e, n))| (s, e / n)).collect();
    normalize(bins)
}

/// Seconds -> motion 0..1 from `signalstats` + `scdet` metadata. Scene cuts are not motion,
/// and badly exposed frames count less (as in the Dart analyzer).
pub fn motion_bins(meta: &str) -> (BTreeMap<usize, f64>, Vec<f64>) {
    let (mut time, mut ydif, mut yavg, mut scene) = (0.0, None, None, 0.0);
    let mut cuts: Vec<f64> = vec![];
    let mut acc: BTreeMap<usize, (f64, f64)> = BTreeMap::new();
    let mut flush = |t: f64, d: Option<f64>, a: Option<f64>, s: f64| {
        if s >= 10.0 && t > 0.0 {
            cuts.push(t);
        }
        if let (Some(d), Some(a)) = (d, a) {
            let quality = 1.0 - (2.0 * a / 255.0 - 1.0).abs();
            let m = if s >= 10.0 { 0.0 } else { quality * d / 255.0 };
            let e = acc.entry(t as usize).or_default();
            e.0 += m;
            e.1 += 1.0;
        }
    };
    for line in meta.lines() {
        let num = |key: &str| line.strip_prefix(key).and_then(|v| v.trim().parse::<f64>().ok());
        if line.starts_with("frame:") {
            flush(time, ydif.take(), yavg.take(), scene);
            scene = 0.0;
            time = line.split("pts_time:").nth(1).and_then(|s| s.trim().parse().ok()).unwrap_or(0.0);
        } else if let Some(v) = num("lavfi.signalstats.YDIF=") {
            ydif = Some(v);
        } else if let Some(v) = num("lavfi.signalstats.YAVG=") {
            yavg = Some(v);
        } else if let Some(v) = num("lavfi.scd.score=") {
            scene = v;
        }
    }
    flush(time, ydif, yavg, scene);
    (normalize(acc.into_iter().map(|(s, (e, n))| (s, e / n)).collect()), cuts)
}

fn normalize(mut b: BTreeMap<usize, f64>) -> BTreeMap<usize, f64> {
    let max = b.values().cloned().fold(0.0, f64::max);
    if max > 1e-12 {
        b.values_mut().for_each(|v| *v /= max);
    }
    b
}

/// Best WINDOW-second spans at least GAP apart by 0.6 audio + 0.4 motion, best first.
pub fn candidates(audio: &BTreeMap<usize, f64>, motion: &BTreeMap<usize, f64>, cuts: &[f64], duration: f64) -> Vec<Candidate> {
    let len = WINDOW.min(duration);
    let at = |m: &BTreeMap<usize, f64>, s: usize| m.get(&s).copied().unwrap_or(0.0);
    let n = (duration - len).max(0.0).floor() as usize + 1;
    let mut spans: Vec<Candidate> = (0..n)
        .map(|s| {
            let secs = len.ceil() as usize;
            let mean = |m| (s..s + secs).map(|i| at(m, i)).sum::<f64>() / secs as f64;
            let (a, mo) = (mean(audio), mean(motion));
            // a window that spans a scene cut shows two shots; mild penalty keeps single-scene windows ahead
            let first = cuts.partition_point(|&c| c <= s as f64 + 0.5);
            let straddles = cuts.get(first).is_some_and(|&c| c < s as f64 + len - 0.5);
            Candidate { start: s as f64, end: s as f64 + len, score: (0.6 * a + 0.4 * mo) * if straddles { 0.8 } else { 1.0 }, audio: a, motion: mo, ..Default::default() }
        })
        .collect();
    spans.sort_by(|a, b| b.score.total_cmp(&a.score).then(a.start.total_cmp(&b.start)));
    let mut out: Vec<Candidate> = vec![];
    // Reserve temporal coverage before filling remaining slots by score.
    let regions = (duration / 45.0).floor().min(8.0) as usize;
    let limit = MAX_CANDIDATES + regions;
    for i in 0..regions {
        if let Some(c) = spans.iter().find(|c| (c.start * regions as f64 / duration) as usize == i
            && out.iter().all(|o| (o.start - c.start).abs() >= len + GAP)) {
            out.push(c.clone());
        }
    }
    for c in spans {
        if out.len() < limit && out.iter().all(|o| (o.start - c.start).abs() >= len + GAP) {
            out.push(c);
        }
    }
    out.sort_by(|a,b| b.score.total_cmp(&a.score));
    out
}

pub fn analyze(src: &str, duration: f64, cache: &Path) -> Result<Analysis, String> {
    let key = cache_key(src);
    let (proxy, json) = (cache.join(format!("{key}.mp4")), cache.join(format!("{key}.json")));
    let _claim = crate::ff::claim(&key)?;
    if let Some(a) = std::fs::read_to_string(&json).ok().and_then(|s| serde_json::from_str::<Analysis>(&s).ok()) {
        if a.version == VERSION && Path::new(&a.proxy).exists() {
            return Ok(a);
        }
    }
    std::fs::create_dir_all(cache).map_err(|e| e.to_string())?;
    let (tmp, p) = (cache.join(format!("{key}.part.mp4")), proxy.to_string_lossy().into_owned());
    // a stale json (older scoring version) keeps its proxy: re-encoding 4K takes minutes
    if !proxy.exists() {
    ffmpeg(&["-y", "-v", "error", "-i", src, "-vf", "scale=640:-2", "-c:v", "libx264", "-preset", "ultrafast",
        "-crf", "30", "-g", "12", "-c:a", "aac", "-b:a", "96k", "-ar", "48000", "-ac", "2", "-movflags", "+faststart",
        "-f", "mp4", tmp.to_str().unwrap()]).inspect_err(|_| { let _ = std::fs::remove_file(&tmp); })?;
    std::fs::rename(&tmp, &proxy).map_err(|e| e.to_string())?;
    }
    // ametadata prints to the log; metadata=print:file=- to stdout. Absent audio just yields no points.
    let audio = ffmpeg(&["-v", "info", "-nostats", "-i", &p, "-vn", "-af",
        "astats=metadata=1:reset=1,ametadata=print:key=lavfi.astats.Overall.RMS_level", "-f", "null", "-"])
        .map(|(_, e)| audio_bins(&e)).unwrap_or_default();
    let (meta, _) = ffmpeg(&["-v", "error", "-nostats", "-i", &p, "-an", "-vf",
        "fps=4,scale=-2:180,scdet=threshold=10,signalstats,metadata=mode=print:file=-", "-f", "null", "-"])?;
    let (motion, cuts) = motion_bins(&meta);
    let tmp = cache.join("tmp").join(&key);
    let shake = crate::shake::measure(&p, &tmp).unwrap_or_default();
    let gyro = crate::gyro::has_gyro(src, &tmp);
    let secs = duration.ceil() as usize;
    let mut cands = candidates(&audio, &motion, &cuts, duration);
    let mids: Vec<f64> = cands.iter().map(|c| (c.start + c.end) / 2.0).collect();
    let embs = crate::clip::embed(cache, &key, &p, &mids);
    for (c, e) in cands.iter_mut().zip(embs) {
        c.shake = span_mean(&shake, c.start, c.end);
        c.aesthetic = e.map_or(0.0, |e| crate::clip::norm(e.aesthetic));
    }
    // the steps above read a stopped tool as "nothing found": that must not become the cached analysis
    crate::ff::go_on()?;
    let a = Analysis { proxy: p, candidates: cands, cuts, audio: dense(&audio, secs), motion: dense(&motion, secs), shake, gyro, version: VERSION };
    let _ = std::fs::write(&json, serde_json::to_string(&a).unwrap());
    Ok(a)
}

/// Frames in the track's thumbnail strip (about one per 64px of a 900px track).
const THUMBS: usize = 14;

/// Thumbnail strip and waveform pictures of a proxy for the editor track, made once and cached next to it.
/// Either is "" when it can't be made (e.g. no audio track -> no waveform).
pub fn strip(proxy: &str, duration: f64) -> (String, String) {
    let p = Path::new(proxy);
    // keyframes only (the proxy has one every 12 frames, enough to fill the strip): decoding every frame is the slow part
    let vf = format!("fps={THUMBS}/{:.3},scale=-2:72,tile={THUMBS}x1,format=yuvj420p", duration.max(0.1));
    let thumbs = picture(p.with_extension("strip.jpg"), &["-skip_frame", "nokey", "-i", proxy, "-an", "-vf", &vf, "-frames:v", "1", "-q:v", "4"]);
    // dynaudnorm: quiet camera audio would otherwise draw as a flat line
    let wave = picture(p.with_extension("wave.png"), &["-i", proxy, "-filter_complex", "aformat=channel_layouts=mono,dynaudnorm,showwavespic=s=1200x80:scale=sqrt:colors=0x55554f", "-frames:v", "1"]);
    (thumbs, wave)
}

/// Denser strip for a zoomed-in timeline: about 2 frames a second (the proxy's keyframe rate), one row of
/// `n` frames 60 px tall, made only when asked and cached. Returns (path, n); path "" when it can't be made.
/// ponytail: 400 frames max keeps the jpeg under its 65535 px width; a video over ~3 min gets sparser frames.
pub fn frames(proxy: &str, duration: f64) -> (String, usize) {
    let n = ((duration * 2.0).ceil() as usize).clamp(THUMBS, 400);
    let vf = format!("fps={n}/{:.3},scale=-2:60,tile={n}x1,format=yuvj420p", duration.max(0.1));
    (picture(Path::new(proxy).with_extension(format!("frames{n}.jpg")), &["-skip_frame", "nokey", "-i", proxy, "-an", "-vf", &vf, "-frames:v", "1", "-q:v", "5"]), n)
}

/// ffmpeg `args` into `out` unless it is already there (written via a .part file so a crash leaves nothing half made).
fn picture(out: PathBuf, args: &[&str]) -> String {
    if !out.exists() {
        let tmp = out.with_extension(format!("part.{}", out.extension().unwrap().to_string_lossy()));
        let mut a = vec!["-y", "-v", "error"];
        a.extend_from_slice(args);
        a.push(tmp.to_str().unwrap());
        if ffmpeg(&a).is_err() || std::fs::rename(&tmp, &out).is_err() {
            return String::new();
        }
    }
    out.to_string_lossy().into_owned()
}

pub fn cache_key(src: &str) -> String {
    use std::hash::{Hash, Hasher};
    let m = Path::new(src).metadata().ok();
    let mut h = std::collections::hash_map::DefaultHasher::new();
    (src, m.as_ref().map(|m| m.len()), m.and_then(|m| m.modified().ok())).hash(&mut h);
    format!("{:016x}", h.finish())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Stopped while the proxy is encoded, then while it is measured: nothing half made is left to be read as a result,
    /// a finished proxy is used again, and the next run gives the full analysis.
    #[test]
    fn a_stopped_analysis_leaves_no_false_cache() {
        let dir = std::env::temp_dir().join("autovlog_stop_test");
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let src = dir.join("a.mp4").to_string_lossy().into_owned();
        ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=1920x1080:rate=30:duration=40", "-f", "lavfi", "-i", "sine=frequency=440:duration=40",
            "-c:v", "libx264", "-preset", "ultrafast", "-c:a", "aac", &src]).unwrap();
        let cache = dir.join("cache");
        let key = cache_key(&src);
        let (proxy, part, json) = (cache.join(format!("{key}.mp4")), cache.join(format!("{key}.part.mp4")), cache.join(format!("{key}.json")));
        let stop_when = |job: &'static str, seen: &Path| {
            let (s, c) = (src.clone(), cache.clone());
            let run = std::thread::spawn(move || crate::ff::with_job(Some(job.into()), || analyze(&s, 40.0, &c)));
            let t = std::time::Instant::now();
            while !seen.exists() { assert!(t.elapsed().as_secs() < 60 && !run.is_finished()); std::thread::sleep(std::time::Duration::from_millis(5)); }
            let t = std::time::Instant::now();
            crate::ff::stop(job.into());
            assert!(run.join().unwrap().is_err());
            println!("{job}: ffmpeg gone {} ms after the stop", t.elapsed().as_millis());
            assert!(!json.exists() && !part.exists());
        };
        stop_when("while encoding", &part);
        assert!(!proxy.exists());
        stop_when("while measuring", &proxy);
        let made = std::fs::metadata(&proxy).unwrap().modified().unwrap();
        let a = analyze(&src, 40.0, &cache).unwrap();
        assert_eq!(std::fs::metadata(&proxy).unwrap().modified().unwrap(), made, "the finished proxy is used again");
        assert!(json.exists() && a.audio.len() == 40 && a.audio.iter().any(|v| *v > 0.0) && !a.shake.is_empty());
        let _ = std::fs::remove_dir_all(&dir);
    }
    #[test]
    fn loud_busy_second_wins_and_spans_do_not_overlap() {
        let log: String = (0..30)
            .map(|s| format!("frame:{s} pts:0 pts_time:{s}.0\nlavfi.astats.Overall.RMS_level={}\n", if s == 20 { -10 } else { -50 }))
            .collect();
        let a = audio_bins(&log);
        let c = candidates(&a, &BTreeMap::new(), &[], 30.0);
        assert!(c[0].start <= 20.0 && c[0].end > 20.0);
        assert!(c.iter().enumerate().all(|(i, x)| c[i + 1..].iter().all(|y| (x.start - y.start).abs() >= 4.0)));
        let short = candidates(&BTreeMap::new(), &BTreeMap::new(), &[], 2.5);
        assert_eq!((short[0].start, short[0].end), (0.0, 2.5));
    }

    #[test]
    fn touching_spans_keep_only_the_better_one() {
        // loud at 10-13 s (best) and 14-17 s (second): touching windows, so only the 10 s one survives
        let a: BTreeMap<usize, f64> = (0..30).map(|s| (s, match s { 10..=13 => 1.0, 14..=17 => 0.9, _ => 0.0 })).collect();
        let c = candidates(&a, &BTreeMap::new(), &[], 30.0);
        assert_eq!(c[0].start, 10.0);
        assert!(c.iter().all(|x| x.start == 10.0 || (x.start - 10.0).abs() >= WINDOW + GAP));
        assert!(c.iter().enumerate().all(|(i, x)| c[i + 1..].iter().all(|y| (x.start - y.start).abs() >= WINDOW + GAP)));
    }

    #[test]
    fn strip_makes_thumbnails_and_waveform_once() {
        let dir = std::env::temp_dir().join("autovlog_strip_test");
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let (src, mute) = (dir.join("a.mp4"), dir.join("mute.mp4"));
        ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "testsrc=size=320x180:rate=24:duration=6", "-f", "lavfi", "-i", "sine=frequency=440:duration=6",
            "-c:v", "libx264", "-g", "12", "-c:a", "aac", src.to_str().unwrap()]).unwrap();
        let (t, w) = strip(src.to_str().unwrap(), 6.0);
        let width = |f: &str| crate::ff::ffprobe_json(&["-show_entries", "stream=width", f]).unwrap()["streams"][0]["width"].as_i64().unwrap();
        assert_eq!(width(&t), 128 * THUMBS as i64, "one 128x72 frame per tile");
        assert_eq!(width(&w), 1200);
        let made = std::fs::metadata(&t).unwrap().modified().unwrap();
        assert_eq!(strip(src.to_str().unwrap(), 6.0).0, t);
        assert_eq!(std::fs::metadata(&t).unwrap().modified().unwrap(), made, "cached, not made again");
        // no audio track: thumbnails still, no waveform
        ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "testsrc=size=320x180:rate=24:duration=3", "-c:v", "libx264", "-g", "12", mute.to_str().unwrap()]).unwrap();
        let (t, w) = strip(mute.to_str().unwrap(), 3.0);
        assert!(!t.is_empty() && w.is_empty(), "{t:?} {w:?}");
        // zoomed-in frames: 2 a second, at least the strip's count
        let (f, n) = frames(src.to_str().unwrap(), 6.0);
        assert_eq!((width(&f), n), (106 * THUMBS as i64, THUMBS), "14 frames of 106x60");
        assert_eq!(frames(src.to_str().unwrap(), 30.0).1, 60);
    }
}
