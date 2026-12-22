//! Photo choice, reusing PhotoPick's analysis (quality + dHash + CLIP aesthetic score) as a path dependency.
//! 1) A day with an export folder (`<root>/export/<day>`, or `<photos>/export`) uses exactly those photos.
//! 2) Otherwise near-duplicates are grouped by dHash and the best photo of each group is picked.
//! Sharpness and exposure work even without CLIP.
use photopick::analysis::{self, Quality};
use crate::media::Media;
use std::path::{Path, PathBuf};

/// Stricter threshold than PhotoPick uses to call two photos "similar" (Hamming distance of 64-bit dHash).
const SIMILAR: u32 = 10;

/// Where a day folder's export may be: `<root>/export/<day>`, `<day>/export`.
pub fn export_dirs(photos: &Path) -> Vec<PathBuf> {
    let outer = photos.file_name().and_then(|day| Some(photos.parent()?.parent()?.join("export").join(day)));
    outer.into_iter().chain([photos.join("export")]).collect()
}

pub fn export_dir(photos: &Path) -> Option<PathBuf> {
    export_dirs(photos).into_iter()
        .find(|d| d.is_dir() && std::fs::read_dir(d).map(|r| r.flatten().any(|e| is_image(&e.path()))).unwrap_or(false))
}

fn is_image(p: &Path) -> bool {
    matches!(p.extension().and_then(|e| e.to_str()).map(str::to_lowercase).as_deref(), Some("jpg" | "jpeg" | "png" | "webp" | "tif" | "tiff"))
}

fn similar(a: &Quality, b: &Quality) -> bool {
    match (u64::from_str_radix(&a.dhash, 16), u64::from_str_radix(&b.dhash, 16)) {
        (Ok(a), Ok(b)) => (a ^ b).count_ones() <= SIMILAR,
        _ => false,
    }
}

/// Groups consecutive-in-time near duplicates (`items` are in capture order) and returns the index of the best of each group.
/// Compare against the first photo to avoid chaining different scenes.
pub fn choose(items: &[(Quality, Option<f32>)]) -> Vec<bool> {
    let mut pick = vec![false; items.len()];
    let mut i = 0;
    while i < items.len() {
        let mut j = i + 1;
        while j < items.len() && similar(&items[i].0, &items[j].0) {
            j += 1;
        }
        let quality = |k: usize| {
            let (q, aesthetic) = &items[k];
            aesthetic.unwrap_or(5.0) + 0.55 * q.sharpness.ln_1p() - 3.0 * (q.clipped_dark + q.clipped_light)
        };
        let best = (i..j).max_by(|a, b| quality(*a).total_cmp(&quality(*b))).unwrap();
        pick[best] = true;
        i = j;
    }
    pick
}

// Compare only consecutive photos within a burst. A video or unreadable photo ends the group.
pub fn mark_bursts(list: &mut [Media]) {
    let time = |m: &Media| chrono::NaiveDateTime::parse_from_str(&m.taken_at, "%Y-%m-%d %H:%M:%S").ok();
    for group in list.chunk_by_mut(|a,b| a.kind == "photo" && b.kind == "photo"
        && time(a).zip(time(b)).is_some_and(|(a,b)| (b-a).num_seconds().abs() <= 10)) {
        if group.len() < 2 { continue; }
        let mut items = vec![];
        for m in group.iter() {
            if crate::ff::stopped() { return; }
            let Ok(img) = analysis::decode(Path::new(&m.path)) else {
                items.push(None);
                continue;
            };
            let score = crate::clip::with(|model| model.infer(&img).ok().map(|(_, s)| s)).flatten();
            items.push(Some((analysis::quality(&img), score)));
        }
        let mut start = 0;
        for run in items.split(Option::is_none) {
            let selected = choose(&run.iter().flatten().cloned().collect::<Vec<_>>());
            for (i, keep) in selected.into_iter().enumerate() { group[start+i].excluded = !keep; }
            start += run.len() + 1;
        }
    }
}

/// The photos and videos to edit from these folders, in capture order. A day with an export folder uses exactly those
/// photos; otherwise the spares of each burst are marked `excluded`. `known` = files an edit already uses (the copy to keep
/// of a file stored twice), `only` = just what these folders of the set bring.
pub fn material(folders: &[String], known: &[String], only: Option<&[String]>) -> Vec<Media> {
    let mut out = vec![];
    for (mut list, exported) in crate::media::parts(folders, known) {
        if let Some(only) = only {
            list.retain(|m| crate::sets::home(folders, &m.path).is_some_and(|f| only.iter().any(|o| crate::session::norm(o) == crate::session::norm(f))));
        }
        if !exported { mark_bursts(&mut list); }
        out.extend(list);
    }
    out.sort_by(|a, b| a.taken_at.cmp(&b.taken_at)); // stable: a folder's own order stays
    out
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
    fn sharp_photo_wins_without_clip() {
        assert_eq!(choose(&[(q("1", 80.), None), (q("0", 1.), None)]), vec![true, false]);
    }

    #[test]
    fn best_of_each_duplicate_group() {
        // 0,1 near-identical (distance 1); 2 different. Higher score wins in the group; the lone photo is kept.
        let items = vec![(q("0000000000000000", 1.0), Some(5.0)), (q("0000000000000001", 1.0), Some(6.0)), (q("ffffffffffffffff", 1.0), Some(1.0))];
        assert_eq!(choose(&items), vec![false, true, true]);
    }
}
