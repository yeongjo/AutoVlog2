//! Hand-shake score per second of a video, measured on its proxy.
//! The old Flutter app read vidstab's text `LM` lines; this PC's ffmpeg writes a binary .trf by default,
//! so detection is asked for `fileformat=ascii` and the same lines are parsed here.
//! Score = how far the camera path strays from its own 1-second moving average (what stabilizing removes),
//! so a steady pan or a tripod shot scores low and handheld jitter scores high.
use crate::ff::{ffmpeg, ffprobe_json};
use std::path::Path;

/// Cuts at or above this are stabilized (the old app's default threshold).
pub const THRESHOLD: f64 = 0.35;
/// Detection width; the residual (px at this width) is scaled so 1.0 = 5 % of the frame width.
const WIDTH: f64 = 320.0;
const FULL: f64 = 0.05 * WIDTH;

/// Per frame (in order): median local-motion dx, dy. Frames without usable motion count as 0.
pub fn parse_trf(text: &str) -> Vec<(f64, f64)> {
    let med = |v: &mut Vec<f64>| {
        v.sort_by(f64::total_cmp);
        if v.is_empty() { 0.0 } else { v[v.len() / 2] }
    };
    text.lines()
        .filter(|l| l.starts_with("Frame "))
        .map(|l| {
            let (mut dx, mut dy) = (vec![], vec![]);
            for lm in l.split("(LM ").skip(1) {
                let n: Vec<f64> = lm.split(|c: char| c == ' ' || c == ')').take(2).filter_map(|s| s.parse().ok()).collect();
                if n.len() == 2 {
                    dx.push(n[0]);
                    dy.push(n[1]);
                }
            }
            (med(&mut dx), med(&mut dy))
        })
        .collect()
}

/// Shake 0..1 for each second from per-frame camera motion at `fps`.
pub fn bins(motion: &[(f64, f64)], fps: f64) -> Vec<f64> {
    let (mut x, mut y, mut path) = (0.0, 0.0, vec![]);
    for (dx, dy) in motion {
        x += dx;
        y += dy;
        path.push((x, y));
    }
    let half = (fps / 2.0).round().max(1.0) as usize;
    let secs = (motion.len() as f64 / fps).ceil() as usize;
    let mut sum = vec![0.0; secs];
    let mut n = vec![0.0; secs];
    for i in 0..path.len() {
        let (a, b) = (i.saturating_sub(half), (i + half + 1).min(path.len()));
        let c = (b - a) as f64;
        let (mx, my) = path[a..b].iter().fold((0.0, 0.0), |s, p| (s.0 + p.0, s.1 + p.1));
        let r2 = (path[i].0 - mx / c).powi(2) + (path[i].1 - my / c).powi(2);
        let s = ((i as f64 / fps) as usize).min(secs - 1);
        sum[s] += r2;
        n[s] += 1.0;
    }
    sum.iter().zip(&n).map(|(s, n)| if *n > 0.0 { ((s / n).sqrt() / FULL).clamp(0.0, 1.0) } else { 0.0 }).collect()
}

/// Mean shake over [start, end) seconds; 0 when nothing was measured.
pub fn mean(bins: &[f64], start: f64, end: f64) -> f64 {
    let (a, b) = (start.floor().max(0.0) as usize, (end.ceil() as usize).min(bins.len()));
    if a >= b { 0.0 } else { bins[a..b].iter().sum::<f64>() / (b - a) as f64 }
}

/// Runs vidstab detection over a (proxy) video and returns per-second shake.
pub fn measure(video: &str, work: &Path) -> Result<Vec<f64>, String> {
    std::fs::create_dir_all(work).map_err(|e| e.to_string())?;
    let trf = work.join(format!("shake-{}.trf", std::process::id()));
    let t = trf.to_string_lossy().replace('\\', "/").replace(':', "\\:");
    let vf = format!("scale={WIDTH}:-2,vidstabdetect=shakiness=10:accuracy=15:stepsize=6:mincontrast=0.25:fileformat=ascii:result='{t}'");
    ffmpeg(&["-y", "-v", "error", "-i", video, "-an", "-vf", &vf, "-f", "null", "-"])?;
    let text = std::fs::read_to_string(&trf).map_err(|e| e.to_string());
    let _ = std::fs::remove_file(&trf);
    let fps = ffprobe_json(&["-select_streams", "v:0", "-show_entries", "stream=avg_frame_rate", video])
        .ok()
        .and_then(|j| j["streams"][0]["avg_frame_rate"].as_str().map(str::to_string))
        .and_then(|s| s.split_once('/').map(|(a, b)| a.parse::<f64>().unwrap_or(0.0) / b.parse::<f64>().unwrap_or(1.0)))
        .filter(|f| *f > 1.0)
        .unwrap_or(30.0);
    Ok(bins(&parse_trf(&text?), fps))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_local_motion_lines() {
        let m = parse_trf("VID.STAB 1\n# x\nFrame 1 (List 0 [])\nFrame 2 (List 3 [(LM 2 -1 81 147 48 0.3 1.9),(LM 4 3 1 1 48 0.3 1.9),(LM 100 9 1 1 48 0.3 1.9)])\n");
        assert_eq!(m, vec![(0.0, 0.0), (4.0, 3.0)]); // median ignores the outlier
    }

    fn score(vf: &str) -> f64 {
        let dir = std::env::temp_dir().join("autovlog_shake_test");
        std::fs::create_dir_all(&dir).unwrap();
        let src = dir.join(format!("{:x}.mp4", vf.len() * 31 + vf.bytes().map(|b| b as usize).sum::<usize>()));
        ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "smptebars=size=1280x720:rate=30:duration=6", "-vf", vf, "-c:v", "libx264", src.to_str().unwrap()]).unwrap();
        let b = measure(src.to_str().unwrap(), &dir).unwrap();
        mean(&b, 0.0, 6.0)
    }

    /// Tripod and a steady pan stay below the stabilize threshold, handheld jitter goes above it.
    #[test]
    fn jitter_scores_high_pan_and_tripod_low() {
        let still = score("crop=1100:620:90:50");
        let pan = score("crop=1100:620:'20+30*t':50");
        let shaky = score("crop=1100:620:'90+25*sin(n*2.3)':'50+15*sin(n*3.1+1)'");
        eprintln!("still {still:.3} pan {pan:.3} shaky {shaky:.3}");
        assert!(still < 0.1 && pan < THRESHOLD && shaky >= THRESHOLD && shaky > 3.0 * pan.max(0.03), "still {still:.3} pan {pan:.3} shaky {shaky:.3}");
    }

    #[test]
    fn span_mean_uses_whole_seconds() {
        assert_eq!(mean(&[0.0, 1.0, 0.5], 0.5, 2.5), 0.5);
        assert_eq!(mean(&[1.0], 3.0, 4.0), 0.0);
    }
}
