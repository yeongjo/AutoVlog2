//! Final audio: optional BGM that ducks only while someone talks, then a two-pass loudnorm
//! (-14 LUFS, true peak <= -1.5 dBTP) and a measurement of the result.
use crate::ff::ffmpeg;
use std::path::Path;

const BGM_GAIN: f64 = 0.5;
const DUCK: f64 = 0.75; // how much of the BGM is removed while speech plays
const RAMP: f64 = 0.25; // seconds to fade down/up around a spoken span

/// Merges overlapping spans so the gain expression never double-ducks.
pub fn merge(mut v: Vec<(f64, f64)>) -> Vec<(f64, f64)> {
    v.sort_by(|a, b| a.0.total_cmp(&b.0));
    let mut out: Vec<(f64, f64)> = vec![];
    for s in v {
        match out.last_mut() {
            Some(l) if s.0 <= l.1 + RAMP => l.1 = l.1.max(s.1),
            _ => out.push(s),
        }
    }
    out
}

/// ffmpeg `volume` expression (eval=frame): BGM_GAIN normally, lowered by DUCK with linear ramps around speech.
pub fn gain_expr(spans: &[(f64, f64)]) -> String {
    if spans.is_empty() {
        return format!("{BGM_GAIN}");
    }
    let terms: Vec<String> = spans
        .iter()
        .map(|(a, b)| format!("clip(min((t-({a:.3}-{RAMP}))/{RAMP},(({b:.3}+{RAMP})-t)/{RAMP}),0,1)"))
        .collect();
    format!("{BGM_GAIN}*(1-{DUCK}*min(1,{}))", terms.join("+"))
}

pub struct Loud {
    pub lufs: f64,
    pub true_peak: f64,
}

pub fn measure(path: &str) -> Result<Loud, String> {
    let (_, log) = ffmpeg(&["-nostats", "-i", path, "-vn", "-af", "ebur128=peak=true", "-f", "null", "-"])?;
    // the final "Summary" block holds the integrated loudness (I:) and true peak (Peak:)
    let sum = log.rsplit("Summary:").next().unwrap_or("");
    let num = |k: &str| sum.split(k).nth(1).and_then(|s| s.split_whitespace().next()).and_then(|s| s.parse::<f64>().ok()).map(|v| v.max(-99.0)); // pure silence reads -inf, which JSON cannot carry
    match (num("I:"), num("Peak:")) {
        (Some(lufs), Some(true_peak)) => Ok(Loud { lufs, true_peak }),
        _ => Err("라우드니스 측정 실패".into()),
    }
}

/// First loudnorm pass: the JSON block it prints at the end of the log.
fn loudnorm_stats(log: &str) -> Result<serde_json::Value, String> {
    let start = log.rfind('{').ok_or("loudnorm 1차 측정 실패")?;
    let end = log[start..].find('}').ok_or("loudnorm 1차 측정 실패")? + start + 1;
    serde_json::from_str(&log[start..end]).map_err(|_| "loudnorm 1차 측정 실패".to_string())
}

/// `joined` = video, `joined_audio` = the cuts' original sound (exact-length PCM); writes `out` (video copied, audio remixed + normalized).
pub fn finalize(joined: &Path, joined_audio: &Path, bgm: Option<(&str, f64)>, spans: &[(f64, f64)], duration: f64, work: &Path, out: &str) -> Result<(), String> {
    let (j, ja) = (joined.to_str().unwrap(), joined_audio.to_str().unwrap());
    let mixed = work.join("mix.wav");
    let m = mixed.to_str().unwrap();
    match bgm {
        Some((b, start)) => {
            if start != 0.0 {
                let probe = crate::ff::ffprobe_json(&["-show_entries", "format=duration", b])?;
                let length = probe["format"]["duration"].as_str().and_then(|s| s.parse::<f64>().ok()).unwrap_or_default();
                if !start.is_finite() || start < 0.0 || start >= length {
                    return Err("곡 길이를 벗어난 BGM 시작점입니다".into());
                }
            }
            let graph = format!(
                "[1:a]asetpts=PTS-STARTPTS,atrim=start={start}:duration={duration:.3},asetpts=PTS-STARTPTS,volume='{}':eval=frame,afade=t=out:st={:.3}:d=1.5[b];[0:a][b]amix=inputs=2:normalize=0:duration=first[m]",
                gain_expr(spans),
                (duration - 1.5).max(0.0)
            );
            let gp = work.join("mix.graph");
            std::fs::write(&gp, graph).map_err(|e| e.to_string())?;
            ffmpeg(&["-y", "-v", "error", "-i", ja, "-stream_loop", "-1", "-i", b, "-/filter_complex", gp.to_str().unwrap(), "-map", "[m]", "-t", &format!("{duration:.3}"), "-ar", "48000", "-ac", "2", m])?;
        }
        None => {
            ffmpeg(&["-y", "-v", "error", "-i", ja, "-t", &format!("{duration:.3}"), "-ar", "48000", "-ac", "2", m])?;
        }
    }
    let ln = "I=-14:TP=-1.5:LRA=11";
    let (_, log) = ffmpeg(&["-nostats", "-i", m, "-af", &format!("loudnorm={ln}:print_format=json"), "-f", "null", "-"])?;
    let json = loudnorm_stats(&log)?;
    let g = |k: &str| json[k].as_str().unwrap_or("0").to_string();
    // an all-silent mix measures -inf, which loudnorm rejects: nothing to normalize then
    let af = if g("input_i").parse::<f64>().is_ok_and(f64::is_finite) { format!(
        "loudnorm={ln}:measured_I={}:measured_TP={}:measured_LRA={}:measured_thresh={}:offset={}:linear=true",
        g("input_i"), g("input_tp"), g("input_lra"), g("input_thresh"), g("target_offset")
    ) } else { "anull".to_string() };
    ffmpeg(&["-y", "-v", "error", "-i", j, "-i", m, "-map", "0:v", "-map", "1:a", "-t", &format!("{duration:.3}"), "-c:v", "copy", "-af", &af, "-c:a", "aac", "-b:a", "192k", "-ar", "48000", "-movflags", "+faststart", out])?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn gain_ducks_only_in_speech() {
        assert_eq!(merge(vec![(5.0, 6.0), (1.0, 2.0), (1.9, 3.0)]), vec![(1.0, 3.0), (5.0, 6.0)]);
        assert_eq!(gain_expr(&[]), "0.5");
        assert!(gain_expr(&[(1.0, 2.0)]).contains("clip(min((t-(1.000-0.25))"));
    }

    #[test]
    fn bgm_starts_at_offset_then_loops_from_the_beginning() {
        let d = std::env::temp_dir().join("autovlog_mix_offset_test");
        std::fs::create_dir_all(&d).unwrap();
        let p = |n: &str| d.join(n).to_str().unwrap().to_string();
        ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "color=size=32x32:d=5", "-c:v", "libx264", &p("j.mp4")]).unwrap();
        ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo:d=5", &p("j.wav")]).unwrap();
        ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=330:duration=1.3", "-f", "lavfi", "-i", "sine=frequency=880:duration=1", "-filter_complex", "concat=n=2:v=0:a=1", &p("bgm.wav")]).unwrap();
        finalize(&d.join("j.mp4"), &d.join("j.wav"), Some((&p("bgm.wav"), 1.3)), &[], 5.0, &d, &p("o.mp4")).unwrap();
        let crossings = |at: &str| {
            let (_, log) = ffmpeg(&["-ss", at, "-i", &p("o.mp4"), "-t", "0.4", "-af", "astats", "-f", "null", "-"]).unwrap();
            log.split("Zero crossings rate: ").nth(1).unwrap().lines().next().unwrap().trim().parse::<f64>().unwrap()
        };
        assert!((crossings("0.1") - 2.0 * 880.0 / 48000.0).abs() < 0.002);
        assert!((crossings("1.1") - 2.0 * 330.0 / 48000.0).abs() < 0.002);
    }

    /// Real run: tone video audio + shorter looping BGM, speech span 4..6 s. BGM must drop there, and the result must hit the loudness target.
    #[test]
    fn bgm_ducks_and_output_is_normalized() {
        let d = std::env::temp_dir().join("autovlog_mix_test");
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        let p = |n: &str| d.join(n).to_str().unwrap().to_string();
        ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "testsrc=size=160x90:rate=24:duration=10", "-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo:d=10", "-c:v", "libx264", "-c:a", "aac", &p("j.mp4")]).unwrap();
        ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=330:duration=3", &p("bgm.wav")]).unwrap();
        ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo", "-t", "10", &p("j.wav")]).unwrap();
        finalize(&d.join("j.mp4"), &d.join("j.wav"), Some((&p("bgm.wav"), 0.0)), &[(4.0, 6.0)], 10.0, &d, &p("o.mp4")).unwrap();
        let level = |ss: &str| {
            let (_, l) = ffmpeg(&["-v", "info", "-ss", ss, "-t", "1", "-i", &p("o.mp4"), "-vn", "-af", "volumedetect", "-f", "null", "-"]).unwrap();
            l.split("mean_volume: ").nth(1).unwrap().split_whitespace().next().unwrap().parse::<f64>().unwrap()
        };
        assert!(level("4.8") < level("1.0") - 6.0, "not ducked: {} vs {}", level("4.8"), level("1.0"));
        assert!(level("8.0") > level("4.8") + 6.0, "not restored after speech");
        let l = measure(&p("o.mp4")).unwrap();
        assert!((l.lufs + 14.0).abs() < 1.5 && l.true_peak <= -1.0, "{} LUFS {} dBTP", l.lufs, l.true_peak);
    }
}
