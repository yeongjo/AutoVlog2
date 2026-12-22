//! Speech segments via SenseVoiceSmall + Silero VAD (`tools/sensevoice_cli.py`, sherpa-onnx in the app venv,
//! model files in %LOCALAPPDATA%/AutoVlog/sensevoice). Segments protect cut boundaries and become burned-in subtitles.
use crate::ff::ffmpeg;
use serde::{Deserialize, Serialize};
use std::path::Path;

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Seg {
    pub start: f64,
    pub end: f64,
    pub text: String,
}

/// ponytail: only moves a boundary up to this far to dodge a sentence; beyond that the cut stays as chosen.
const MAX_SHIFT: f64 = 1.5;

/// Wrapper script next to the app sources (dev) or the exe (installed).
fn script() -> Option<std::path::PathBuf> {
    let dev = Path::new(env!("CARGO_MANIFEST_DIR")).join("../tools/sensevoice_cli.py");
    let exe = std::env::current_exe().ok()?.parent()?.join("tools/sensevoice_cli.py");
    [dev, exe].into_iter().find(|p| p.exists())
}

/// SenseVoice text without its `<|ko|><|NEUTRAL|><|Speech|><|woitn|>` style tags and doubled spaces.
pub fn clean(text: &str) -> String {
    let mut out = String::new();
    let mut rest = text;
    while let Some(i) = rest.find("<|") {
        out.push_str(&rest[..i]);
        rest = rest[i..].find("|>").map_or("", |j| &rest[i + j + 2..]);
    }
    out.push_str(rest);
    out.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// SRT blocks -> segments; drops blocks whose cleaned text has no letters or digits (VAD noise like ".").
pub fn parse_srt(srt: &str) -> Vec<Seg> {
    let t = |s: &str| -> Option<f64> {
        let (hms, ms) = s.trim().split_once(',')?;
        let mut p = hms.split(':').map(|x| x.parse::<f64>().ok());
        Some(p.next()?? * 3600.0 + p.next()?? * 60.0 + p.next()?? + ms.parse::<f64>().ok()? / 1000.0)
    };
    srt.replace("\r\n", "\n").split("\n\n").filter_map(|b| {
        let mut l = b.lines().skip_while(|l| !l.contains("-->"));
        let (a, e) = l.next()?.split_once("-->")?;
        let text = clean(&l.collect::<Vec<_>>().join(" "));
        Some(Seg { start: t(a)?, end: t(e)?, text }).filter(|s| s.end > s.start && s.text.chars().any(char::is_alphanumeric))
    }).collect()
}

/// Cached per source: `<cache>/<key>.sensevoice.speech.json` (old faster-whisper `<key>.speech.json` is ignored).
/// Err when python, sherpa-onnx or the model files are missing.
pub fn transcribe(src_proxy: &str, key: &str, cache: &Path) -> Result<Vec<Seg>, String> {
    let json = cache.join(format!("{key}.sensevoice.speech.json"));
    let _claim = crate::ff::claim(key)?;
    if let Some(v) = std::fs::read_to_string(&json).ok().and_then(|s| serde_json::from_str(&s).ok()) {
        return Ok(v);
    }
    let script = script().ok_or("sensevoice_cli.py 없음")?;
    let model = crate::ff::tools_dir().map(|d| d.join("sensevoice")).filter(|d| d.join("model.int8.onnx").exists()).ok_or("SenseVoice 모델 없음 (%LOCALAPPDATA%\\AutoVlog\\sensevoice)")?;
    let wav = cache.join(format!("{key}.wav"));
    let srt = cache.join(format!("{key}.srt"));
    // both are gone afterwards, also when stopped half way: a leftover srt would pass for the next run's result
    let clean_up = || { let _ = (std::fs::remove_file(&wav), std::fs::remove_file(&srt)); };
    clean_up();
    ffmpeg(&["-y", "-v", "error", "-i", src_proxy, "-vn", "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", wav.to_str().unwrap()]).inspect_err(|_| clean_up())?;
    let mut c = std::process::Command::new(crate::ff::venv_python("AUTOVLOG_SPEECH_PYTHON"));
    c.args([script.to_str().unwrap(), wav.to_str().unwrap(), srt.to_str().unwrap(), model.to_str().unwrap()]);
    let o = crate::ff::output(c).inspect_err(|_| clean_up())?;
    let text = std::fs::read_to_string(&srt);
    clean_up();
    let text = text.map_err(|_| format!("자막 생성 실패: {}", String::from_utf8_lossy(&o.stderr).lines().last().unwrap_or("")))?;
    let segs = parse_srt(&text);
    let _ = std::fs::write(&json, serde_json::to_string(&segs).unwrap());
    Ok(segs)
}

/// Longest a cut grows to finish a sentence.
pub const MAX_LEN: f64 = 8.0;

/// Keeps a cut from starting or ending in the middle of a sentence: a start inside a segment moves to the
/// segment start when within MAX_SHIFT, else after it; an end inside a segment runs on to the sentence end
/// while the cut stays <= MAX_LEN (else back to the segment start when within MAX_SHIFT).
/// Length stays >= 1 s and inside 0..duration.
pub fn protect(start: f64, end: f64, segs: &[Seg], duration: f64) -> (f64, f64) {
    let inside = |t: f64| segs.iter().find(|s| s.start + 0.05 < t && t < s.end - 0.05);
    let (mut s, mut e) = (start, end);
    if let Some(g) = inside(s) {
        s = if s - g.start <= MAX_SHIFT { g.start } else if g.end - s <= MAX_SHIFT { g.end } else { s };
    }
    if let Some(g) = inside(e) {
        e = if g.end - s <= MAX_LEN.max(e - s) { g.end } else if e - g.start <= MAX_SHIFT { g.start } else { e };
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
        // a 2.5 s pick ending mid-sentence runs on to the sentence end (6 s cut, under MAX_LEN)
        let long = parse_srt("1\n00:00:31,000 --> 00:00:36,000\n긴 문장\n");
        assert_eq!(protect(30.0, 32.5, &long, 100.0), (30.0, 36.0));
        // ...but not past MAX_LEN: the end falls back before the sentence
        assert_eq!(protect(26.0, 32.0, &long, 100.0), (26.0, 31.0));
    }

    #[test]
    fn sensevoice_tags_are_stripped() {
        assert_eq!(clean("<|ko|><|NEUTRAL|><|Speech|><|woitn|>계곡 갈 때  물<|HAPPY|>놀이"), "계곡 갈 때 물놀이");
        assert_eq!(clean("<|ko|>미완성 <|태그"), "미완성");
        let segs = parse_srt("1\n00:00:01,000 --> 00:00:02,000\n<|ko|><|EMO_UNKNOWN|><|Speech|><|withitn|>안녕.\n\n2\n00:00:03,000 --> 00:00:04,000\n<|ko|><|NEUTRAL|><|Speech|><|woitn|>.\n");
        assert_eq!(segs, vec![Seg { start: 1.0, end: 2.0, text: "안녕.".into() }]);
        // the segments still protect cuts: a cut ending at 1.5 s (mid-sentence) moves to 2.0
        assert_eq!(protect(0.0, 1.5, &segs, 10.0), (0.0, 2.0));
    }

    /// Real Korean speech: `cargo test real_sensevoice -- --ignored --nocapture` (needs the 260725 video + model).
    #[test]
    #[ignore]
    fn real_sensevoice() {
        let cache = std::env::temp_dir().join("autovlog_sensevoice_test");
        let _ = std::fs::remove_dir_all(&cache);
        std::fs::create_dir_all(&cache).unwrap();
        let t = std::time::Instant::now();
        let segs = transcribe("C:/Users/syj24/Pictures/cam/260725/20260725_C2304.MP4", "c2304", &cache).unwrap();
        println!("{} segments in {:.1}s", segs.len(), t.elapsed().as_secs_f64());
        for s in &segs { println!("{:7.2}-{:7.2} {}", s.start, s.end, s.text); }
        assert!(segs.len() > 10 && segs.iter().all(|s| !s.text.contains("<|")));
        assert!(cache.join("c2304.sensevoice.speech.json").exists());
    }
}
