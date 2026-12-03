//! Per-video recommended segments from loudness and motion (ported from the Dart
//! AudioAnalyzer / TemporalHighlightAnalyzer). Analysis runs on a small proxy file,
//! which the editor also uses for preview (4K originals are too heavy for a webview).
use crate::ff::ffmpeg;
use serde::{Deserialize, Serialize};
use std::{collections::BTreeMap, path::Path};

const WINDOW: f64 = 4.0;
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

pub const VERSION: u32 = 4;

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

/// Best non-overlapping WINDOW-second spans by 0.6 audio + 0.4 motion, best first.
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
            let straddles = cuts.iter().any(|&c| c > s as f64 + 0.5 && c < s as f64 + len - 0.5);
            Candidate { start: s as f64, end: s as f64 + len, score: (0.6 * a + 0.4 * mo) * if straddles { 0.8 } else { 1.0 }, audio: a, motion: mo, ..Default::default() }
        })
        .collect();
    spans.sort_by(|a, b| b.score.total_cmp(&a.score).then(a.start.total_cmp(&b.start)));
    let mut out: Vec<Candidate> = vec![];
    for c in spans {
        if out.len() < MAX_CANDIDATES && out.iter().all(|o| (o.start - c.start).abs() >= len) {
            out.push(c);
        }
    }
    out
}

pub fn analyze(src: &str, duration: f64, cache: &Path) -> Result<Analysis, String> {
    let key = cache_key(src);
    let (proxy, json) = (cache.join(format!("{key}.mp4")), cache.join(format!("{key}.json")));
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
        "-f", "mp4", tmp.to_str().unwrap()])?;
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
    let a = Analysis { proxy: p, candidates: cands, cuts, audio: dense(&audio, secs), motion: dense(&motion, secs), shake, gyro, version: VERSION };
    let _ = std::fs::write(&json, serde_json::to_string(&a).unwrap());
    Ok(a)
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
}
