//! Gyroflow stabilization for videos that carry gyro data (most Sony/GoPro/DJI action cameras), via the Gyroflow CLI.
//! Gyroflow is an external program: `GYROFLOW_PATH`, `%LOCALAPPDATA%\AutoVlog\gyroflow\Gyroflow.exe`, or the winget install
//! (`winget install Gyroflow.Gyroflow`). Not found -> every cut uses vidstab. Originals are never written next to:
//! the project file lives in the work folder beside a hard link of the video.
use crate::ff::{run_timeout, tools_dir};
use serde_json::{json, Value};
use std::path::{Path, PathBuf};

pub fn exe() -> Option<PathBuf> {
    let env = std::env::var_os("GYROFLOW_PATH").map(PathBuf::from);
    let own = tools_dir().map(|d| d.join("gyroflow/Gyroflow.exe"));
    let winget = std::env::var_os("LOCALAPPDATA").and_then(|l| {
        std::fs::read_dir(PathBuf::from(l).join("Microsoft/WinGet/Packages")).ok()?.flatten()
            .find(|e| e.file_name().to_string_lossy().starts_with("Gyroflow.Gyroflow_"))
            .map(|e| e.path().join("Gyroflow.exe"))
    });
    [env, own, winget].into_iter().flatten().find(|p| p.is_file())
}

fn url(dir: &Path) -> String {
    format!("file:///{}", dir.to_string_lossy().replace('\\', "/").trim_start_matches('/'))
}

/// True when the video has a gyro track: Gyroflow's per-frame camera metadata holds any angular velocity or any orientation
/// other than the identity (Sony stores orientation, not velocity). Videos without gyro still export one all-neutral entry per frame. Any failure counts as "no gyro".
pub fn has_gyro(video: &str, work: &Path) -> bool {
    let Some(exe) = exe() else { return false };
    if std::fs::create_dir_all(work).is_err() {
        return false;
    }
    let out = work.join(format!("gyro-{}.json", std::process::id()));
    let spec = format!("3:{}", out.to_string_lossy().replace('\\', "/"));
    let fields = "{'original':{'gyroscope':true,'accelerometer':false,'quaternion':true,'euler_angles':false},'stabilized':{'quaternion':false,'euler_angles':false},'zooming':{'minimal_fovs':false,'fovs':false,'focal_length':false}}";
    let ok = run_timeout(&exe, &[video, "--export-metadata", &spec, "--export-metadata-fields", fields], 180).is_ok();
    let text = std::fs::read_to_string(&out).ok();
    let _ = std::fs::remove_file(&out);
    let moving = |f: &Value| {
        let nonzero = |k: &str, rest: &[f64]| f[k].as_array().is_some_and(|a| a.iter().zip(rest).any(|(x, r)| (x.as_f64().unwrap_or(*r) - r).abs() > 1e-9));
        nonzero("org_gyro", &[0.0; 3]) || nonzero("org_quat", &[1.0, 0.0, 0.0, 0.0])
    };
    ok && text.and_then(|t| serde_json::from_str::<Vec<Value>>(&t).ok()).is_some_and(|v| v.iter().any(moving))
}

/// Turns Gyroflow's default project for `video` into one that renders only [start, start+dur+pad) as an at-most-4K
/// H.264 file in `out_dir`, without audio (the cut's sound comes from the original) and with dynamic zoom to hide borders.
pub fn edit_project(p: &mut Value, start: f64, dur: f64, out_dir: &Path, out_name: &str) {
    // whole milliseconds: Gyroflow reads these as integers and panics on 3000.0
    p["trim_ranges_ms"] = json!([[(start * 1000.0).round() as i64, ((start + dur + PAD) * 1000.0).round() as i64]]);
    let (w, h) = (p["video_info"]["width"].as_f64().unwrap_or(1920.0), p["video_info"]["height"].as_f64().unwrap_or(1080.0));
    let k = (3840.0 / w.max(h)).min(1.0); // 4K stays 4K for a 4K render
    let even = |x: f64| ((x * k / 2.0).round() * 2.0).max(2.0);
    p["output"]["codec"] = json!("H.264/AVC");
    p["output"]["bitrate"] = json!(80); // intermediate file, re-encoded by the render
    p["output"]["use_gpu"] = json!(true);
    p["output"]["audio"] = json!(false);
    p["output"]["output_folder"] = json!(url(out_dir));
    p["output"]["output_filename"] = json!(out_name);
    p["output"]["output_width"] = json!(even(w) as i64);
    p["output"]["output_height"] = json!(even(h) as i64);
    p["stabilization"]["adaptive_zoom_window"] = json!(4.0);
}

/// Extra seconds rendered after the cut so the stabilized file is never shorter than the cut.
const PAD: f64 = 0.25;

/// Stabilizes seconds [start, start+dur) of `video` into `work/<tag>.gf.mp4`, whose time 0 is `start`.
pub fn stabilize(video: &str, start: f64, dur: f64, work: &Path, tag: &str) -> Result<PathBuf, String> {
    let exe = exe().ok_or("Gyroflow 없음")?;
    std::fs::create_dir_all(work).map_err(|e| e.to_string())?;
    let ext = Path::new(video).extension().and_then(|e| e.to_str()).unwrap_or("mp4");
    let link = work.join(format!("{tag}.src.{ext}"));
    let _ = std::fs::remove_file(&link);
    // An external drive cannot hard-link into the work directory, so copy only when needed.
    if std::fs::hard_link(video, &link).is_err() {
        std::fs::copy(video, &link).map_err(|e| format!("작업용 영상 복사 실패: {e}"))?;
    }
    let project = link.with_extension("gyroflow");
    let r = (|| {
        run_timeout(&exe, &[link.to_str().unwrap(), "--export-project", "1"], 180)?;
        let mut p: Value = serde_json::from_str(&std::fs::read_to_string(&project).map_err(|e| e.to_string())?).map_err(|e| e.to_string())?;
        let name = format!("{tag}.gf.mp4");
        let out = work.join(&name);
        let _ = std::fs::remove_file(&out);
        edit_project(&mut p, start, dur, work, &name);
        std::fs::write(&project, p.to_string()).map_err(|e| e.to_string())?;
        run_timeout(&exe, &[project.to_str().unwrap(), "-f"], 900)?;
        if out.is_file() { Ok(out) } else { Err("Gyroflow 출력 없음".to_string()) }
    })();
    let _ = std::fs::remove_file(&link);
    let _ = std::fs::remove_file(&project);
    r
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn project_renders_only_the_cut_at_most_4k_without_audio() {
        let mut p = json!({ "video_info": { "width": 5760, "height": 3240 }, "output": { "codec": "H.265/HEVC", "audio": true }, "stabilization": {}, "trim_ranges_ms": [] });
        edit_project(&mut p, 3.0, 2.0, Path::new("C:\\w\\x"), "a.gf.mp4");
        assert_eq!(p["trim_ranges_ms"], json!([[3000, 5250]]));
        assert_eq!((p["output"]["output_width"].as_i64(), p["output"]["output_height"].as_i64()), (Some(3840), Some(2160)));
        assert_eq!((p["output"]["codec"].as_str(), p["output"]["audio"].as_bool()), (Some("H.264/AVC"), Some(false)));
        assert_eq!(p["output"]["output_folder"], "file:///C:/w/x");
        // small sources are not upscaled
        let mut q = json!({ "video_info": { "width": 1280, "height": 720 } });
        edit_project(&mut q, 0.0, 1.0, Path::new("/w"), "b.mp4");
        assert_eq!(q["output"]["output_width"].as_i64(), Some(1280));
    }

    /// A plain test video has no gyro track (skipped when Gyroflow is not installed).
    #[test]
    fn video_without_gyro_is_detected() {
        if exe().is_none() {
            return;
        }
        let dir = std::env::temp_dir().join("autovlog_gyro_test");
        std::fs::create_dir_all(&dir).unwrap();
        let src = dir.join("plain.mp4");
        crate::ff::ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "testsrc=size=320x180:rate=24:duration=3", "-c:v", "libx264", src.to_str().unwrap()]).unwrap();
        assert!(!has_gyro(src.to_str().unwrap(), &dir));
    }

    /// Real camera clip with gyro (Sony, 260725): detected, and a 2 s Gyroflow cut starts where the original cut starts.
    #[test]
    #[ignore = "needs Gyroflow and the owner's 260725 folder"]
    fn real_gyro_clip_is_detected_and_stabilized_in_place() {
        let src = "C:/Users/syj24/Pictures/cam/260725/20260725_C2305.MP4";
        let dir = std::env::temp_dir().join("autovlog_gyro_real");
        let _ = std::fs::remove_dir_all(&dir);
        assert!(has_gyro(src, &dir));
        let out = stabilize(src, 3.0, 2.0, &dir, "t").unwrap();
        // first stabilized frame must be nearer to the original frame at 3.0 s than to its neighbours 0.25 s away
        let ssim = |a: &str, ta: &str, b: &str, tb: &str| {
            let (_, log) = crate::ff::ffmpeg(&["-v", "info", "-ss", ta, "-i", a, "-ss", tb, "-i", b, "-frames:v", "1", "-filter_complex",
                "[0:v]scale=480:270,setsar=1[a];[1:v]scale=480:270,setsar=1[b];[a][b]ssim", "-f", "null", "-"]).unwrap();
            log.split("All:").nth(1).unwrap_or_else(|| panic!("FFmpeg did not compare frames: {log}")).split_whitespace().next().unwrap().parse::<f64>().unwrap()
        };
        let o = out.to_str().unwrap();
        let (at, before, after) = (ssim(o, "0", src, "3.0"), ssim(o, "0", src, "2.75"), ssim(o, "0", src, "3.25"));
        eprintln!("ssim at {at:.3} before {before:.3} after {after:.3}");
        assert!(at > before && at > after);
    }
}
