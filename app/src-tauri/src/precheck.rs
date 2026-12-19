//! Checks before a render: source files that are gone, and silence inside video cuts.
use serde::Deserialize;

pub fn missing(paths: Vec<String>) -> Vec<String> {
    paths.into_iter().filter(|p| !std::path::Path::new(p).is_file()).collect()
}

#[derive(Deserialize)]
pub struct Span {
    /// the proxy when there is one (its sound is the original's)
    pub path: String,
    pub start: f64,
    pub end: f64,
}

/// Seconds of silence (under -50 dB for a second or more) in each span; a file without sound is silent throughout.
/// Stricter than the report after the render (-40 dB for 0.5 s): a pause or a quiet scene is not worth a warning.
pub fn silences(spans: &[Span]) -> Vec<f64> {
    let one = |s: &Span| {
        let len = s.end - s.start;
        if !crate::render::has_audio_stream(&s.path) {
            return len;
        }
        let af = format!("silencedetect=n=-50dB:d={:.2}", (len * 0.9).min(1.0));
        let (start, dur) = (format!("{:.3}", s.start), format!("{len:.3}"));
        // an unreadable sound is the render's to report, not a reason to hold it back
        let Ok((_, log)) = crate::ff::ffmpeg(&["-v", "info", "-nostats", "-ss", &start, "-t", &dur, "-i", &s.path, "-vn", "-af", &af, "-f", "null", "-"]) else { return 0.0 };
        crate::render::parse_silences(&log, len).iter().map(|(a, b)| b.min(len) - a.max(0.0)).sum()
    };
    let mut out = vec![0.0; spans.len()];
    if spans.is_empty() { return out; }
    // four at a time: each is a short audio-only decode
    let size = spans.len().div_ceil(4);
    std::thread::scope(|t| {
        for (o, s) in out.chunks_mut(size).zip(spans.chunks(size)) {
            t.spawn(move || o.iter_mut().zip(s).for_each(|(o, s)| *o = one(s)));
        }
    });
    out
}

#[test]
fn finds_missing_files_and_silent_spans() {
    let d = std::env::temp_dir().join(format!("av-precheck-{}", std::process::id()));
    std::fs::create_dir_all(&d).unwrap();
    let (v, mute) = (d.join("v.mp4"), d.join("mute.mp4"));
    // sound for 4 s, then nothing until 8 s
    crate::ff::ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "testsrc=s=160x90:r=10:d=8", "-f", "lavfi", "-i", "sine=d=4,apad=whole_dur=8", "-c:v", "libx264", "-c:a", "aac", v.to_str().unwrap()]).unwrap();
    crate::ff::ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "testsrc=s=160x90:r=10:d=3", "-c:v", "libx264", mute.to_str().unwrap()]).unwrap();
    let s = |p: &std::path::Path, start: f64, end: f64| Span { path: p.to_string_lossy().into(), start, end };
    let r = silences(&[s(&v, 0.5, 3.5), s(&v, 3.0, 6.0), s(&v, 5.0, 5.6), s(&mute, 0.0, 2.0)]);
    assert!(r[0] == 0.0 && (r[1] - 2.0).abs() < 0.2 && (r[2] - 0.6).abs() < 0.1 && r[3] == 2.0, "{r:?}");
    let gone = d.join("gone.mp4").to_string_lossy().to_string();
    assert_eq!(missing(vec![v.to_string_lossy().into(), gone.clone()]), [gone]);
    std::fs::remove_dir_all(d).unwrap();
}
