//! Photo choice, reusing PhotoPick's analysis (quality + dHash + CLIP aesthetic score) as a path dependency.
//! 1) A day with an export folder (`<root>/export/<day>`, or `<photos>/export`) uses exactly those photos.
//! 2) Otherwise near-duplicates are grouped by dHash and the best photo of each group is picked.
//! Without the PhotoPick models every photo stays, unscored.
use photopick::analysis::{self, Models, Quality};
use serde::Serialize;
use std::path::{Path, PathBuf};

/// Same threshold PhotoPick uses to call two photos "similar" (Hamming distance of 64-bit dHash).
const SIMILAR: u32 = 18;

#[derive(Serialize, Clone)]
pub struct Pick {
    pub path: String,
    /// aesthetic score, `None` when the model is missing
    pub score: Option<f32>,
    pub pick: bool,
}

pub fn export_dir(photos: &Path) -> Option<PathBuf> {
    let day = photos.file_name()?;
    [photos.parent()?.parent()?.join("export").join(day), photos.join("export")]
        .into_iter()
        .find(|d| d.is_dir() && std::fs::read_dir(d).map(|r| r.flatten().any(|e| is_image(&e.path()))).unwrap_or(false))
}

fn is_image(p: &Path) -> bool {
    matches!(p.extension().and_then(|e| e.to_str()).map(str::to_lowercase).as_deref(), Some("jpg" | "jpeg" | "png" | "webp" | "tif" | "tiff"))
}

/// PhotoPick's model files (its app-data folder); `None` -> no scores.
fn models() -> Option<Models> {
    let dir = PathBuf::from(std::env::var_os("APPDATA")?).join("com.autovlog.photopick/models");
    Models::load(&dir.join("onnxruntime.dll"), &dir.join("clip_visual.onnx"), &dir.join("aesthetic_mlp.onnx")).ok()
}

fn similar(a: &Quality, b: &Quality) -> bool {
    match (u64::from_str_radix(&a.dhash, 16), u64::from_str_radix(&b.dhash, 16)) {
        (Ok(a), Ok(b)) => (a ^ b).count_ones() <= SIMILAR,
        _ => false,
    }
}

/// Groups consecutive-in-time near duplicates (`items` are in capture order) and returns the index of the best of each group.
/// The aesthetic score decides. ponytail: only compares against the group's first photo (burst shots are adjacent).
pub fn choose(items: &[(Quality, Option<f32>)]) -> Vec<bool> {
    let mut pick = vec![false; items.len()];
    let mut i = 0;
    while i < items.len() {
        let mut j = i + 1;
        while j < items.len() && similar(&items[i].0, &items[j].0) {
            j += 1;
        }
        let best = (i..j).max_by(|a, b| items[*a].1.unwrap_or(0.0).total_cmp(&items[*b].1.unwrap_or(0.0))).unwrap();
        pick[best] = true;
        i = j;
    }
    pick
}

/// `paths` in capture order. Returns one `Pick` each.
pub fn select(photos_dir: &str, paths: &[String]) -> Vec<Pick> {
    if let Some(ex) = export_dir(Path::new(photos_dir)) {
        // exported photos are already the owner's choice: pick all of them, in the day's order of the files
        let mut v: Vec<String> = std::fs::read_dir(ex).into_iter().flatten().flatten().map(|e| e.path()).filter(|p| is_image(p)).map(|p| p.to_string_lossy().into_owned()).collect();
        v.sort();
        return v.into_iter().map(|path| Pick { path, score: None, pick: true }).collect();
    }
    // no model -> no scores, so nothing can be ranked: show every photo
    let Some(mut m) = models() else {
        return paths.iter().map(|p| Pick { path: p.clone(), score: None, pick: true }).collect();
    };
    let items: Vec<(Option<Quality>, Option<f32>)> = paths
        .iter()
        .map(|p| {
            let Ok(img) = analysis::decode(Path::new(p)) else { return (None, None) };
            let score = m.infer(&img).ok().map(|(_, s)| s);
            (Some(analysis::quality(&img)), score)
        })
        .collect();
    // photos that fail to decode stay in (unscored) rather than silently vanishing
    let ok: Vec<usize> = (0..items.len()).filter(|i| items[*i].0.is_some()).collect();
    let chosen = choose(&ok.iter().map(|i| (items[*i].0.clone().unwrap(), items[*i].1)).collect::<Vec<_>>());
    paths
        .iter()
        .enumerate()
        .map(|(i, p)| Pick { path: p.clone(), score: items[i].1, pick: ok.iter().position(|o| *o == i).map(|k| chosen[k]).unwrap_or(true) })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn q(hash: &str, sharp: f32) -> Quality {
        Quality { width: 1, height: 1, luma: 0.5, contrast: 0.1, sharpness: sharp, clipped_dark: 0.0, clipped_light: 0.0, dhash: hash.into() }
    }

    #[test]
    fn export_folder_is_found_only_when_it_has_photos() {
        let root = std::env::temp_dir().join("autovlog_export_test");
        let _ = std::fs::remove_dir_all(&root);
        let (cam, ex) = (root.join("cam/260101"), root.join("export/260101"));
        std::fs::create_dir_all(&cam).unwrap();
        std::fs::create_dir_all(&ex).unwrap();
        assert_eq!(export_dir(&cam), None, "empty export folder");
        std::fs::write(ex.join("a.txt"), "x").unwrap();
        assert_eq!(export_dir(&cam), None, "no image in it");
        std::fs::write(ex.join("a.JPG"), "x").unwrap();
        assert_eq!(export_dir(&cam), Some(ex));
        // no export folder at all, and the sibling-`export` layout
        assert_eq!(export_dir(&root.join("cam")), None);
        std::fs::create_dir_all(cam.join("export")).unwrap();
        std::fs::write(cam.join("export/b.png"), "x").unwrap();
        std::fs::remove_dir_all(root.join("export")).unwrap();
        assert_eq!(export_dir(&cam), Some(cam.join("export")));
    }

    #[test]
    fn best_of_each_duplicate_group() {
        // 0,1 near-identical (distance 1); 2 different. Higher score wins in the group; the lone photo is kept.
        let items = vec![(q("0000000000000000", 1.0), Some(5.0)), (q("0000000000000001", 1.0), Some(6.0)), (q("ffffffffffffffff", 1.0), Some(1.0))];
        assert_eq!(choose(&items), vec![false, true, true]);
    }
}
