//! Edit plan -> MP4. Each cut becomes a same-format segment, then segments are joined without re-encoding.
use crate::ff::{ffmpeg, ffprobe_json};
use serde::{Deserialize, Serialize};
use std::path::Path;

#[derive(Deserialize, Clone)]
pub struct Cut {
    pub kind: String, // "photo" | "video"
    pub path: String,
    pub start: f64,
    pub dur: f64,
    /// subtitles burned into this cut, times relative to the cut start
    #[serde(default)]
    pub subs: Vec<crate::speech::Seg>,
    /// spoken spans (relative to the cut start); BGM ducks under them
    #[serde(default)]
    pub talk: Vec<(f64, f64)>,
}

#[derive(Serialize)]
pub struct Report {
    pub out: String,
    pub duration: f64,
    pub expected: f64,
    pub decode_ok: bool,
    pub decode_error: String,
    /// silent spans (start, end) in the output
    pub silences: Vec<(f64, f64)>,
    /// silent spans that are not covered by a photo cut
    pub unexpected_silences: usize,
    /// integrated loudness (LUFS) and true peak (dBTP) of the final file
    pub lufs: f64,
    pub true_peak: f64,
}

const VF: &str = "scale=1920:1080:force_original_aspect_ratio=decrease,pad=1920:1080:(ow-iw)/2:(oh-ih)/2:black,setsar=1,fps=30,format=yuv420p";
const ENC: [&str; 14] = ["-c:v", "libx264", "-preset", "veryfast", "-crf", "20", "-c:a", "aac", "-b:a", "192k", "-ar", "48000", "-ac", "2"];

/// Argument list for one cut. For video, the audio chain resets timestamps *before* aresample:
/// otherwise a cut whose audio starts at a nonzero PTS is padded with silence or loses its sound.
pub fn cut_args(c: &Cut, out: &str, srt: Option<&str>) -> Vec<String> {
    let (s, d) = (format!("{:.3}", c.start), format!("{:.3}", c.dur));
    let mut a: Vec<String> = vec!["-y".into(), "-v".into(), "error".into()];
    let mut put = |x: &[&str]| a.extend(x.iter().map(|s| s.to_string()));
    if c.kind == "photo" {
        put(&["-loop", "1", "-framerate", "30", "-t", &d, "-i", &c.path]);
        put(&["-f", "lavfi", "-t", &d, "-i", "anullsrc=r=48000:cl=stereo", "-vf", VF, "-shortest"]);
    } else {
        let af = format!("asetpts=PTS-STARTPTS,aresample=async=1:first_pts=0,apad=whole_dur={d},atrim=duration={d}");
        let vf = match srt {
            // ffmpeg filter escaping: forward slashes, and the drive colon needs a backslash
            Some(p) => format!("{VF},subtitles='{}':force_style='FontName=Malgun Gothic,FontSize=14,Outline=2'", p.replace('\\', "/").replace(':', "\\:")),
            None => VF.to_string(),
        };
        put(&["-ss", &s, "-t", &d, "-i", &c.path, "-vf", &vf, "-af", &af]);
    }
    put(&ENC);
    put(&["-t", &d, out]);
    a
}

pub fn render(cuts: &[Cut], bgm: Option<&str>, out: &Path, work: &Path, progress: impl Fn(usize, usize)) -> Result<Report, String> {
    if cuts.is_empty() {
        return Err("타임라인이 비었습니다".into());
    }
    let _ = std::fs::remove_dir_all(work);
    std::fs::create_dir_all(work).map_err(|e| e.to_string())?;
    let mut list = String::new();
    for (i, c) in cuts.iter().enumerate() {
        progress(i, cuts.len());
        let seg = work.join(format!("seg{i:03}.mp4"));
        let srt = work.join(format!("seg{i:03}.srt"));
        let has_subs = c.kind == "video" && !c.subs.is_empty();
        if has_subs {
            std::fs::write(&srt, to_srt(&c.subs)).map_err(|e| e.to_string())?;
        }
        let args = cut_args(c, seg.to_str().unwrap(), has_subs.then(|| srt.to_str().unwrap()));
        ffmpeg(&args.iter().map(String::as_str).collect::<Vec<_>>())?;
        list += &format!("file '{}'\n", seg.to_string_lossy().replace('\\', "/").replace('\'', "'\\''"));
    }
    progress(cuts.len(), cuts.len());
    let lp = work.join("list.txt");
    std::fs::write(&lp, list).map_err(|e| e.to_string())?;
    if let Some(d) = out.parent() {
        std::fs::create_dir_all(d).map_err(|e| e.to_string())?;
    }
    let o = out.to_str().unwrap();
    let joined = work.join("joined.mp4");
    ffmpeg(&["-y", "-v", "error", "-f", "concat", "-safe", "0", "-i", lp.to_str().unwrap(), "-c", "copy", joined.to_str().unwrap()])?;
    let (mut t, mut spans) = (0.0, vec![]);
    for c in cuts {
        spans.extend(c.talk.iter().map(|(a, b)| (t + a, t + b)));
        t += c.dur;
    }
    crate::mix::finalize(&joined, bgm, &crate::mix::merge(spans), t, work, o)?;
    let _ = std::fs::remove_dir_all(work);
    check(cuts, o)
}

fn to_srt(subs: &[crate::speech::Seg]) -> String {
    let t = |x: f64| format!("{:02}:{:02}:{:02},{:03}", (x / 3600.0) as u32, (x / 60.0) as u32 % 60, x as u32 % 60, ((x.fract()) * 1000.0) as u32);
    subs.iter().enumerate().map(|(i, s)| format!("{}
{} --> {}
{}

", i + 1, t(s.start), t(s.end), s.text)).collect()
}

fn check(cuts: &[Cut], out: &str) -> Result<Report, String> {
    let j = ffprobe_json(&["-show_entries", "format=duration", out])?;
    let duration = j["format"]["duration"].as_str().and_then(|s| s.parse().ok()).unwrap_or(0.0);
    let (decode_ok, decode_error) = match ffmpeg(&["-v", "error", "-i", out, "-f", "null", "-"]) {
        Ok((_, e)) if e.trim().is_empty() => (true, String::new()),
        Ok((_, e)) => (false, e),
        Err(e) => (false, e),
    };
    let (_, log) = ffmpeg(&["-v", "info", "-nostats", "-i", out, "-vn", "-af", "silencedetect=n=-40dB:d=0.5", "-f", "null", "-"])?;
    let silences = parse_silences(&log, duration);
    // consecutive photos form one silent block, so merge their spans before comparing
    let mut photos: Vec<(f64, f64)> = vec![];
    let mut t = 0.0;
    for c in cuts {
        if c.kind == "photo" {
            match photos.last_mut() {
                Some(l) if (l.1 - t).abs() < 0.01 => l.1 = t + c.dur,
                _ => photos.push((t, t + c.dur)),
            }
        }
        t += c.dur;
    }
    let unexpected = silences.iter().filter(|s| !photos.iter().any(|p| s.0 >= p.0 - 0.3 && s.1 <= p.1 + 0.3)).count();
    let loud = crate::mix::measure(out)?;
    Ok(Report { lufs: loud.lufs, true_peak: loud.true_peak, out: out.into(), duration, expected: cuts.iter().map(|c| c.dur).sum(), decode_ok, decode_error, silences, unexpected_silences: unexpected })
}

fn parse_silences(log: &str, total: f64) -> Vec<(f64, f64)> {
    let val = |l: &str, k: &str| l.split(k).nth(1).and_then(|s| s.split_whitespace().next()).and_then(|s| s.parse::<f64>().ok());
    let (mut v, mut start) = (vec![], None);
    for l in log.lines() {
        if let Some(s) = val(l, "silence_start: ") {
            start = Some(s);
        } else if let (Some(e), Some(s)) = (val(l, "silence_end: "), start.take()) {
            v.push((s, e));
        }
    }
    if let Some(s) = start {
        v.push((s, total));
    }
    v
}

#[cfg(test)]
mod tests {
    use super::*;

    fn src_with_audio_offset(dir: &Path, off: &str) -> std::path::PathBuf {
        let src = dir.join("src.mp4");
        ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "testsrc=size=320x180:rate=24:duration=20", "-itsoffset", off,
            "-f", "lavfi", "-i", "sine=frequency=440:duration=20", "-map", "0:v", "-map", "1:a", "-c:v", "libx264", "-c:a", "aac", src.to_str().unwrap()]).unwrap();
        src
    }

    /// A cut that starts late in a source whose audio starts a bit after the video must keep its sound from the first frame.
    #[test]
    fn late_cut_keeps_original_audio() {
        let dir = std::env::temp_dir().join("autovlog_render_test");
        std::fs::create_dir_all(&dir).unwrap();
        let (src, out) = (src_with_audio_offset(&dir, "0.03"), dir.join("cut.mp4"));
        let cut = Cut { kind: "video".into(), path: src.to_str().unwrap().into(), start: 15.0, dur: 3.0, subs: vec![], talk: vec![] };
        let args = cut_args(&cut, out.to_str().unwrap(), None);
        ffmpeg(&args.iter().map(String::as_str).collect::<Vec<_>>()).unwrap();
        let (_, log) = ffmpeg(&["-v", "info", "-i", out.to_str().unwrap(), "-vn", "-af", "silencedetect=n=-40dB:d=0.2,volumedetect", "-f", "null", "-"]).unwrap();
        assert!(!log.contains("silence_start"), "cut has silence:
{log}");
        let mean: f64 = log.split("mean_volume: ").nth(1).unwrap().split_whitespace().next().unwrap().parse().unwrap();
        assert!(mean > -40.0, "late cut is silent: {mean} dB");
    }

    /// With `-ss` before `-i` the render passes either filter order (timestamps are already 0), so the
    /// real run cannot catch a reversal; pin the order that the original Dart fix established instead.
    #[test]
    fn audio_filter_resets_pts_before_resample() {
        let c = Cut { kind: "video".into(), path: "x.mp4".into(), start: 15.0, dur: 3.0, subs: vec![], talk: vec![] };
        let a = cut_args(&c, "o.mp4", None);
        let af = &a[a.iter().position(|x| x == "-af").unwrap() + 1];
        assert!(af.find("asetpts").unwrap() < af.find("aresample").unwrap(), "{af}");
    }

    #[test]
    fn silence_parse() {
        let log = "[silencedetect] silence_start: 1.5\n[silencedetect] silence_end: 3.5 | silence_duration: 2\n[silencedetect] silence_start: 9";
        assert_eq!(parse_silences(log, 10.0), vec![(1.5, 3.5), (9.0, 10.0)]);
    }
}
