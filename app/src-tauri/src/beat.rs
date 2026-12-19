//! Beat-aware cutting. Beats and downbeats come from beat_this (MIT) through a Python sidecar, or from the
//! user's taps. Cut ends snap to beats (downbeats preferred), and a clip's start is nudged so a strong sound
//! in it lands on a beat, never moving a boundary into the middle of speech.
use crate::speech::{protect, Seg};
use serde::{Deserialize, Serialize};
use std::path::Path;

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Beats {
    pub beats: Vec<f64>,
    pub downbeats: Vec<f64>,
    pub bpm: f64,
    /// false when the intervals wander: snapping is off for such music
    pub regular: bool,
    pub manual: bool,
    /// music length (s); the BGM loops, so the grid repeats every `length`
    #[serde(default)]
    pub length: f64,
}

fn median(v: &mut Vec<f64>) -> f64 {
    v.sort_by(|a, b| a.total_cmp(b));
    v.get(v.len() / 2).copied().unwrap_or(0.0)
}

pub fn from_lists(beats: Vec<f64>, downbeats: Vec<f64>, manual: bool, length: f64) -> Beats {
    let mut iv: Vec<f64> = beats.windows(2).map(|w| w[1] - w[0]).collect();
    let med = median(&mut iv.clone());
    // spread of the intervals around their median decides whether the grid can be trusted
    let mut dev: Vec<f64> = iv.drain(..).map(|x| (x - med).abs()).collect();
    let mad = median(&mut dev);
    Beats { bpm: if med > 0.0 { 60.0 / med } else { 0.0 }, regular: beats.len() >= 4 && mad < 0.12 * med, beats, downbeats, manual, length }
}

/// Seconds a typical spacebar tap lags the beat it answers (reaction + key + audio output); tune here.
pub const TAP_LATENCY: f64 = 0.12;

/// Beats from the user's taps (seconds into the music): the interval is the median gap, the grid is fitted
/// to the taps, and the first tap is taken as a downbeat (every 4th beat after it).
pub fn from_taps(taps: &[f64], music_len: f64) -> Option<Beats> {
    if taps.len() < 4 {
        return None;
    }
    // people press after the beat they heard: shift every tap earlier by a fixed reaction delay
    let taps: Vec<f64> = taps.iter().map(|t| t - TAP_LATENCY).collect();
    let taps = &taps[..];
    let mut gaps: Vec<f64> = taps.windows(2).map(|w| w[1] - w[0]).collect();
    let rough = median(&mut gaps);
    if rough < 0.2 {
        return None;
    }
    // whole-span interval: averages the jitter of every tap instead of trusting one gap
    let span = taps[taps.len() - 1] - taps[0];
    let iv = span / (span / rough).round().max(1.0);
    // offset: mean of each tap's distance from the ideal grid through the first tap, so jitter averages out
    let off = taps[0] + taps.iter().map(|t| ((t - taps[0]) / iv).round().mul_add(-iv, t - taps[0])).sum::<f64>() / taps.len() as f64;
    let first = off.rem_euclid(iv);
    let n = ((music_len - first) / iv).floor().max(0.0) as usize + 1;
    let beats: Vec<f64> = (0..n).map(|i| first + i as f64 * iv).collect();
    let phase = ((taps[0] - first) / iv).round() as i64; // index of the first tapped beat
    let downbeats = beats.iter().enumerate().filter(|(i, _)| (*i as i64 - phase).rem_euclid(4) == 0).map(|(_, b)| *b).collect();
    Some(Beats { beats, downbeats, bpm: 60.0 / iv, regular: true, manual: true, length: music_len })
}

/// External sidecar; cached per music file as `<key>.beats.json`.
pub fn analyze(music: &str, key: &str, cache: &Path) -> Result<Beats, String> {
    let file = cache.join(format!("{key}.beats.json"));
    if let Some(b) = std::fs::read_to_string(&file).ok().and_then(|s| serde_json::from_str(&s).ok()) {
        return Ok(b);
    }
    let dev = Path::new(env!("CARGO_MANIFEST_DIR")).join("../tools/beat_this_cli.py");
    let script = [dev, std::env::current_exe().map_err(|e| e.to_string())?.parent().unwrap().join("tools/beat_this_cli.py")].into_iter().find(|p| p.exists()).ok_or("beat_this_cli.py 없음")?;
    let mut c = std::process::Command::new(crate::ff::venv_python("AUTOVLOG_BEAT_PYTHON"));
    c.args([script.to_str().unwrap(), music]);
    #[cfg(windows)]
    std::os::windows::process::CommandExt::creation_flags(&mut c, 0x0800_0000);
    let o = c.output().map_err(|e| format!("python 실행 실패: {e}"))?;
    let v: serde_json::Value = serde_json::from_slice(&o.stdout).map_err(|_| format!("beat_this 실패: {}", String::from_utf8_lossy(&o.stderr).lines().last().unwrap_or("")))?;
    let list = |k: &str| v[k].as_array().map(|a| a.iter().filter_map(|x| x.as_f64()).collect::<Vec<_>>()).unwrap_or_default();
    let length = crate::ff::ffprobe_json(&["-show_entries", "format=duration", music]).ok().and_then(|j| j["format"]["duration"].as_str().and_then(|s| s.parse().ok())).unwrap_or(0.0);
    let b = from_lists(list("beats"), list("downbeats"), false, length);
    std::fs::create_dir_all(cache).map_err(|e| e.to_string())?;
    let _ = std::fs::write(&file, serde_json::to_string(&b).unwrap());
    Ok(b)
}

/// Strong transients (a clap, a bang) of a clip, strongest first: positive jumps of the 10 ms log energy.
pub fn onsets(pcm: &[i16], rate: f64) -> Vec<f64> {
    let hop = (rate * 0.01) as usize;
    let e: Vec<f64> = pcm.chunks(hop).map(|c| (c.iter().map(|&s| (s as f64).powi(2)).sum::<f64>() / c.len() as f64 + 1.0).ln()).collect();
    let flux: Vec<f64> = e.windows(2).map(|w| (w[1] - w[0]).max(0.0)).collect();
    let mut m = flux.clone();
    let med = median(&mut m);
    let mut d: Vec<f64> = flux.iter().map(|x| (x - med).abs()).collect();
    let mad = median(&mut d).max(1e-6);
    let mut peaks: Vec<(f64, f64)> = (0..flux.len()).filter(|&i| (flux[i] - med) / mad > 12.0 && flux[i] >= *flux[i.saturating_sub(5)..(i + 6).min(flux.len())].iter().max_by(|a, b| a.total_cmp(b)).unwrap()).map(|i| ((i + 1) as f64 * 0.01, flux[i])).collect();
    peaks.sort_by(|a, b| b.1.total_cmp(&a.1));
    let mut out: Vec<f64> = vec![];
    for (t, _) in peaks {
        if out.len() < 3 && out.iter().all(|o| (o - t).abs() > 0.5) {
            out.push(t);
        }
    }
    out
}

/// Cached onsets of a video (from its proxy audio): `<key>.onsets.json`.
pub fn clip_onsets(proxy: &str, key: &str, cache: &Path) -> Result<Vec<f64>, String> {
    let file = cache.join(format!("{key}.onsets.json"));
    if let Some(v) = std::fs::read_to_string(&file).ok().and_then(|s| serde_json::from_str(&s).ok()) {
        return Ok(v);
    }
    let pcm: Vec<i16> = crate::ff::ffmpeg_pcm(proxy)?.chunks_exact(2).map(|c| i16::from_le_bytes([c[0], c[1]])).collect();
    let v = onsets(&pcm, 16000.0);
    let _ = std::fs::write(&file, serde_json::to_string(&v).unwrap());
    Ok(v)
}

#[derive(Deserialize)]
pub struct CutIn {
    pub video: bool,
    pub start: f64,
    pub end: f64,
    /// source length (video only)
    pub source: f64,
    pub onsets: Vec<f64>,
    pub speech: Vec<Seg>,
    /// keeps its span (a pinned cut, or one outside the range being re-edited); the cuts after it still snap
    #[serde(default)]
    pub fixed: bool,
}

pub fn music_len(b: &Beats) -> f64 {
    if b.length > 0.0 { b.length } else { b.beats.last().copied().unwrap_or(0.0) + 60.0 / b.bpm.max(1.0) }
}

/// The grid as heard when the music loops up to `until` seconds (a short song under a long video).
fn looped(b: &Beats, until: f64, start: f64) -> Beats {
    let len = music_len(b);
    let rep = |v: &[f64]| -> Vec<f64> { (0..).map(|k| k as f64 * len).take_while(|o| *o < until + start).flat_map(|o| v.iter().map(move |x| x + o - start)).filter(|t| *t >= 0.0).collect() };
    Beats { beats: rep(&b.beats), downbeats: rep(&b.downbeats), ..b.clone() }
}

/// New (start, end) per cut so ends fall on the music's beats. Output time starts at 0 = music start.
/// An end pin keeps the total length, so the music start it implies (and the grid) stays put: the last cut
/// takes up the remainder and ends on the chosen end point instead of a beat.
pub fn snap(cuts: &[CutIn], b: &Beats, pin: crate::mix::Pin) -> Vec<(f64, f64)> {
    let total: f64 = cuts.iter().map(|c| c.end - c.start).sum();
    let start = pin.start(total, music_len(b));
    let b = &looped(b, total * 1.2 + 30.0, start);
    let keep = || cuts.iter().map(|c| (c.start, c.end)).collect();
    if !b.regular || b.beats.len() < 2 {
        return keep();
    }
    let iv = 60.0 / b.bpm;
    let mut t = 0.0;
    let mut out: Vec<(f64, f64)> = cuts.iter()
        .map(|c| {
            let (mut s, d0) = (c.start, c.end - c.start);
            if c.fixed {
                t += d0;
                return (c.start, c.end);
            }
            if c.video {
                // a strong sound goes onto the nearest beat at or after the cut start; only if that needs a small, speech-safe shift
                for &o in c.onsets.iter().filter(|o| **o >= c.start && **o < c.end) {
                    let Some(beat) = b.beats.iter().copied().filter(|x| *x >= t).min_by(|a, b| (a - (t + o - c.start)).abs().total_cmp(&(b - (t + o - c.start)).abs())) else { continue };
                    let ns = o - (beat - t);
                    if (ns - c.start).abs() <= iv && ns >= 0.0 && ns + d0 <= c.source && protect(ns, ns + d0, &c.speech, c.source) == (ns, ns + d0) {
                        s = ns;
                        break;
                    }
                }
            }
            let lo = t + 1.0;
            let hi = if c.video { t + c.source - s } else { t + 8.0 };
            let want = t + d0;
            let ok = |x: &&f64| **x >= lo && **x <= hi && (!c.video || protect(s, s + (**x - t), &c.speech, c.source) == (s, s + (**x - t)));
            let near = |v: &[f64]| v.iter().filter(ok).copied().min_by(|a, b| (a - want).abs().total_cmp(&(b - want).abs()));
            // a downbeat wins when it is within one beat interval of the beat choice's distance + a small margin
            let end_t = match (near(&b.downbeats), near(&b.beats)) {
                (Some(d), Some(x)) if (d - want).abs() <= (x - want).abs() + iv * 0.5 => d,
                (_, Some(x)) => x,
                (Some(d), None) => d,
                _ => want,
            };
            let dur = (end_t - t).max(0.1);
            t = end_t.max(t + 0.1);
            (s, s + dur)
        })
        .collect();
    if let (crate::mix::Pin::End(_), Some(i)) = (pin, cuts.iter().rposition(|c| !c.fixed)) {
        let (c, (s, e)) = (&cuts[i], out[i]);
        // ponytail: a last cut too short (or a source too short) to absorb the change shifts the grid a little; the end still lands exactly
        let max = if c.video { c.source - s } else { f64::MAX };
        let before: f64 = out.iter().map(|(a, b)| b - a).sum::<f64>() - (e - s);
        out[i] = (s, s + (total - before).clamp(0.1, max));
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::mix::Pin;

    fn grid(iv: f64, n: usize) -> Beats {
        let beats: Vec<f64> = (0..n).map(|i| i as f64 * iv).collect();
        let down = beats.iter().step_by(4).copied().collect();
        from_lists(beats, down, false, n as f64 * iv)
    }

    fn cut(video: bool, s: f64, e: f64, onsets: Vec<f64>, speech: Vec<Seg>) -> CutIn {
        CutIn { video, start: s, end: e, source: 60.0, onsets, speech, fixed: false }
    }

    #[test]
    fn offset_shifts_beats_and_loops_from_the_song_start() {
        let b = grid(0.5, 8);
        let start = 1.2;
        let shifted = looped(&b, 5.0, start);
        assert_eq!(shifted.beats[0], 1.5 - start);
        assert_eq!(shifted.downbeats[0], 2.0 - start);
        assert_eq!(shifted.downbeats[1], 4.0 - start);
        let cuts = [cut(false, 0.0, 2.0, vec![], vec![])];
        let [(s, e)] = snap(&cuts, &b, Pin::Start(start)).try_into().unwrap();
        assert!(shifted.beats.iter().any(|t| (t - (e - s)).abs() < 1e-9));
    }

    #[test]
    fn cut_ends_land_on_beats_and_onsets_on_beats() {
        let b = grid(0.5, 80); // 120 bpm, downbeat every 2 s
        assert!(b.regular && (b.bpm - 120.0).abs() < 0.01);
        let cuts = vec![cut(true, 10.0, 13.3, vec![], vec![]), cut(false, 0.0, 2.2, vec![], vec![]), cut(true, 20.0, 24.0, vec![21.9], vec![])];
        let r = snap(&cuts, &b, Pin::Start(0.0));
        let mut t = 0.0;
        for (s, e) in &r {
            t += e - s;
            assert!(b.beats.iter().any(|x| (x - t).abs() < 1e-6), "end {t} off the grid");
        }
        // 3.3 s -> 3.5 (beat) or 4.0 (downbeat); the downbeat is within half an interval of the beat's distance, so 3.5 wins here
        assert!((r[0].1 - r[0].0 - 3.5).abs() < 1e-6 || (r[0].1 - r[0].0 - 4.0).abs() < 1e-6);
        // third cut starts at output time t0; its sound at source 21.9 must sit exactly on a beat
        let t0: f64 = r[..2].iter().map(|(s, e)| e - s).sum();
        let at = t0 + (21.9 - r[2].0);
        assert!(b.beats.iter().any(|x| (x - at).abs() < 1e-6), "onset at {at}");
    }

    #[test]
    fn fixed_cuts_keep_their_span_while_the_rest_snaps() {
        let b = grid(0.5, 80);
        let mut cuts = vec![cut(false, 0.0, 2.2, vec![], vec![]), cut(true, 10.0, 13.3, vec![11.1], vec![]), cut(true, 20.0, 24.1, vec![], vec![]), cut(true, 30.0, 31.7, vec![], vec![])];
        (cuts[1].fixed, cuts[3].fixed) = (true, true);
        for pin in [Pin::Start(0.0), Pin::End(30.0)] {
            let r = snap(&cuts, &b, pin);
            assert_eq!((r[1], r[3]), ((10.0, 13.3), (30.0, 31.7)));
        }
        let r = snap(&cuts, &b, Pin::Start(0.0));
        let t: f64 = r[..3].iter().map(|(s, e)| e - s).sum();
        assert!((t % 0.5).min(0.5 - t % 0.5) < 1e-6, "the cut after a fixed one still ends on a beat: {t}");
        let total = |v: &[(f64, f64)]| v.iter().map(|(s, e)| e - s).sum::<f64>();
        assert!((total(&snap(&cuts, &b, Pin::End(30.0))) - (2.2 + 3.3 + 4.1 + 1.7)).abs() < 1e-9);
    }

    #[test]
    fn short_music_loops_so_late_cuts_still_snap() {
        let b = grid(0.5, 20); // 10 s of music, cuts run to ~40 s
        let cuts: Vec<CutIn> = (0..10).map(|i| cut(false, 0.0, 3.3 + i as f64 * 0.01, vec![], vec![])).collect();
        let mut t = 0.0;
        for (s, e) in snap(&cuts, &b, Pin::Start(0.0)) {
            t += e - s;
            assert!((t % 0.5).min(0.5 - t % 0.5) < 1e-6, "end {t} off the looped grid");
        }
        assert!(t > 30.0);
    }

    #[test]
    fn end_pin_keeps_the_length_so_inner_cuts_sit_on_the_grid_it_implies() {
        let b = grid(0.5, 80); // 40 s of music
        let cuts = vec![cut(false, 0.0, 2.2, vec![], vec![]), cut(true, 10.0, 13.3, vec![], vec![]), cut(true, 20.0, 24.1, vec![], vec![])];
        let total: f64 = cuts.iter().map(|c| c.end - c.start).sum();
        let r = snap(&cuts, &b, Pin::End(30.0));
        let start = 30.0 - total;
        let mut t = 0.0;
        for (s, e) in &r[..2] {
            t += e - s;
            assert!(b.beats.iter().any(|x| (x - (start + t)).abs() < 1e-6), "inner end {t} off the grid");
        }
        let after: f64 = r.iter().map(|(s, e)| e - s).sum();
        assert!((after - total).abs() < 1e-9, "length changed: {after} vs {total}");
        assert_eq!(Pin::End(30.0).start(after, 40.0), start);
    }

    #[test]
    fn speech_is_never_cut_through_and_irregular_music_is_left_alone() {
        let b = grid(0.5, 80);
        let talk = vec![Seg { start: 12.0, end: 14.0, text: "x".into() }];
        // 10 -> 13.3 ends inside speech 12..14; snapping must not move the end to another point inside it
        let r = snap(&[cut(true, 10.0, 13.3, vec![], talk)], &b, Pin::Start(0.0));
        assert!(!(12.05..13.95).contains(&r[0].1) || (r[0].1 - 13.3).abs() < 1e-9, "{:?}", r);
        let wobbly = from_lists(vec![0.0, 0.4, 1.1, 1.3, 2.4, 2.5, 3.9], vec![0.0], false, 4.0);
        assert!(!wobbly.regular);
        assert_eq!(snap(&[cut(true, 1.0, 4.0, vec![], vec![])], &wobbly, Pin::Start(0.0)), vec![(1.0, 4.0)]);
    }

    #[test]
    fn taps_give_bpm_and_first_beat() {
        // 100 bpm (0.6 s), first tap at 1.0 s with a little human jitter
        let taps = [1.0, 1.61, 2.19, 2.8, 3.4, 4.01].map(|t| t + TAP_LATENCY);
        let b = from_taps(&taps, 30.0).unwrap();
        assert!((b.bpm - 100.0).abs() < 1.5, "{}", b.bpm);
        assert!((b.beats[1] - 1.0).abs() < 0.05, "first beat near the first tap: {:?}", &b.beats[..3]);
        assert!((b.downbeats[0] - b.beats.iter().copied().find(|x| (x - 1.0).abs() < 0.05).unwrap()).abs() < 1e-9);
        assert!(from_taps(&[1.0, 1.5], 30.0).is_none());
    }

    /// Taps made 0.15 s late with jitter on a 100 bpm grid: the fitted grid must land closer to the true beats than without the correction.
    #[test]
    fn late_taps_are_pulled_back_onto_the_beat() {
        let jitter = [0.02, -0.03, 0.01, 0.03, -0.02, 0.0, -0.01, 0.02];
        let taps: Vec<f64> = jitter.iter().enumerate().map(|(i, j)| 1.0 + 0.6 * i as f64 + 0.15 + j).collect();
        let err = |b: &Beats| { let d = (b.beats[1] - 1.0).rem_euclid(0.6); d.min(0.6 - d) };
        let fixed = err(&from_taps(&taps, 30.0).unwrap());
        let raw = err(&from_taps(&taps.iter().map(|t| t + TAP_LATENCY).collect::<Vec<_>>(), 30.0).unwrap()); // = no correction
        eprintln!("beat error before {:.0} ms, after {:.0} ms", raw * 1000.0, fixed * 1000.0);
        assert!(fixed < 0.04 && fixed < raw / 3.0, "before {raw:.3} after {fixed:.3}");
    }

    #[test]
    fn finds_a_bang() {
        let mut pcm = vec![0i16; 16000 * 3];
        for (i, s) in pcm.iter_mut().enumerate() {
            *s = ((i as f64 * 0.3).sin() * 80.0) as i16; // quiet hum
        }
        for s in pcm[16000 * 2..16000 * 2 + 800].iter_mut() {
            *s = 20000;
        }
        let o = onsets(&pcm, 16000.0);
        assert!(o.iter().any(|t| (t - 2.0).abs() < 0.05), "{o:?}");
    }
}
