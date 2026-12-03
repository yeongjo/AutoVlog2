//! Speech segments via the original app's faster-whisper wrapper (external python command, model from
//! the local Hugging Face cache). Segments protect cut boundaries and become burned-in subtitles.
use crate::ff::ffmpeg;
use serde::{Deserialize, Serialize};
use std::path::Path;

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Seg {
    pub start: f64,
    pub end: f64,
    pub text: String,
}

const MODEL: &str = "base";
/// ponytail: only moves a boundary up to this far to dodge a sentence; beyond that the cut stays as chosen.
const MAX_SHIFT: f64 = 1.5;

/// Wrapper script next to the app sources (dev) or the exe (installed).
fn script() -> Option<std::path::PathBuf> {
    let dev = Path::new(env!("CARGO_MANIFEST_DIR")).join("../tools/faster_whisper_cli.py");
    let exe = std::env::current_exe().ok()?.parent()?.join("tools/faster_whisper_cli.py");
    [dev, exe].into_iter().find(|p| p.exists())
}

pub fn parse_srt(srt: &str) -> Vec<Seg> {
    let t = |s: &str| -> Option<f64> {
        let (hms, ms) = s.trim().split_once(',')?;
        let mut p = hms.split(':').map(|x| x.parse::<f64>().ok());
        Some(p.next()?? * 3600.0 + p.next()?? * 60.0 + p.next()?? + ms.parse::<f64>().ok()? / 1000.0)
    };
    srt.replace("\r\n", "\n").split("\n\n").filter_map(|b| {
        let mut l = b.lines().skip_while(|l| !l.contains("-->"));
        let (a, e) = l.next()?.split_once("-->")?;
        let text = l.collect::<Vec<_>>().join(" ");
        Some(Seg { start: t(a)?, end: t(e)?, text }).filter(|s| s.end > s.start && !s.text.trim().is_empty())
    }).collect()
}

/// Cached per source: `<cache>/<key>.speech.json`. Err when python/faster-whisper is missing.
pub fn transcribe(src_proxy: &str, key: &str, cache: &Path) -> Result<Vec<Seg>, String> {
    let json = cache.join(format!("{key}.speech.json"));
    if let Some(v) = std::fs::read_to_string(&json).ok().and_then(|s| serde_json::from_str(&s).ok()) {
        return Ok(v);
    }
    let script = script().ok_or("faster_whisper_cli.py 없음")?;
    let wav = cache.join(format!("{key}.wav"));
    ffmpeg(&["-y", "-v", "error", "-i", src_proxy, "-vn", "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", wav.to_str().unwrap()])?;
    let mut c = std::process::Command::new("python");
    c.args([script.to_str().unwrap(), wav.to_str().unwrap(), "--model", MODEL, "--language", "ko", "--output_dir", cache.to_str().unwrap()]);
    #[cfg(windows)]
    std::os::windows::process::CommandExt::creation_flags(&mut c, 0x0800_0000);
    let o = c.output().map_err(|e| format!("python 실행 실패: {e}"))?;
    let srt = cache.join(format!("{key}.srt"));
    let text = std::fs::read_to_string(&srt).map_err(|_| format!("자막 생성 실패: {}", String::from_utf8_lossy(&o.stderr).lines().last().unwrap_or("")))?;
    let _ = (std::fs::remove_file(&wav), std::fs::remove_file(&srt));
    let segs = parse_srt(&text);
    let _ = std::fs::write(&json, serde_json::to_string(&segs).unwrap());
    Ok(segs)
}

/// Keeps a cut from starting or ending in the middle of a sentence: a boundary inside a segment moves
/// to the nearer segment edge when that is within MAX_SHIFT (start -> segment start if close, else after it;
/// end -> segment end if close, else before it). Length stays >= 1 s and inside 0..duration.
pub fn protect(start: f64, end: f64, segs: &[Seg], duration: f64) -> (f64, f64) {
    let inside = |t: f64| segs.iter().find(|s| s.start + 0.05 < t && t < s.end - 0.05);
    let (mut s, mut e) = (start, end);
    if let Some(g) = inside(s) {
        s = if s - g.start <= MAX_SHIFT { g.start } else if g.end - s <= MAX_SHIFT { g.end } else { s };
    }
    if let Some(g) = inside(e) {
        e = if g.end - e <= MAX_SHIFT { g.end } else if e - g.start <= MAX_SHIFT { g.start } else { e };
    }
    let (s, e) = (s.max(0.0), e.min(duration));
    if e - s >= 1.0 { (s, e) } else { (start, end) }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn srt_and_protection() {
        let segs = parse_srt("1\n00:00:10,500 --> 00:00:13,000\n안녕 하세요\n\n2\n00:01:00,000 --> 00:01:02,500\n두번째\n");
        assert_eq!(segs.len(), 2);
        assert_eq!((segs[0].start, segs[1].start), (10.5, 60.0));
        // cut 11..15 starts inside the first sentence (10.5..13): start moves to 10.5
        assert_eq!(protect(11.0, 15.0, &segs, 100.0), (10.5, 15.0));
        // cut 5..12 ends inside it: end moves to 13
        assert_eq!(protect(5.0, 12.0, &segs, 100.0), (5.0, 13.0));
        // boundaries outside speech stay untouched
        assert_eq!(protect(20.0, 24.0, &segs, 100.0), (20.0, 24.0));
    }
}
