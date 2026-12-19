//! Edit plan -> MP4. Each cut becomes a same-format segment, then segments are joined without re-encoding.
use crate::ff::{ffmpeg, ffmpeg_timeout, ffprobe_json};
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
    /// remove hand shake from this cut when it is shaky enough (`shake` >= `shake::THRESHOLD`)
    #[serde(default)]
    pub stabilize: bool,
    /// measured hand-shake 0..1 over the cut
    #[serde(default)]
    pub shake: f64,
    /// the source has a gyro track -> Gyroflow, otherwise vidstab
    #[serde(default)]
    pub gyro: bool,
    /// a corrected caption (the AI's `subtitleText`) shown over the whole cut instead of `subs`; "" = no subtitles
    #[serde(default)]
    pub caption: Option<String>,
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
    /// cuts that went through hand-shake removal (all methods)
    pub stabilized: usize,
    /// of those, done by Gyroflow
    pub gyroflow: usize,
}

/// Photo cut: the photo sharp in the middle over a blurred, darkened copy that fills 16:9 (no black bars for portrait shots),
/// with a slow 1.0 <-> 1.0167 zoom (`PHOTO_ZOOM`). The still is built once, repeated, and zoomed by `perspective` per frame:
/// it samples at subpixel positions, where `zoompan` rounds its crop to whole pixels and the picture shakes.
const PHOTO_ZOOM: f64 = 0.05 / 3.0; // same as the preview in main.tsx
fn photo_vf((w, h): (u32, u32), dur: f64, zoom_in: bool) -> String {
    let (n, a) = ((dur * 30.0).round().max(1.0), PHOTO_ZOOM);
    let z = if zoom_in { format!("1+{a}*on/{n}") } else { format!("{}-{a}*on/{n}", 1.0 + a) };
    // source rectangle W/z x H/z around the center, sent to the output corners
    let (l, r, t, b) = (format!("W/2-W/2/({z})"), format!("W/2+W/2/({z})"), format!("H/2-H/2/({z})"), format!("H/2+H/2/({z})"));
    format!(
        "split[a][b];[a]scale=480:270:force_original_aspect_ratio=increase,crop=480:270,gblur=sigma=14,eq=brightness=-0.12,scale={w}:{h}[bg];\
         [b]scale={w}:{h}:force_original_aspect_ratio=decrease:flags=lanczos[fg];[bg][fg]overlay=(W-w)/2:(H-h)/2,loop=loop={}:size=1,setpts=N/30/TB,\
         perspective=x0='{l}':y0='{t}':x1='{r}':y1='{t}':x2='{l}':y2='{b}':x3='{r}':y3='{b}':interpolation=cubic:eval=frame,setsar=1,format=yuv420p",
        n - 1.0
    )
}

fn vf((w, h): (u32, u32)) -> String {
    format!("scale={w}:{h}:force_original_aspect_ratio=decrease:flags=lanczos,pad={w}:{h}:(ow-iw)/2:(oh-ih)/2:black,setsar=1,fps=30,format=yuv420p")
}

/// Always 4K: YouTube gives 4K uploads a higher bitrate at every viewing size, so smaller sources are upscaled (lanczos).
/// Output is always 16:9; portrait sources sit on a blurred (photo) or black (video) fill.
pub const OUT: (u32, u32) = (3840, 2160);

/// Drone and screen-capture clips often have no audio track; their cuts get silence instead of failing the render.
pub fn has_audio_stream(path: &str) -> bool {
    ffprobe_json(&["-select_streams", "a", "-show_entries", "stream=codec_type", path]).map(|j| j["streams"].as_array().is_some_and(|a| !a.is_empty())).unwrap_or(true)
}

/// Frame-exact duration: video and audio of a segment must end together or sync drifts over many cuts.
pub fn quant(d: f64) -> f64 {
    ((d * 30.0).round() / 30.0).max(1.0 / 30.0)
}

/// Round each cumulative cut end so frame rounding does not move later cuts off the beat grid.
fn quantize_cuts(cuts: &[Cut]) -> Vec<Cut> {
    let (mut target, mut rendered) = (0.0, 0.0);
    cuts.iter().map(|c| {
        target += c.dur;
        let dur = quant(target - rendered);
        rendered += dur;
        Cut { dur, ..c.clone() }
    }).collect()
}

/// Video-only segment for one cut (audio is cut separately as exact PCM, see `audio_args`).
fn cut_args(encoder: &[&str], c: &Cut, size: (u32, u32), out: &str, srt: Option<&str>, stab: Option<&str>, zoom_in: bool) -> Vec<String> {
    let (s, d) = (format!("{:.3}", c.start), format!("{:.3}", c.dur));
    let mut a: Vec<String> = vec!["-y".into(), "-v".into(), "error".into()];
    let mut put = |x: &[&str]| a.extend(x.iter().map(|s| s.to_string()));
    if c.kind == "photo" {
        put(&["-framerate", "30", "-i", &c.path, "-vf", &photo_vf(size, c.dur, zoom_in)]);
    } else {
        let base = stab.map_or(vf(size), |t| format!("{},{t}", vf(size)));
        let vf = match srt {
            // ffmpeg filter escaping: forward slashes, and the drive colon needs a backslash
            Some(p) => format!("{base},subtitles='{}':force_style='FontName=Malgun Gothic,FontSize=14,Outline=2'", p.replace('\\', "/").replace(':', "\\:")),
            None => base,
        };
        put(&["-ss", &s, "-t", &d, "-i", &c.path, "-vf", &vf]);
    }
    put(&["-an", "-c:v"]);
    put(encoder);
    put(&["-t", &d, out]);
    a
}

/// Hand-shake removal for one video cut, ported from the Flutter app's vidstab path (smoothing 0.5 -> 50 frames, optimal zoom).
/// Pass 1 runs on the same frames pass 2 will see (the cut's range after `vf`), so the transforms line up. None when detection fails.
fn stabilize_filter(c: &Cut, size: (u32, u32), work: &Path, i: usize) -> Option<String> {
    let trf = work.join(format!("seg{i:03}.trf")).to_string_lossy().replace('\\', "/").replace(':', "\\:");
    let (s, d) = (format!("{:.3}", c.start), format!("{:.3}", c.dur));
    let vf = format!("{},vidstabdetect=shakiness=10:accuracy=15:result='{trf}'", vf(size));
    ffmpeg(&["-y", "-v", "error", "-ss", &s, "-t", &d, "-i", &c.path, "-vf", &vf, "-an", "-f", "null", "-"]).ok()?;
    Some(format!("vidstabtransform=input='{trf}':smoothing=50:optzoom=2,unsharp=5:5:0.8:3:3:0.4"))
}

/// Exact-length 48 kHz stereo PCM for one cut. For video, the audio chain resets timestamps *before* aresample:
/// otherwise a cut whose audio starts at a nonzero PTS is padded with silence or loses its sound.
pub fn audio_args(c: &Cut, out: &str, has_audio: bool) -> Vec<String> {
    let (s, d) = (format!("{:.3}", c.start), format!("{:.3}", c.dur));
    let mut a: Vec<String> = vec!["-y".into(), "-v".into(), "error".into()];
    let mut put = |x: &[&str]| a.extend(x.iter().map(|s| s.to_string()));
    if c.kind == "photo" || !has_audio {
        put(&["-f", "lavfi", "-t", &d, "-i", "anullsrc=r=48000:cl=stereo"]);
    } else {
        let af = format!("asetpts=PTS-STARTPTS,aresample=async=1:first_pts=0,apad=whole_dur={d},atrim=duration={d}");
        put(&["-ss", &s, "-t", &d, "-i", &c.path, "-vn", "-af", &af]);
    }
    put(&["-c:a", "pcm_s16le", "-ar", "48000", "-ac", "2", "-t", &d, out]);
    a
}

/// Set by the screen's cancel button; checked between steps and while a cut is being encoded.
/// ponytail: joining, mixing and the final check run to the end once started (seconds, not minutes).
static CANCEL: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
pub const CANCELLED: &str = "렌더를 취소했어요";

pub fn cancel() {
    CANCEL.store(true, std::sync::atomic::Ordering::Relaxed);
}

fn go_on() -> Result<(), String> {
    if CANCEL.load(std::sync::atomic::Ordering::Relaxed) { Err(CANCELLED.into()) } else { Ok(()) }
}

/// `progress(stage, done, total)`: stage is cut (done of total cuts), join, mix or check.
pub fn render(cuts: &[Cut], bgm: Option<(&str, crate::mix::Pin)>, out: &Path, work: &Path, progress: impl Fn(&str, usize, usize)) -> Result<Report, String> {
    if cuts.is_empty() {
        return Err("타임라인이 비었습니다".into());
    }
    // tests: one 4K render at a time; parallel 4K x264 encodes run out of memory and fail unrelated tests
    #[cfg(test)]
    static ONE: std::sync::Mutex<()> = std::sync::Mutex::new(());
    #[cfg(test)]
    let _one = ONE.lock().unwrap_or_else(|e| e.into_inner());
    CANCEL.store(false, std::sync::atomic::Ordering::Relaxed);
    let _ = std::fs::remove_dir_all(work);
    std::fs::create_dir_all(work).map_err(|e| e.to_string())?;
    let cuts = quantize_cuts(cuts);
    let cuts = &cuts[..];
    let size = OUT;
    const CPU: &[&str] = &["libx264", "-preset", "veryfast", "-crf", "18"];
    let mut encoder: &[&str] = &["h264_nvenc", "-preset", "p4", "-cq", "23", "-b:v", "0"];
    // Restart on encoder failure so concat never mixes H.264 parameter sets.
    let (list, alist, stabilized, gyroflow) = 'retry: loop {
        let (mut list, mut alist) = (String::new(), String::new());
        let (mut stabilized, mut gyroflow) = (0, 0);
        let mut audio_cache: std::collections::HashMap<String, bool> = Default::default();
        for (i, c) in cuts.iter().enumerate() {
            go_on()?;
            progress("cut", i, cuts.len());
            let seg = work.join(format!("seg{i:03}.mp4"));
            let srt = work.join(format!("seg{i:03}.srt"));
            let subs = match &c.caption {
                Some(t) if t.trim().is_empty() => vec![],
                Some(t) => vec![crate::speech::Seg { start: 0.0, end: c.dur, text: t.trim().into() }],
                None => c.subs.clone(),
            };
            let has_subs = c.kind == "video" && !subs.is_empty();
            if has_subs {
                std::fs::write(&srt, to_srt(&subs)).map_err(|e| e.to_string())?;
            }
            // only shaky cuts are stabilized: Gyroflow when the source has gyro data (falls back to vidstab if it fails)
            let shaky = c.stabilize && c.kind == "video" && c.shake >= crate::shake::THRESHOLD;
            let gf = (shaky && c.gyro).then(|| crate::gyro::stabilize(&c.path, c.start, c.dur, work, &format!("gf{i:03}"))).and_then(Result::ok);
            let stab = (shaky && gf.is_none()).then(|| stabilize_filter(c, size, work, i)).flatten();
            stabilized += (gf.is_some() || stab.is_some()) as usize;
            gyroflow += gf.is_some() as usize;
            // the Gyroflow file holds just this cut, starting at its time 0; sound still comes from the original
            let vcut = gf.as_ref().map_or_else(|| c.clone(), |f| Cut { path: f.to_string_lossy().into_owned(), start: 0.0, ..c.clone() });
            let args = cut_args(encoder, &vcut, size, seg.to_str().unwrap(), has_subs.then(|| srt.to_str().unwrap()), stab.as_deref(), i % 2 == 0);
            // the slow step (4K decode, stabilization): killed at once on cancel
            if let Err(e) = crate::ff::run_watch(None, "ffmpeg", &args.iter().map(String::as_str).collect::<Vec<_>>(), 3600, |_| go_on().is_ok())
            {
                go_on()?;
                if encoder == CPU { return Err(e); }
                encoder = CPU;
                continue 'retry;
            }
            let wav = work.join(format!("seg{i:03}.wav"));
            let has_audio = c.kind == "video" && *audio_cache.entry(c.path.clone()).or_insert_with(|| has_audio_stream(&c.path));
            // a stalled audio chain (late-starting source audio) is cut off after 60 s and that cut falls back to silence
            let try_audio = |has: bool| ffmpeg_timeout(&audio_args(c, wav.to_str().unwrap(), has).iter().map(String::as_str).collect::<Vec<_>>(), 60);
            if let Err(e) = try_audio(has_audio) {
                if !has_audio { return Err(e); }
                try_audio(false)?;
            }
            alist += &format!("file '{}'\n", wav.to_string_lossy().replace('\\', "/").replace('\'', "'\\''"));
            list += &format!("file '{}'\n", seg.to_string_lossy().replace('\\', "/").replace('\'', "'\\''"));
        }
        break (list, alist, stabilized, gyroflow);
    };
    go_on()?;
    progress("join", cuts.len(), cuts.len());
    let lp = work.join("list.txt");
    std::fs::write(&lp, list).map_err(|e| e.to_string())?;
    if let Some(d) = out.parent() {
        std::fs::create_dir_all(d).map_err(|e| e.to_string())?;
    }
    let o = out.to_str().unwrap();
    let joined = work.join("joined.mp4");
    ffmpeg(&["-y", "-v", "error", "-f", "concat", "-safe", "0", "-i", lp.to_str().unwrap(), "-c", "copy", joined.to_str().unwrap()])?;
    let (alp, joined_wav) = (work.join("alist.txt"), work.join("joined.wav"));
    std::fs::write(&alp, alist).map_err(|e| e.to_string())?;
    ffmpeg(&["-y", "-v", "error", "-f", "concat", "-safe", "0", "-i", alp.to_str().unwrap(), "-c", "copy", joined_wav.to_str().unwrap()])?;
    let (mut t, mut spans) = (0.0, vec![]);
    for c in cuts {
        spans.extend(c.talk.iter().map(|(a, b)| (t + a, t + b)));
        t += c.dur;
    }
    go_on()?;
    progress("mix", cuts.len(), cuts.len());
    crate::mix::finalize(&joined, &joined_wav, bgm, &crate::mix::merge(spans), t, work, o)?;
    let _ = std::fs::remove_dir_all(work);
    progress("check", cuts.len(), cuts.len());
    let report = check(cuts, o)?;
    if report.decode_ok { crate::thumbnail::create(out, cuts); }
    Ok(Report { stabilized, gyroflow, ..report })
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
    Ok(Report { lufs: loud.lufs, true_peak: loud.true_peak, out: out.into(), duration, expected: cuts.iter().map(|c| c.dur).sum(), decode_ok, decode_error, silences, unexpected_silences: unexpected, stabilized: 0, gyroflow: 0 })
}

pub fn parse_silences(log: &str, total: f64) -> Vec<(f64, f64)> {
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
        let (src, out) = (src_with_audio_offset(&dir, "0.03"), dir.join("cut.wav"));
        let cut = Cut { kind: "video".into(), path: src.to_str().unwrap().into(), start: 15.0, dur: 3.0, subs: vec![], talk: vec![], stabilize: false, shake: 0.0, gyro: false, caption: None };
        let args = audio_args(&cut, out.to_str().unwrap(), true);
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
        let c = Cut { kind: "video".into(), path: "x.mp4".into(), start: 15.0, dur: 3.0, subs: vec![], talk: vec![], stabilize: false, shake: 0.0, gyro: false, caption: None };
        let a = audio_args(&c, "o.wav", true);
        let af = &a[a.iter().position(|x| x == "-af").unwrap() + 1];
        assert!(af.find("asetpts").unwrap() < af.find("aresample").unwrap(), "{af}");
    }

    /// Many odd-length cuts must not make audio drift from video (AAC padding used to add ~23 ms per cut).
    #[test]
    fn many_cuts_keep_audio_and_video_in_sync() {
        let dir = std::env::temp_dir().join("autovlog_sync_test");
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let (src, img) = (src_with_audio_offset(&dir, "0.0"), dir.join("p.png"));
        ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "color=c=red:size=64x64", "-frames:v", "1", img.to_str().unwrap()]).unwrap();
        // a drone-style clip without any audio track must render as silence, not fail
        let mute = dir.join("mute.mp4");
        ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "testsrc=size=320x180:rate=24:duration=6", "-c:v", "libx264", mute.to_str().unwrap()]).unwrap();
        assert!(!has_audio_stream(mute.to_str().unwrap()) && has_audio_stream(src.to_str().unwrap()));
        let mut cuts = vec![Cut { kind: "video".into(), path: mute.to_str().unwrap().into(), start: 1.0, dur: 2.0, subs: vec![], talk: vec![], stabilize: false, shake: 0.0, gyro: false, caption: None }];
        for i in 0..14 {
            let d = 1.98 + (i % 3) as f64 * 0.04;
            cuts.push(Cut { kind: "photo".into(), path: img.to_str().unwrap().into(), start: 0.0, dur: d, subs: vec![], talk: vec![], stabilize: false, shake: 0.0, gyro: false, caption: None });
            cuts.push(Cut { kind: "video".into(), path: src.to_str().unwrap().into(), start: 2.0 + i as f64 * 0.5, dur: 2.02 + (i % 2) as f64 * 0.07, subs: vec![], talk: vec![], stabilize: false, shake: 0.0, gyro: false, caption: None });
        }
        let out = dir.join("o.mp4");
        let r = render(&cuts, None, &out, &dir.join("work"), |_, _, _| {}).unwrap();
        let j = ffprobe_json(&["-show_entries", "stream=codec_type,duration", out.to_str().unwrap()]).unwrap();
        let dur = |t: &str| j["streams"].as_array().unwrap().iter().find(|s| s["codec_type"] == t).unwrap()["duration"].as_str().unwrap().parse::<f64>().unwrap();
        let plan = quant(cuts.iter().map(|c| c.dur).sum());
        assert!(r.decode_ok);
        assert!((dur("video") - dur("audio")).abs() < 0.1, "video {} audio {}", dur("video"), dur("audio"));
        assert!((dur("video") - plan).abs() < 0.1, "video {} plan {plan}", dur("video"));
    }

    #[test]
    fn durations_are_whole_frames() {
        for d in [1.98, 2.02, 5.36, 1.32] {
            let f = quant(d) * 30.0;
            assert!((f - f.round()).abs() < 1e-9 && (quant(d) - d).abs() <= 1.0 / 60.0 + 1e-9, "{d}");
        }
    }

    #[test]
    fn frame_rounding_keeps_later_cuts_on_time() {
        let cut = Cut { kind: "photo".into(), path: "test.jpg".into(), start: 0.0, dur: 1.98, talk: vec![], subs: vec![], stabilize: false, shake: 0.0, gyro: false, caption: None };
        let mut actual = 0.0;
        for (i, cut) in quantize_cuts(&vec![cut; 56]).iter().enumerate() {
            actual += cut.dur;
            assert!((actual - 1.98 * (i + 1) as f64).abs() <= 1.0 / 60.0 + 1e-9);
        }
    }

    #[test]
    fn silence_parse() {
        let log = "[silencedetect] silence_start: 1.5\n[silencedetect] silence_end: 3.5 | silence_duration: 2\n[silencedetect] silence_start: 9";
        assert_eq!(parse_silences(log, 10.0), vec![(1.5, 3.5), (9.0, 10.0)]);
    }

    /// A static scene filmed with a shaking camera: stabilizing the cut must lower the frame-to-frame change.
    #[test]
    fn stabilize_reduces_shake() {
        let dir = std::env::temp_dir().join("autovlog_stab_test");
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let src = dir.join("shaky.mp4");
        ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "smptebars=size=1280x720:rate=30:duration=5", "-vf", "crop=1100:620:'90+60*sin(n*2.3)':'50+35*sin(n*3.1+1)'", "-c:v", "libx264", src.to_str().unwrap()]).unwrap();
        let motion = |stab: bool| {
            let out = dir.join(format!("o{stab}.mp4"));
            let cut = Cut { kind: "video".into(), path: src.to_str().unwrap().into(), start: 0.5, dur: 3.0, subs: vec![], talk: vec![], stabilize: stab, shake: 1.0, gyro: false, caption: None };
            let r = render(&[cut], None, &out, &dir.join(format!("work{stab}")), |_, _, _| {}).unwrap();
            assert_eq!(r.stabilized, stab as usize);
            let (log, _) = ffmpeg(&["-v", "info", "-i", out.to_str().unwrap(), "-vf", "tblend=all_mode=difference,signalstats,metadata=print:key=lavfi.signalstats.YAVG:file=-", "-f", "null", "-"]).unwrap();
            let v: Vec<f64> = log.lines().filter_map(|l| l.split("YAVG=").nth(1)?.trim().parse().ok()).collect();
            v.iter().sum::<f64>() / v.len() as f64
        };
        let (plain, stab) = (motion(false), motion(true));
        assert!(stab < plain * 0.6, "frame difference plain {plain:.2} vs stabilized {stab:.2}");
    }

    /// With stabilization on, only cuts whose measured shake reaches the threshold are stabilized.
    #[test]
    fn only_shaky_cuts_are_stabilized() {
        let dir = std::env::temp_dir().join("autovlog_gate_test");
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let src = dir.join("v.mp4");
        ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "smptebars=size=640x360:rate=30:duration=4", "-c:v", "libx264", src.to_str().unwrap()]).unwrap();
        let cut = |shake: f64| Cut { kind: "video".into(), path: src.to_str().unwrap().into(), start: 0.0, dur: 2.0, subs: vec![], talk: vec![], stabilize: true, shake, gyro: false, caption: None };
        let r = render(&[cut(0.1), cut(0.8), cut(crate::shake::THRESHOLD)], None, &dir.join("o.mp4"), &dir.join("work"), |_, _, _| {}).unwrap();
        assert_eq!((r.stabilized, r.gyroflow), (2, 0));
    }

    /// Average luma of a region of one output frame (`n`th frame, crop w:h:x:y).
    fn luma(file: &Path, n: usize, crop: &str) -> f64 {
        let vf = format!("select=eq(n\\,{n}),crop={crop},signalstats,metadata=print:key=lavfi.signalstats.YAVG:file=-");
        let (log, _) = ffmpeg(&["-v", "error", "-i", file.to_str().unwrap(), "-vf", &vf, "-frames:v", "1", "-f", "null", "-"]).unwrap();
        log.split("YAVG=").nth(1).unwrap().trim().parse().unwrap()
    }

    /// A portrait photo fills the 16:9 frame with its blurred copy (no black bars) and zooms smoothly, alternating direction.
    #[test]
    fn portrait_photo_fills_frame_and_zooms_smoothly() {
        let dir = std::env::temp_dir().join("autovlog_photo_test");
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let img = dir.join("tall.png");
        ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=600x900", "-frames:v", "1", img.to_str().unwrap()]).unwrap();
        let photo = Cut { kind: "photo".into(), path: img.to_str().unwrap().into(), start: 0.0, dur: 2.0, subs: vec![], talk: vec![], stabilize: false, shake: 0.0, gyro: false, caption: None };
        let out = dir.join("o.mp4");
        let steps = std::sync::Mutex::new(vec![]);
        let r = render(&[photo.clone(), photo], None, &out, &dir.join("work"), |s, d, t| steps.lock().unwrap().push(format!("{s}{d}/{t}"))).unwrap();
        assert!(r.decode_ok, "{}", r.decode_error);
        // the screen's stage line: each cut, then join -> mix -> check
        assert_eq!(steps.into_inner().unwrap(), ["cut0/2", "cut1/2", "join2/2", "mix2/2", "check2/2"]);
        // the side bands (portrait photo leaves ~660px each side) are filled, not black
        for n in [0, 59, 60, 119] {
            assert!(luma(&out, n, "600:2160:0:0") > 25.0 && luma(&out, n, "600:2160:3240:0") > 25.0, "black side at frame {n}");
        }
        // zoom: every frame moves a little (no frozen frames, no jumps); cut 1 zooms in, cut 2 zooms out
        let (log, _) = ffmpeg(&["-v", "error", "-i", out.to_str().unwrap(), "-vf", "crop=1600:1600:1120:280,tblend=all_mode=difference,signalstats,metadata=print:key=lavfi.signalstats.YAVG:file=-", "-f", "null", "-"]).unwrap();
        let d: Vec<f64> = log.lines().filter_map(|l| l.split("YAVG=").nth(1)?.trim().parse().ok()).collect();
        let within: Vec<f64> = d[1..58].to_vec(); // inside cut 1, away from the cut boundary
        let mean = within.iter().sum::<f64>() / within.len() as f64;
        // even steps: integer-pixel zoom (old zoompan) alternates small and large steps, cv 0.40 here; subpixel 0.14 (encoder noise)
        let sd = (within.iter().map(|x| (x - mean).powi(2)).sum::<f64>() / within.len() as f64).sqrt();
        assert!(mean > 0.0 && sd / mean < 0.25, "uneven zoom steps (cv {}): {within:?}", sd / mean);
        // first vs last frame of cut 1 differ: the picture was magnified (2.35 here, encoder noise ~0.1)
        let (log, _) = ffmpeg(&["-v", "error", "-i", out.to_str().unwrap(), "-vf", "select='eq(n\\,0)+eq(n\\,59)',tblend=all_mode=difference,signalstats,metadata=print:key=lavfi.signalstats.YAVG:file=-", "-f", "null", "-"]).unwrap();
        let moved: f64 = log.split("YAVG=").nth(1).unwrap().trim().parse().unwrap();
        assert!(moved > 1.0, "no zoom: {moved}");
    }

    /// Every render is 3840x2160 whatever the source size or orientation (small sources are upscaled).
    #[test]
    fn output_is_always_4k() {
        let dir = std::env::temp_dir().join("autovlog_4k_test");
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let size = |w: u32, h: u32| {
            let img = dir.join(format!("{w}x{h}.png"));
            ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", &format!("testsrc2=size={w}x{h}"), "-frames:v", "1", img.to_str().unwrap()]).unwrap();
            let c = Cut { kind: "photo".into(), path: img.to_str().unwrap().into(), start: 0.0, dur: 0.5, subs: vec![], talk: vec![], stabilize: false, shake: 0.0, gyro: false, caption: None };
            let out = dir.join(format!("{w}x{h}.mp4"));
            render(&[c], None, &out, &dir.join("work"), |_, _, _| {}).unwrap();
            let j = ffprobe_json(&["-select_streams", "v", "-show_entries", "stream=width,height", out.to_str().unwrap()]).unwrap();
            (j["streams"][0]["width"].as_u64().unwrap(), j["streams"][0]["height"].as_u64().unwrap())
        };
        assert_eq!(size(1920, 1080), (3840, 2160));
        assert_eq!(size(600, 900), (3840, 2160)); // portrait
    }

    /// A corrected caption (`subtitleText`) is burned instead of the raw recognized lines; "" burns nothing.
    #[test]
    fn corrected_caption_wins_over_raw_subtitles() {
        let dir = std::env::temp_dir().join("autovlog_caption_test");
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let src = dir.join("gray.mp4");
        ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "color=c=gray:size=640x360:rate=30:duration=3", "-c:v", "libx264", src.to_str().unwrap()]).unwrap();
        let raw = vec![crate::speech::Seg { start: 0.0, end: 2.0, text: "원 원본 자 막".into() }];
        let bottom = |subs: Vec<crate::speech::Seg>, caption: Option<&str>, tag: &str| {
            let out = dir.join(format!("{tag}.mp4"));
            let c = Cut { kind: "video".into(), path: src.to_str().unwrap().into(), start: 0.0, dur: 2.0, subs, talk: vec![], stabilize: false, shake: 0.0, gyro: false, caption: caption.map(String::from) };
            render(&[c], None, &out, &dir.join(format!("w{tag}")), |_, _, _| {}).unwrap();
            luma(&out, 30, "3840:400:0:1760")
        };
        let plain = bottom(vec![], None, "plain");
        let fixed = bottom(raw.clone(), Some("원본 자막 고침"), "fixed");
        let raw_only = bottom(raw.clone(), None, "raw");
        assert!((fixed - plain).abs() > 0.5 && (raw_only - plain).abs() > 0.5, "subtitles burned: plain {plain} fixed {fixed} raw {raw_only}");
        assert!((fixed - raw_only).abs() > 0.05, "caption replaced the raw text");
        assert!((bottom(raw, Some(""), "none") - plain).abs() < 0.05, "\"\" removes subtitles");
    }
}
