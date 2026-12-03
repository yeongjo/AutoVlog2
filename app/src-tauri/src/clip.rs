//! CLIP ViT-L/14 image embeddings (768-d, unit length) and the LAION aesthetic score, through PhotoPick's ONNX code.
//! ONNX Runtime can only be loaded from one DLL path per process, so photos and video frames share one loaded model.
//! Model files (not in git): `onnxruntime.dll` 1.22.x, `clip_visual.onnx`, `aesthetic_mlp.onnx` in
//! `%LOCALAPPDATA%\AutoVlog\clip` or PhotoPick's `%APPDATA%\com.autovlog.photopick\models`. Missing -> features off.
use crate::ff::{ffmpeg, tools_dir};
use photopick::analysis::{self, Models};
use serde::{Deserialize, Serialize};
use std::{collections::BTreeMap, path::{Path, PathBuf}, sync::Mutex};

static MODELS: Mutex<Option<Option<Models>>> = Mutex::new(None);

pub fn dir() -> Option<PathBuf> {
    let own = tools_dir().map(|d| d.join("clip"));
    let pp = std::env::var_os("APPDATA").map(|a| PathBuf::from(a).join("com.autovlog.photopick/models"));
    [own, pp].into_iter().flatten().find(|d| ["onnxruntime.dll", "clip_visual.onnx", "aesthetic_mlp.onnx"].iter().all(|f| d.join(f).is_file()))
}

/// Runs `f` with the shared model (loaded on first use); None when the model files are missing or fail to load.
pub fn with<R>(f: impl FnOnce(&mut Models) -> R) -> Option<R> {
    let mut g = MODELS.lock().ok()?;
    let m = g.get_or_insert_with(|| {
        let d = dir()?;
        Models::load(&d.join("onnxruntime.dll"), &d.join("clip_visual.onnx"), &d.join("aesthetic_mlp.onnx")).ok()
    });
    m.as_mut().map(f)
}

#[derive(Clone, Debug)]
pub struct Emb {
    /// raw LAION aesthetic score (roughly 3..8 for photos)
    pub aesthetic: f64,
    pub vec: Vec<f32>,
}

/// Aesthetic score as 0..1 for ranking: 3 -> 0, 7 -> 1 (frames of 640 px proxy videos score 3.4..4.4 in practice).
pub fn norm(aesthetic: f64) -> f64 {
    ((aesthetic - 3.0) / 4.0).clamp(0.0, 1.0)
}

#[derive(Serialize, Deserialize, Default)]
struct Cache {
    version: String,
    items: BTreeMap<u64, (f64, Vec<f32>)>,
}

/// (aesthetic, embedding) of the frame of `video` at `t` seconds.
fn infer_frame(video: &str, t: f64) -> Option<(f32, Vec<f32>)> {
    static N: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
    let tmp = std::env::temp_dir().join(format!("autovlog-frame-{}-{}.jpg", std::process::id(), N.fetch_add(1, std::sync::atomic::Ordering::Relaxed)));
    let r = ffmpeg(&["-y", "-v", "error", "-ss", &format!("{t:.3}"), "-i", video, "-frames:v", "1", "-q:v", "2", tmp.to_str()?]).ok().and_then(|_| analysis::decode(&tmp).ok()).and_then(|img| with(|m| m.infer(&img).ok()).flatten()).map(|(v, a)| (a, v));
    let _ = std::fs::remove_file(&tmp);
    r
}

/// Embeddings of the frames at `times` (seconds) of one video, cached in `<cache>/<key>.clip.json` per model version.
pub fn embed(cache: &Path, key: &str, video: &str, times: &[f64]) -> Vec<Option<Emb>> {
    let file = cache.join(format!("{key}.clip.json"));
    let Some(version) = with(|m| m.version.clone()) else { return vec![None; times.len()] };
    let mut c: Cache = std::fs::read_to_string(&file).ok().and_then(|s| serde_json::from_str(&s).ok()).filter(|c: &Cache| c.version == version).unwrap_or_default();
    c.version = version;
    let mut dirty = false;
    let out = times.iter().map(|t| {
        let k = (t * 1000.0).round().max(0.0) as u64;
        if !c.items.contains_key(&k) {
            let (a, v) = infer_frame(video, *t)?;
            c.items.insert(k, (a as f64, v));
            dirty = true;
        }
        c.items.get(&k).map(|(a, v)| Emb { aesthetic: *a, vec: v.clone() })
    }).collect();
    if dirty {
        let _ = std::fs::create_dir_all(cache);
        let _ = std::fs::write(&file, serde_json::to_string(&c).unwrap());
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn aesthetic_is_normalized_to_unit_range() {
        assert_eq!((norm(2.0), norm(5.0), norm(9.0)), (0.0, 0.5, 1.0));
    }

    /// A real frame gives a unit-length 768-d embedding, a sane score, and the second call comes from the cache.
    #[test]
    fn frame_embedding_is_unit_length_and_cached() {
        if dir().is_none() {
            return;
        }
        let d = std::env::temp_dir().join("autovlog_clip_test");
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        let v = d.join("v.mp4");
        ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=10:duration=3", "-c:v", "libx264", v.to_str().unwrap()]).unwrap();
        let e = embed(&d, "k", v.to_str().unwrap(), &[1.0, 2.0]);
        let e0 = e[0].as_ref().unwrap();
        assert_eq!(e0.vec.len(), 768);
        assert!((e0.vec.iter().map(|x| x * x).sum::<f32>() - 1.0).abs() < 1e-3 && e0.aesthetic > 0.0 && e0.aesthetic < 10.0);
        assert!(e[1].is_some() && d.join("k.clip.json").is_file());
        std::fs::remove_file(&v).unwrap(); // cached: no frame needed any more
        assert_eq!(embed(&d, "k", v.to_str().unwrap(), &[1.0])[0].as_ref().unwrap().vec, e0.vec);
    }
}
