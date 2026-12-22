//! Photo culling for a day folder: an automatic 1..5 score, groups of similar shots with one recommended photo,
//! the person's stars (kept in RapidRAW/XMP sidecars, always winning over the automatic score) and the export of
//! the 5-star photos as JPGs into the day's export folder. Source photos are never moved, renamed or deleted.
use crate::rapidraw::{self, Mark};
use photopick::analysis::{self, Quality, Ranker};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

const RAW: [&str; 11] = ["arw", "cr2", "cr3", "nef", "raf", "rw2", "orf", "pef", "srw", "dng", "nrw"];
const PICTURE: [&str; 6] = ["jpg", "jpeg", "png", "tif", "tiff", "webp"];
/// consecutive shots further apart than this never share a group (the owner re-shoots a scene 10..60 s apart)
const BURST_SECS: i64 = 60;
/// dHash Hamming distance (of 64) / CLIP cosine at which two shots count as the same picture (tuned on 260725:
/// re-shots of one scene are cos 0.90..0.98, the next scene 0.45..0.89)
const SAME_HASH: u32 = 12;
const SAME_CLIP: f32 = 0.90;

fn ext(p: &Path) -> String {
    p.extension().and_then(|e| e.to_str()).unwrap_or("").to_lowercase()
}
pub fn is_photo(p: &Path) -> bool {
    let x = ext(p);
    RAW.contains(&x.as_str()) || PICTURE.contains(&x.as_str())
}
fn is_raw(p: &Path) -> bool {
    RAW.contains(&ext(p).as_str())
}

#[cfg(test)]
fn shots(folder: &Path) -> Vec<Vec<PathBuf>> {
    group(crate::media::files(folder))
}

/// The photo files of `files` grouped into shots: those sharing a folder and a stem (`DSC1.JPG` + `DSC1.ARW`), in name order.
pub fn group(files: Vec<PathBuf>) -> Vec<Vec<PathBuf>> {
    let mut by: BTreeMap<String, Vec<PathBuf>> = BTreeMap::new();
    for p in files.into_iter().filter(|p| is_photo(p)) {
        by.entry(p.with_extension("").to_string_lossy().to_lowercase()).or_default().push(p);
    }
    by.into_values().map(|mut v| { v.sort(); v }).collect()
}

/// The file whose pixels are analyzed and shown: a camera JPG beats the RAW's small embedded preview.
pub fn picture(files: &[PathBuf]) -> Option<&PathBuf> {
    files.iter().find(|p| matches!(ext(p).as_str(), "jpg" | "jpeg")).or_else(|| files.iter().find(|p| !is_raw(p)))
}

/// The largest JPEG preview inside a TIFF-based RAW (ARW, NEF, CR2, DNG…), written to `out`.
fn raw_preview(raw: &Path, out: &Path) -> Option<()> {
    let data = std::fs::read(raw).ok()?;
    let ex = exif::Reader::new().read_raw(data.clone()).ok()?;
    let mut best: Option<(usize, usize)> = None;
    for f in ex.fields().filter(|f| f.tag == exif::Tag::JPEGInterchangeFormat) {
        let start = f.value.get_uint(0)? as usize;
        let len = ex.get_field(exif::Tag::JPEGInterchangeFormatLength, f.ifd_num)?.value.get_uint(0)? as usize;
        if start + len <= data.len() && data[start..].starts_with(&[0xff, 0xd8]) && best.is_none_or(|b| len > b.1) {
            best = Some((start, len));
        }
    }
    let (start, len) = best?;
    std::fs::write(out, &data[start..start + len]).ok()
}

/// What one analysis of a picture keeps (cached per file content).
#[derive(Serialize, Deserialize, Clone)]
pub struct Feat {
    pub q: Quality,
    pub aesthetic: Option<f32>,
    #[serde(default)]
    pub emb: Vec<f32>,
    pub view: String,
    pub thumb: String,
    pub taken_at: String,
}

fn analyze(files: &[PathBuf], thumbs: &Path) -> Option<Feat> {
    let key = crate::analysis::cache_key(&files[0].to_string_lossy());
    let view = match picture(files) {
        Some(p) => p.clone(),
        None => {
            let out = thumbs.join(format!("{key}-view.jpg"));
            if !out.is_file() { raw_preview(&files[0], &out)?; }
            out
        }
    };
    let img = analysis::decode(&view).ok()?;
    let thumb = thumbs.join(format!("{key}.jpg"));
    img.thumbnail(480, 480).to_rgb8().save(&thumb).ok()?;
    let (emb, aesthetic) = match crate::clip::with(|m| m.infer(&img).ok()).flatten() {
        Some((v, a)) => (v, Some(a)),
        None => (vec![], None),
    };
    let taken_at = crate::media::photo_time(files.iter().find(|p| is_raw(p)).unwrap_or(&view)).format("%Y-%m-%d %H:%M:%S").to_string();
    Some(Feat { q: analysis::quality(&img), aesthetic, emb, view: view.to_string_lossy().into(), thumb: thumb.to_string_lossy().into(), taken_at })
}

/// One shot as the culling screen shows it.
#[derive(Serialize, Clone, Debug)]
pub struct Photo {
    pub key: String,
    pub files: Vec<String>,
    pub view: String,
    pub thumb: String,
    pub taken_at: String,
    /// automatic score 1..5 and why it is not higher
    pub auto: u8,
    pub reasons: Vec<&'static str>,
    /// the person's stars (RapidRAW, XMP or this app); None = not rated, the automatic score applies
    pub mark: Option<Mark>,
    pub group: usize,
    pub size: usize,
    pub best: bool,
    pub why: String,
    pub edited: bool,
    /// an export JPG this app made for it is there
    pub exported: bool,
}

impl Photo {
    /// The stars that count: a person's always, the automatic score otherwise. Rejected = 0.
    pub fn stars(&self) -> u8 {
        match self.mark {
            Some(m) if m.rejected => 0,
            Some(m) => m.rating,
            None => self.auto,
        }
    }
}

fn person(files: &[PathBuf]) -> Option<Mark> {
    rapidraw::read(files).filter(|m| m.rating > 0 || m.rejected)
}

/// Junk tests on the 256-px analysis (Laplacian variance, mean luma, clipped shares). `typical` = the folder's median
/// sharpness, so a soft lens or a dark venue does not mark everything. ponytail: no face model is installed, so closed
/// eyes are not detected; add one when a face/eye ONNX model is available.
pub fn junk(q: &Quality, typical: f32) -> Vec<&'static str> {
    let mut r = vec![];
    if q.contrast < 0.045 && (q.sharpness < 40.0 || q.luma < 0.18) {
        r.push("실수로 찍힘");
    } else if q.sharpness < 12.0 || (q.sharpness < 0.12 * typical && q.sharpness < 60.0) {
        r.push("흔들림·초점");
    }
    if q.luma < 0.08 || q.clipped_dark > 0.6 {
        r.push("너무 어두움");
    } else if q.luma > 0.92 || q.clipped_light > 0.45 {
        r.push("너무 밝음");
    }
    r
}

/// The automatic 1..5 score: junk is 1; otherwise the learned taste when it beat its baseline, else the aesthetic
/// score (LAION; full-size camera photos of 260725 scored 4.1..5.4), else sharpness against the folder. Mild clipping costs a star.
pub fn auto(q: &Quality, aesthetic: Option<f32>, taste: Option<f32>, typical: f32) -> (u8, Vec<&'static str>) {
    let bad = junk(q, typical);
    if !bad.is_empty() {
        return (1, bad);
    }
    let mut reasons = vec![];
    let mut s: u8 = match (taste, aesthetic) {
        (Some(t), _) => t.round().clamp(2.0, 5.0) as u8,
        (None, Some(a)) if a >= 5.3 => 5,
        (None, Some(a)) if a >= 4.9 => 4,
        (None, Some(a)) if a >= 4.4 => 3,
        (None, Some(_)) => 2,
        (None, None) => if q.sharpness >= typical { 4 } else { 3 },
    };
    if q.clipped_dark > 0.3 || q.clipped_light > 0.2 {
        s = s.saturating_sub(1).max(2);
        reasons.push("노출 아쉬움");
    }
    (s, reasons)
}

fn time(s: &str) -> Option<chrono::NaiveDateTime> {
    chrono::NaiveDateTime::parse_from_str(s, "%Y-%m-%d %H:%M:%S").ok()
}

fn same_picture(a: &Feat, b: &Feat) -> bool {
    let hash = match (u64::from_str_radix(&a.q.dhash, 16), u64::from_str_radix(&b.q.dhash, 16)) {
        (Ok(x), Ok(y)) => (x ^ y).count_ones() <= SAME_HASH,
        _ => false,
    };
    let clip = a.emb.len() == b.emb.len() && !a.emb.is_empty() && a.emb.iter().zip(&b.emb).map(|(x, y)| x * y).sum::<f32>() >= SAME_CLIP;
    hash || clip
}

/// Group numbers for shots in capture order: a shot joins the open group when it was taken within `BURST_SECS` of the
/// previous one and looks like the group's first (comparing with the first keeps a slow pan from chaining scenes).
pub fn groups(feats: &[&Feat]) -> Vec<usize> {
    let mut out = Vec::with_capacity(feats.len());
    let mut first = 0;
    for i in 0..feats.len() {
        let close = i > 0 && time(&feats[i - 1].taken_at).zip(time(&feats[i].taken_at)).is_some_and(|(a, b)| (b - a).num_seconds().abs() <= BURST_SECS);
        if !(close && same_picture(feats[first], feats[i])) {
            first = i;
        }
        out.push(out.last().map_or(0, |g: &usize| g + (first == i) as usize));
    }
    out
}

/// Learned photo taste: the person's stars against CLIP + quality features, PhotoPick's ranker (trained on some
/// folders, checked on the others; it is used only while it beats guessing the average).
#[derive(Serialize, Deserialize, Default)]
pub struct Taste {
    /// file key -> (features, stars 0..5 with rejected = 0, folder)
    pub rated: BTreeMap<String, (Vec<f32>, u8, String)>,
}
const BASIS: &str = "clip-l14+quality-v1";

pub fn features(f: &Feat) -> Option<Vec<f32>> {
    (!f.emb.is_empty()).then(|| f.emb.iter().copied().chain(f.q.vector()).collect())
}

impl Taste {
    pub fn load(file: &Path) -> Self {
        std::fs::read_to_string(file).ok().and_then(|s| serde_json::from_str(&s).ok()).unwrap_or_default()
    }
    pub fn save(&self, file: &Path) -> Result<(), String> {
        crate::session::write(file, &serde_json::to_string(self).map_err(|e| e.to_string())?)
    }
    pub fn ranker(&self) -> Ranker {
        let rows: Vec<analysis::Example> = self.rated.values().map(|(x, r, g)| analysis::Example { x: x.clone(), rating: *r, human: true, group: g.clone() }).collect();
        Ranker::fit(BASIS, &rows)
    }
    pub fn note(&mut self, key: &str, f: &Feat, mark: Option<Mark>, folder: &str) {
        match (mark, features(f)) {
            (Some(m), Some(x)) => { self.rated.insert(key.into(), (x, if m.rejected { 0 } else { m.rating }, crate::session::norm(folder))); }
            _ => { self.rated.remove(key); }
        }
    }
}

/// Feature cache of one folder: file key (path + size + mtime) -> analysis.
type Cache = BTreeMap<String, Feat>;

pub struct Dirs {
    pub cache: PathBuf,
    pub thumbs: PathBuf,
    pub taste: PathBuf,
    pub ledger: PathBuf,
}

impl Dirs {
    pub fn new(data: &Path, folder: &str) -> Self {
        Dirs {
            cache: data.join("cull").join(crate::session::file_name(folder)),
            thumbs: data.join("cache").join("cull"),
            taste: data.join("photo_taste.json"),
            ledger: data.join("exports.json"),
        }
    }
}

#[derive(Serialize)]
pub struct Scan {
    pub photos: Vec<Photo>,
    /// photos the taste model learned from, and whether it is in use
    pub learned: usize,
    pub taste: bool,
    pub export: String,
}

/// Analyzes (or reads from cache) every shot of the folders and scores, groups and marks them together, in capture order.
/// Each folder keeps its own cache, so a folder seen alone is not analyzed again as part of a set.
pub fn scan(folders: &[String], data: &Path, mut progress: impl FnMut(usize, usize)) -> Result<Scan, String> {
    let all: Vec<Vec<Vec<PathBuf>>> = crate::media::unique(folders, &[]).into_iter().map(group).collect();
    let n = all.iter().map(Vec::len).sum();
    let mut found: Vec<(Vec<PathBuf>, Feat)> = vec![];
    let mut done = 0;
    for (folder, shots) in folders.iter().zip(all) {
        let d = Dirs::new(data, folder);
        analyze_all(shots, &d, folders.len() > 1, &mut found, |i| progress(done + i, n))?;
        done = found.len();
    }
    let d = Dirs::new(data, "");
    found.sort_by(|a, b| a.1.taken_at.cmp(&b.1.taken_at).then_with(|| a.0.cmp(&b.0)));

    let marks: Vec<Option<Mark>> = found.iter().map(|(files, _)| person(files)).collect();
    let mut taste = Taste::load(&d.taste);
    for ((files, f), m) in found.iter().zip(&marks) {
        let key = files[0].to_string_lossy();
        taste.note(&key, f, *m, crate::sets::home(folders, &key).unwrap_or(&folders[0]));
    }
    taste.save(&d.taste)?;
    let ranker = taste.ranker();
    let ledger = Ledger::load(&d.ledger);
    let photos = score(&found, &marks, &ranker, &ledger);
    let mut export: Vec<String> = folders.iter().map(|f| export_dir(f).to_string_lossy().into()).collect();
    export.dedup();
    Ok(Scan { photos, learned: ranker.count, taste: ranker.active, export: export.join("\n") })
}

/// One folder's shots with their analysis, added to `found`. `keep` = do not drop cached shots that were not asked for.
fn analyze_all(shots: Vec<Vec<PathBuf>>, d: &Dirs, keep: bool, found: &mut Vec<(Vec<PathBuf>, Feat)>, mut progress: impl FnMut(usize)) -> Result<(), String> {
    std::fs::create_dir_all(&d.thumbs).map_err(|e| e.to_string())?;
    std::fs::create_dir_all(d.cache.parent().unwrap()).map_err(|e| e.to_string())?;
    let mut cache: Cache = std::fs::read_to_string(&d.cache).ok().and_then(|s| serde_json::from_str(&s).ok()).unwrap_or_default();
    let mut fresh: Cache = if keep { cache.clone() } else { BTreeMap::new() };
    // written half way, it keeps what is not looked at yet, so a stopped scan forgets nothing
    let so_far = |fresh: &Cache, cache: &Cache| {
        let all: BTreeMap<_, _> = cache.iter().chain(fresh).collect();
        let _ = crate::session::write(&d.cache, &serde_json::to_string(&all).unwrap_or_default());
    };
    for (i, files) in shots.into_iter().enumerate() {
        if let Err(e) = crate::ff::go_on() {
            so_far(&fresh, &cache);
            return Err(e);
        }
        progress(i);
        let key = crate::analysis::cache_key(&files[0].to_string_lossy());
        let f = match cache.remove(&key) {
            Some(f) if Path::new(&f.thumb).is_file() => Some(f),
            _ => analyze(&files, &d.thumbs),
        };
        if let Some(f) = f {
            fresh.insert(key, f.clone());
            found.push((files, f));
        }
        if i % 20 == 19 { so_far(&fresh, &cache); }
    }
    crate::session::write(&d.cache, &serde_json::to_string(&fresh).map_err(|e| e.to_string())?)
}

/// Scores, groups and recommends (pure apart from the `edited` and `exported` file checks).
pub fn score(found: &[(Vec<PathBuf>, Feat)], marks: &[Option<Mark>], ranker: &Ranker, ledger: &Ledger) -> Vec<Photo> {
    let mut sharp: Vec<f32> = found.iter().map(|(_, f)| f.q.sharpness).collect();
    sharp.sort_by(f32::total_cmp);
    let typical = sharp.get(sharp.len() / 2).copied().unwrap_or(0.0);
    let feats: Vec<&Feat> = found.iter().map(|x| &x.1).collect();
    let gs = groups(&feats);
    let taste: Vec<Option<f32>> = feats.iter().map(|f| features(f).and_then(|x| ranker.score(&x))).collect();
    let mut photos: Vec<Photo> = found.iter().enumerate().map(|(i, (files, f))| {
        let (auto, reasons) = auto(&f.q, f.aesthetic, taste[i], typical);
        Photo {
            key: files[0].to_string_lossy().into(),
            files: files.iter().map(|p| p.to_string_lossy().into()).collect(),
            view: f.view.clone(), thumb: f.thumb.clone(), taken_at: f.taken_at.clone(),
            auto, reasons, mark: marks[i], group: gs[i], size: 0, best: false, why: String::new(),
            edited: files.iter().any(|p| rapidraw::edited(p)),
            exported: ledger.made.iter().any(|m| m.source == files[0].to_string_lossy() && Path::new(&m.out).is_file()),
        }
    }).collect();
    // the best of each group: not junk, then taste (or aesthetic) with sharpness and clipping
    let usable: Vec<bool> = photos.iter().map(|p| p.auto > 1).collect();
    let merit = |i: usize| {
        let q = &feats[i].q;
        let base = taste[i].map(|t| t * 2.0).or(feats[i].aesthetic).unwrap_or(5.0);
        (usable[i], base + 0.55 * q.sharpness.ln_1p() - 3.0 * (q.clipped_dark + q.clipped_light))
    };
    let mut start = 0;
    while start < photos.len() {
        let end = (start..photos.len()).find(|&k| gs[k] != gs[start]).unwrap_or(photos.len());
        let best = (start..end).max_by(|&a, &b| { let (x, y) = (merit(a), merit(b)); x.0.cmp(&y.0).then(x.1.total_cmp(&y.1)) }).unwrap();
        let others: Vec<usize> = (start..end).filter(|&k| k != best).collect();
        let mut why = vec![];
        if !others.is_empty() {
            let top = |v: &dyn Fn(usize) -> f32| others.iter().all(|&k| v(best) >= v(k));
            if taste[best].is_some() && top(&|k| taste[k].unwrap_or(0.0)) { why.push("취향에 가장 가까움"); }
            if top(&|k| feats[k].q.sharpness) { why.push("가장 선명"); }
            if feats[best].aesthetic.is_some() && top(&|k| feats[k].aesthetic.unwrap_or(0.0)) { why.push("구도·색 점수 최고"); }
            if why.is_empty() { why.push("노출·선명도 균형이 가장 좋음"); }
            why.truncate(2);
        }
        for k in start..end {
            photos[k].size = end - start;
            if k == best {
                photos[k].best = true;
                photos[k].why = why.join(" · ");
            } else if photos[k].auto > 4 {
                // one 5 per group: the rest of a burst is a spare
                photos[k].auto = 4;
                photos[k].reasons.push("더 나은 비슷한 사진 있음");
            }
        }
        start = end;
    }
    photos
}

/// Where the day's chosen photos go: `<root>/export/<day>` next to `<root>/cam/<day>` when `<root>/export` exists
/// (the owner's layout), else `<day>/export`. Both are where the editor and the Google Photos upload look.
pub fn export_dir(folder: &str) -> PathBuf {
    let p = Path::new(folder);
    if let (Some(day), Some(root)) = (p.file_name(), p.parent().and_then(Path::parent)) {
        if root.join("export").is_dir() {
            return root.join("export").join(day);
        }
    }
    p.join("export")
}

/// The export JPGs this app wrote, so it only ever replaces or removes its own files.
#[derive(Serialize, Deserialize, Default)]
pub struct Ledger {
    pub made: Vec<Made>,
}
#[derive(Serialize, Deserialize, Clone, PartialEq, Debug)]
pub struct Made {
    pub out: String,
    pub source: String,
    /// sizes and times of what it was made from (files and RapidRAW edits)
    pub from: String,
    /// size and time of the JPG as written; anything else means someone changed it and it is theirs now
    pub stamp: String,
}

fn stamp(p: &Path) -> String {
    p.metadata().map(|m| format!("{}:{:?}", m.len(), m.modified().ok())).unwrap_or_default()
}

impl Ledger {
    pub fn load(file: &Path) -> Self {
        std::fs::read_to_string(file).ok().and_then(|s| serde_json::from_str(&s).ok()).unwrap_or_default()
    }
    pub fn save(&self, file: &Path) -> Result<(), String> {
        crate::session::write(file, &serde_json::to_string_pretty(self).map_err(|e| e.to_string())?)
    }
}

#[derive(Serialize, Default, Debug, PartialEq)]
pub struct Report {
    pub made: usize,
    pub same: usize,
    pub removed: usize,
    /// a file of that name the app did not make (or one changed since) is left alone
    pub kept: Vec<String>,
    pub failed: Vec<String>,
    pub dir: String,
}

/// How a 5-star shot becomes a JPG: RapidRAW for one with RapidRAW edits or without a camera JPG, else a copy of the camera JPG.
pub fn method(files: &[PathBuf]) -> (PathBuf, bool) {
    let edited: Vec<&PathBuf> = files.iter().filter(|p| rapidraw::edited(p)).collect();
    if let Some(p) = edited.iter().find(|p| is_raw(p)).or(edited.first()) {
        return ((*p).clone(), true);
    }
    match files.iter().find(|p| matches!(ext(p).as_str(), "jpg" | "jpeg")) {
        Some(p) => (p.clone(), false),
        None => (files.iter().find(|p| is_raw(p)).unwrap_or(&files[0]).clone(), true),
    }
}

/// Brings each folder's export folder in line with its own 5-star photos (see `export`).
pub fn export_all(folders: &[String], photos: &[Photo], ledger: &mut Ledger, develop: &dyn Fn(&Path, &Path) -> Result<(), String>, mut progress: impl FnMut(usize, usize)) -> Report {
    // a folder that is away (an unplugged drive) has no photos now; its export stays as it is
    let mut by: BTreeMap<PathBuf, Vec<Photo>> = folders.iter().filter(|f| Path::new(f).is_dir()).map(|f| (export_dir(f), vec![])).collect();
    for p in photos {
        if let Some(list) = crate::sets::home(folders, &p.key).and_then(|f| by.get_mut(&export_dir(f))) { list.push(p.clone()); }
    }
    let n = photos.iter().filter(|p| p.stars() == 5).count();
    let mut all = Report { dir: by.keys().map(|d| d.to_string_lossy()).collect::<Vec<_>>().join("\n"), ..Default::default() };
    let mut done = 0;
    for (dir, list) in &by {
        let r = export(list, dir, ledger, develop, |i, _| progress(done + i, n));
        done += list.iter().filter(|p| p.stars() == 5).count();
        (all.made, all.same, all.removed) = (all.made + r.made, all.same + r.same, all.removed + r.removed);
        all.kept.extend(r.kept);
        all.failed.extend(r.failed);
    }
    all
}

/// Makes the export folder match the 5-star photos: new or changed ones are (re)made, unchanged ones skipped, and this
/// app's own files whose photo lost its 5th star are removed. Files the app did not make are never touched.
pub fn export(photos: &[Photo], dir: &Path, ledger: &mut Ledger, develop: &dyn Fn(&Path, &Path) -> Result<(), String>, mut progress: impl FnMut(usize, usize)) -> Report {
    let mut r = Report { dir: dir.to_string_lossy().into(), ..Default::default() };
    let chosen: Vec<&Photo> = photos.iter().filter(|p| p.stars() == 5).collect();
    let in_dir = |m: &Made| Path::new(&m.out).parent() == Some(dir);
    // removals first: a photo that is no longer 5 stars
    ledger.made.retain(|m| {
        if !in_dir(m) || chosen.iter().any(|p| p.key == m.source) { return true; }
        let out = Path::new(&m.out);
        if out.is_file() && stamp(out) == m.stamp {
            match std::fs::remove_file(out) {
                Ok(()) => r.removed += 1,
                Err(e) => { r.failed.push(format!("{}: {e}", m.out)); return true; }
            }
        }
        false
    });
    if !chosen.is_empty() {
        if let Err(e) = std::fs::create_dir_all(dir) {
            r.failed.push(format!("{}: {e}", dir.display()));
            return r;
        }
    }
    let mut names = std::collections::HashSet::new();
    for (i, p) in chosen.iter().enumerate() {
        progress(i, chosen.len());
        let files: Vec<PathBuf> = p.files.iter().map(PathBuf::from).collect();
        let (source, develop_it) = method(&files);
        let from_now = || files.iter().flat_map(|f| [stamp(f), stamp(&rapidraw::rrdata(f))]).collect::<Vec<_>>().join("|") + if develop_it { "|rr" } else { "" };
        let from = from_now();
        let base = source.file_stem().unwrap_or_default().to_string_lossy().to_string();
        // two different photos of one name (another card folder) do not overwrite each other
        let stem = std::iter::once(base.clone()).chain((2..).map(|k| format!("{base}-{k}"))).find(|s| names.insert(s.to_lowercase())).unwrap();
        let out = dir.join(format!("{stem}.jpg"));
        let mine = ledger.made.iter().position(|m| m.out.eq_ignore_ascii_case(&out.to_string_lossy()));
        if out.is_file() {
            match mine {
                Some(k) if stamp(&out) != ledger.made[k].stamp => { r.kept.push(out.to_string_lossy().into()); ledger.made.remove(k); continue; }
                Some(k) if ledger.made[k].from == from && ledger.made[k].source == p.key => { r.same += 1; continue; }
                Some(_) => {}
                None => { r.kept.push(out.to_string_lossy().into()); continue; }
            }
        }
        let tmp = dir.join(format!("{stem}.autovlog-tmp.jpg"));
        let made = if develop_it { develop(&source, &tmp) } else { std::fs::copy(&source, &tmp).map(|_| ()).map_err(|e| e.to_string()) };
        match made.and_then(|_| std::fs::rename(&tmp, &out).map_err(|e| e.to_string())) {
            Ok(()) => {
                if let Some(k) = mine { ledger.made.remove(k); }
                // RapidRAW may rewrite the sidecar while exporting (it adds what it read from the file): stamp it as left
                ledger.made.push(Made { out: out.to_string_lossy().into(), source: p.key.clone(), from: from_now(), stamp: stamp(&out) });
                r.made += 1;
            }
            Err(e) => { let _ = std::fs::remove_file(&tmp); r.failed.push(format!("{}: {e}", source.display())); }
        }
    }
    progress(chosen.len(), chosen.len());
    r
}

#[cfg(test)]
mod tests {
    use super::*;

    fn q(sharp: f32, luma: f32, contrast: f32, hash: &str) -> Quality {
        Quality { width: 10, height: 10, luma, contrast, sharpness: sharp, clipped_dark: 0.0, clipped_light: 0.0, dhash: hash.into() }
    }
    fn feat(at: &str, hash: &str, aesthetic: f32, sharp: f32) -> Feat {
        Feat { q: q(sharp, 0.5, 0.2, hash), aesthetic: Some(aesthetic), emb: vec![], view: String::new(), thumb: String::new(), taken_at: at.into() }
    }

    #[test]
    fn junk_gets_one_star_and_good_photos_can_get_five() {
        let ok = q(300.0, 0.5, 0.2, "0");
        assert_eq!(auto(&ok, Some(6.3), None, 300.0), (5, vec![]));
        assert_eq!(auto(&ok, Some(4.6), None, 300.0).0, 3);
        assert_eq!(auto(&q(5.0, 0.5, 0.2, "0"), Some(6.5), None, 300.0), (1, vec!["흔들림·초점"]));
        assert_eq!(auto(&q(30.0, 0.5, 0.2, "0"), Some(6.5), None, 400.0), (1, vec!["흔들림·초점"]), "much softer than the rest of the day");
        assert_eq!(auto(&q(30.0, 0.5, 0.2, "0"), Some(6.5), None, 40.0).0, 5, "a soft day does not mark everything");
        assert_eq!(auto(&q(8.0, 0.05, 0.02, "0"), Some(6.0), None, 300.0).1, vec!["실수로 찍힘", "너무 어두움"], "pocket shot");
        assert_eq!(auto(&q(300.0, 0.95, 0.1, "0"), Some(6.0), None, 300.0), (1, vec!["너무 밝음"]));
        assert_eq!(auto(&ok, Some(4.0), Some(4.6), 300.0).0, 5, "learned taste wins over the aesthetic score");
        assert_eq!(auto(&ok, None, None, 300.0).0, 4);
    }

    /// Stopped at the second of three shots: the scan ends there, and what earlier scans found out is still cached.
    #[test]
    fn a_stopped_scan_keeps_the_scores_it_had() {
        let d = std::env::temp_dir().join("autovlog_cull_stop");
        let _ = std::fs::remove_dir_all(&d);
        let (day, data) = (d.join("cam/260517"), d.join("data"));
        std::fs::create_dir_all(&day).unwrap();
        for n in 0..3 { crate::ff::ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", &format!("gradients=s=320x200:seed={}:n=4", n + 1), "-frames:v", "1", day.join(format!("DSC{n}.JPG")).to_str().unwrap()]).unwrap(); }
        let folders = [day.to_string_lossy().to_string()];
        assert_eq!(scan(&folders, &data, |_, _| {}).unwrap().photos.len(), 3);
        let cached = || serde_json::from_str::<Cache>(&std::fs::read_to_string(Dirs::new(&data, &folders[0]).cache).unwrap()).unwrap().len();
        assert_eq!(cached(), 3);
        let mut seen = vec![];
        let r = crate::ff::with_job(Some("cull".into()), || scan(&folders, &data, |i, _| { seen.push(i); if i == 1 { crate::ff::stop("cull".into()); } }).is_err());
        assert_eq!((r.unwrap_err().as_str(), seen), (crate::ff::STOPPED, vec![0, 1]));
        assert_eq!(cached(), 3);
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn bursts_group_by_time_and_look() {
        let a = feat("2026-01-01 10:00:00", "0000000000000000", 5.0, 100.0);
        let b = feat("2026-01-01 10:00:03", "0000000000000003", 5.0, 100.0); // same look, 3 s later
        let c = feat("2026-01-01 10:00:05", "ffffffffffffffff", 5.0, 100.0); // different picture
        let d = feat("2026-01-01 10:05:00", "ffffffffffffffff", 5.0, 100.0); // same look as c, 5 min later
        assert_eq!(groups(&[&a, &b, &c, &d]), vec![0, 0, 1, 2]);
        let mut e = feat("2026-01-01 10:05:02", "0f0f0f0f0f0f0f0f", 5.0, 100.0);
        let mut d2 = d.clone();
        (d2.emb, e.emb) = (vec![1.0, 0.0], vec![0.95, 0.312]); // hashes differ, CLIP says same picture
        assert_eq!(groups(&[&d2, &e]), vec![0, 0]);
    }

    fn photos(list: &[(&str, Feat, Option<Mark>)]) -> Vec<Photo> {
        let found: Vec<(Vec<PathBuf>, Feat)> = list.iter().map(|(k, f, _)| (vec![PathBuf::from(k)], f.clone())).collect();
        let marks: Vec<Option<Mark>> = list.iter().map(|x| x.2).collect();
        score(&found, &marks, &Ranker::default(), &Ledger::default())
    }

    #[test]
    fn one_recommended_per_group_and_the_person_always_wins() {
        let p = photos(&[
            ("a", feat("2026-01-01 10:00:00", "0000000000000000", 6.2, 100.0), None),
            ("b", feat("2026-01-01 10:00:02", "0000000000000001", 6.4, 400.0), None),
            ("c", feat("2026-01-01 11:00:00", "ffffffffffffffff", 6.5, 400.0), Some(Mark { rating: 2, rejected: false })),
            ("d", feat("2026-01-01 12:00:00", "00000000ffffffff", 3.5, 400.0), Some(Mark { rating: 5, rejected: false })),
            ("e", feat("2026-01-01 13:00:00", "ffffffff00000000", 6.5, 400.0), Some(Mark { rating: 0, rejected: true })),
        ]);
        assert_eq!(p.iter().map(|x| (x.group, x.best)).collect::<Vec<_>>(), [(0, false), (0, true), (1, true), (2, true), (3, true)]);
        assert_eq!(p[1].why, "가장 선명 · 구도·색 점수 최고");
        assert_eq!((p[0].auto, p[1].auto), (4, 5), "only one 5 per group");
        assert_eq!(p.iter().map(Photo::stars).collect::<Vec<_>>(), [4, 5, 2, 5, 0], "a person's 2 beats auto 5, a person's 5 beats auto 2");
        assert_eq!((p[2].auto, p[3].auto), (5, 2), "the automatic score is kept apart, not overwritten");
    }

    #[test]
    fn a_set_exports_each_day_into_its_own_folder() {
        let d = std::env::temp_dir().join(format!("autovlog_cull_set_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(d.join("export")).unwrap();
        // the same name on two days and in two card folders of one day: three different photos
        let folders: Vec<String> = ["260724", "260725"].iter().map(|n| d.join("cam").join(n).to_string_lossy().into()).collect();
        let shots = [("260724", "100/DSC1.JPG"), ("260724", "101/DSC1.JPG"), ("260725", "DSC1.JPG")];
        let photos: Vec<Photo> = shots.iter().map(|(day, f)| {
            let p = d.join("cam").join(day).join(f);
            std::fs::create_dir_all(p.parent().unwrap()).unwrap();
            std::fs::write(&p, format!("{day} {f}")).unwrap();
            let key = p.to_string_lossy().to_string();
            Photo { files: vec![key.clone()], key, view: String::new(), thumb: String::new(), taken_at: String::new(), auto: 5, reasons: vec![], mark: None, group: 0, size: 1, best: true, why: String::new(), edited: false, exported: false }
        }).collect();
        let mut ledger = Ledger::default();
        let mut run = |photos: &[Photo]| export_all(&folders, photos, &mut ledger, &|_, _| Err("no RapidRAW".into()), |_, _| {});
        let r = run(&photos);
        assert_eq!((r.made, r.failed.len()), (3, 0));
        let read = |f: &str| std::fs::read_to_string(d.join("export").join(f)).unwrap();
        assert_eq!([read("260724/DSC1.jpg"), read("260724/DSC1-2.jpg"), read("260725/DSC1.jpg")], ["260724 100/DSC1.JPG", "260724 101/DSC1.JPG", "260725 DSC1.JPG"]);
        assert_eq!(run(&photos).same, 3);
        // an unplugged day's export is not taken for photos that lost their stars
        std::fs::remove_dir_all(d.join("cam/260725")).unwrap();
        assert_eq!(run(&photos[..2]).removed, 0);
        assert!(d.join("export/260725/DSC1.jpg").exists());
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn export_makes_five_star_jpgs_skips_unchanged_and_removes_only_its_own() {
        let d = std::env::temp_dir().join("autovlog_cull_export_test");
        let _ = std::fs::remove_dir_all(&d);
        let (src, out) = (d.join("cam/260101"), d.join("export/260101"));
        std::fs::create_dir_all(&src).unwrap();
        std::fs::create_dir_all(&out).unwrap();
        for f in ["A.JPG", "B.JPG", "C.ARW", "D.JPG"] { std::fs::write(src.join(f), f).unwrap(); }
        std::fs::write(out.join("D.jpg"), "owner's own").unwrap();
        assert_eq!(export_dir(src.to_str().unwrap()), out);
        let mk = |k: &str, auto: u8, mark: Option<Mark>| Photo {
            key: src.join(k).to_string_lossy().into(), files: vec![src.join(k).to_string_lossy().into()], view: String::new(), thumb: String::new(),
            taken_at: String::new(), auto, reasons: vec![], mark, group: 0, size: 1, best: true, why: String::new(), edited: false, exported: false,
        };
        let developed = std::cell::RefCell::new(vec![]);
        // like RapidRAW, developing rewrites the photo's sidecar (when it has one)
        let develop = |s: &Path, o: &Path| {
            developed.borrow_mut().push(s.to_path_buf());
            let side = rapidraw::rrdata(s);
            if let Ok(t) = std::fs::read_to_string(&side) { std::thread::sleep(std::time::Duration::from_millis(20)); std::fs::write(&side, t.replacen('{', "{\"exif\":{},", 1)).unwrap(); }
            std::fs::write(o, b"developed").map_err(|e| e.to_string())
        };
        let five = Some(Mark { rating: 5, rejected: false });
        let mut ledger = Ledger::default();
        let list = vec![mk("A.JPG", 5, None), mk("B.JPG", 3, five), mk("C.ARW", 2, five), mk("D.JPG", 5, None)];
        let r = export(&list, &out, &mut ledger, &develop, |_, _| {});
        assert_eq!((r.made, r.same, r.removed), (3, 0, 0));
        assert_eq!(r.kept, vec![out.join("D.jpg").to_string_lossy().to_string()], "the owner's file stays");
        assert_eq!(std::fs::read_to_string(out.join("A.jpg")).unwrap(), "A.JPG", "camera JPG copied as is");
        assert_eq!(std::fs::read_to_string(out.join("C.jpg")).unwrap(), "developed", "a lone RAW goes through RapidRAW");
        assert_eq!(std::fs::read_to_string(out.join("D.jpg")).unwrap(), "owner's own");
        // nothing changed: nothing made again
        let r = export(&list, &out, &mut ledger, &develop, |_, _| {});
        assert_eq!((r.made, r.same), (0, 3));
        // B drops to 4 stars (person), A is rejected: only those of ours go
        let list = vec![mk("A.JPG", 5, Some(Mark { rating: 0, rejected: true })), mk("B.JPG", 3, Some(Mark { rating: 4, rejected: false })), mk("C.ARW", 2, five), mk("D.JPG", 1, None)];
        let r = export(&list, &out, &mut ledger, &develop, |_, _| {});
        assert_eq!((r.made, r.same, r.removed), (0, 1, 2));
        assert!(!out.join("A.jpg").exists() && !out.join("B.jpg").exists() && out.join("C.jpg").exists() && out.join("D.jpg").exists());
        // edits in RapidRAW remake the JPG through RapidRAW
        std::fs::write(src.join("A.JPG.rrdata"), r#"{"version":1,"rating":5,"adjustments":{"exposure":0.7}}"#).unwrap();
        let list = vec![mk("A.JPG", 1, five), mk("C.ARW", 2, five)];
        let r = export(&list, &out, &mut ledger, &develop, |_, _| {});
        assert_eq!(r.made, 1);
        assert_eq!(developed.borrow().last().unwrap(), &src.join("A.JPG"));
        let r = export(&list, &out, &mut ledger, &develop, |_, _| {});
        assert_eq!((r.made, r.same), (0, 2), "the sidecar RapidRAW rewrote while exporting is not a new edit");
        // a file of ours changed by hand becomes the owner's: kept, never removed
        std::fs::write(out.join("A.jpg"), "touched up by hand").unwrap();
        let r = export(&[], &out, &mut ledger, &develop, |_, _| {});
        assert_eq!(r.removed, 1, "C (ours, unchanged) goes");
        assert_eq!(std::fs::read_to_string(out.join("A.jpg")).unwrap(), "touched up by hand");
        assert!(src.join("A.JPG").exists() && src.join("C.ARW").exists(), "sources are never touched");
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn shots_pair_raw_and_jpg_and_skip_export() {
        let d = std::env::temp_dir().join("autovlog_cull_shots_test");
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(d.join("export")).unwrap();
        for f in ["DSC1.JPG", "DSC1.ARW", "DSC1.ARW.rrdata", "DSC2.ARW", "clip.MP4", "export/DSC1.jpg"] { std::fs::write(d.join(f), "x").unwrap(); }
        let s = shots(&d);
        let names: Vec<Vec<String>> = s.iter().map(|v| v.iter().map(|p| p.file_name().unwrap().to_string_lossy().into()).collect()).collect();
        assert_eq!(names, vec![vec!["DSC1.ARW", "DSC1.JPG"], vec!["DSC2.ARW"]]);
        assert_eq!(picture(&s[0]).unwrap().file_name().unwrap(), "DSC1.JPG");
        assert_eq!(method(&s[0]), (d.join("DSC1.JPG"), false));
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn raw_only_shot_is_seen_through_its_embedded_preview() {
        let d = std::env::temp_dir().join("autovlog_cull_raw_test");
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        let jpg = d.join("p.jpg");
        crate::ff::ffmpeg(&["-y", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=320x200", "-frames:v", "1", jpg.to_str().unwrap()]).unwrap();
        let preview = std::fs::read(&jpg).unwrap();
        // a minimal little-endian TIFF (the container of ARW/NEF/DNG) whose IFD0 points at the JPEG
        let mut raw = b"II*\0\x08\0\0\0\x02\0".to_vec();
        for (tag, value) in [(0x0201u16, 38u32), (0x0202, preview.len() as u32)] {
            raw.extend(tag.to_le_bytes());
            raw.extend(4u16.to_le_bytes());
            raw.extend(1u32.to_le_bytes());
            raw.extend(value.to_le_bytes());
        }
        raw.extend(0u32.to_le_bytes());
        raw.extend(&preview);
        std::fs::write(d.join("DSC9.ARW"), &raw).unwrap();
        std::fs::remove_file(&jpg).unwrap();
        let s = shots(&d);
        let f = analyze(&s[0], &d).expect("analyzed through the preview");
        assert_eq!((f.q.width, f.q.height), (320, 200));
        assert!(f.view.ends_with("-view.jpg") && Path::new(&f.thumb).is_file());
        assert_eq!(method(&s[0]), (d.join("DSC9.ARW"), true), "a lone RAW is developed by RapidRAW");
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn taste_learns_the_persons_stars_and_takes_over() {
        // stars follow one CLIP direction, unlike the aesthetic score; after enough folders the ranker is used
        let mut t = Taste::default();
        for i in 0..40 {
            let liked = i % 2 == 0;
            let mut f = feat("2026-01-01 10:00:00", "0", 5.0, 100.0);
            f.emb = vec![if liked { 1.0 } else { 0.0 }, if liked { 0.0 } else { 1.0 }, (i % 7) as f32 / 7.0];
            t.note(&format!("p{i}"), &f, Some(Mark { rating: if liked { 5 } else { 2 }, rejected: false }), &format!("day{}", i % 5));
        }
        let r = t.ranker();
        assert!(r.active, "{:?} {:?}", r.validation_mae, r.baseline_mae);
        let mut f = feat("2026-01-01 10:00:00", "0", 5.0, 100.0);
        f.emb = vec![1.0, 0.0, 0.5];
        assert!(r.score(&features(&f).unwrap()).unwrap() > 4.0);
        t.note("p0", &f, None, "day0");
        assert!(!t.rated.contains_key("p0"), "a cleared star is forgotten");
    }
}

#[cfg(test)]
mod calibrate {
    /// Prints the signals of a real folder (read only; thumbnails go to temp): `AUTOVLOG_CULL_DIR=<day> cargo test cull_stats -- --ignored --nocapture`
    #[test]
    #[ignore]
    fn cull_stats() {
        let dir = std::env::var("AUTOVLOG_CULL_DIR").unwrap();
        let tmp = std::env::temp_dir().join("autovlog_cull_stats");
        std::fs::create_dir_all(&tmp).unwrap();
        let mut found = vec![];
        for files in super::shots(std::path::Path::new(&dir)) {
            let f = super::analyze(&files, &tmp).unwrap();
            let m = crate::rapidraw::read(&files);
            println!("{} sharp {:.0} luma {:.2} con {:.3} dark {:.2} light {:.2} aes {:.2} person {:?}", files[0].file_name().unwrap().to_string_lossy(), f.q.sharpness, f.q.luma, f.q.contrast, f.q.clipped_dark, f.q.clipped_light, f.aesthetic.unwrap_or(0.0), m.map(|m| m.rating));
            found.push((files, f));
        }
        found.sort_by(|a, b| a.1.taken_at.cmp(&b.1.taken_at));
        for w in found.windows(2) {
            let (a, b) = (&w[0].1, &w[1].1);
            let h = (u64::from_str_radix(&a.q.dhash, 16).unwrap() ^ u64::from_str_radix(&b.q.dhash, 16).unwrap()).count_ones();
            let cos: f32 = a.emb.iter().zip(&b.emb).map(|(x, y)| x * y).sum();
            println!("pair {} {} gap {:?} hash {h} cos {cos:.3}", w[1].0[0].file_name().unwrap().to_string_lossy(), b.taken_at, super::time(&b.taken_at).zip(super::time(&a.taken_at)).map(|(x, y)| (x - y).num_seconds()));
        }
        let marks: Vec<_> = found.iter().map(|(f, _)| super::person(f)).collect();
        for p in super::score(&found, &marks, &Default::default(), &Default::default()) {
            println!("{} auto {} {:?} g{} best {} {}", std::path::Path::new(&p.key).file_name().unwrap().to_string_lossy(), p.auto, p.reasons, p.group, p.best, p.why);
        }
    }
}

#[cfg(test)]
mod real_export {
    use super::*;
    use crate::rapidraw::{self, Mark};

    /// Real photos copied to temp, the real RapidRAW CLI: `AUTOVLOG_CULL_DIR=<day> cargo test real_cull_export -- --ignored --nocapture`
    #[test]
    #[ignore]
    fn real_cull_export() {
        let src = std::env::var("AUTOVLOG_CULL_DIR").unwrap();
        let root = std::env::temp_dir().join("autovlog_real_cull");
        let _ = std::fs::remove_dir_all(&root);
        let day = root.join("cam/260101");
        std::fs::create_dir_all(&day).unwrap();
        std::fs::create_dir_all(root.join("export")).unwrap();
        let mut jpgs: Vec<PathBuf> = std::fs::read_dir(&src).unwrap().flatten().map(|e| e.path()).filter(|p| ext(p) == "jpg").collect();
        jpgs.sort();
        for p in jpgs.iter().take(8) { std::fs::copy(p, day.join(p.file_name().unwrap())).unwrap(); }
        let data = root.join("data");
        let folder = day.to_string_lossy().to_string();
        let d = Dirs::new(&data, &folder);
        let t = std::time::Instant::now();
        let s = scan(std::slice::from_ref(&folder), &data, |_, _| {}).unwrap();
        println!("scan {} photos in {:?}", s.photos.len(), t.elapsed());
        let t = std::time::Instant::now();
        scan(std::slice::from_ref(&folder), &data, |_, _| {}).unwrap();
        println!("cached scan in {:?}", t.elapsed());
        for p in &s.photos { println!("{} auto {} {:?} g{} best {} {}", Path::new(&p.key).file_name().unwrap().to_string_lossy(), p.auto, p.reasons, p.group, p.best, p.why); }
        // the person: 5 stars on two (one edited in "RapidRAW"), and every automatic 5 dropped to 3 so only these two count
        let files = |k: usize| s.photos[k].files.iter().map(PathBuf::from).collect::<Vec<_>>();
        for (k, p) in s.photos.iter().enumerate() {
            let m = if k < 2 { 5 } else if p.auto == 5 { 3 } else { 0 };
            if m > 0 { rapidraw::write(&files(k), Mark { rating: m, rejected: false }).unwrap(); }
        }
        let edited = PathBuf::from(&s.photos[1].files[0]);
        let side = rapidraw::rrdata(&edited);
        let mut v: serde_json::Value = serde_json::from_str(&std::fs::read_to_string(&side).unwrap()).unwrap();
        v["adjustments"] = serde_json::json!({ "exposure": 1.5 });
        std::fs::write(&side, v.to_string()).unwrap();
        let s = scan(std::slice::from_ref(&folder), &data, |_, _| {}).unwrap();
        assert_eq!(s.photos.iter().filter(|p| p.stars() == 5).count(), 2);
        let mut ledger = Ledger::load(&d.ledger);
        let t = std::time::Instant::now();
        let r = export(&s.photos, Path::new(&s.export), &mut ledger, &rapidraw::export, |_, _| {});
        println!("export {r:?} in {:?}", t.elapsed());
        assert_eq!((r.made, r.failed.len()), (2, 0));
        let out = |k: usize| Path::new(&s.export).join(format!("{}.jpg", Path::new(&s.photos[k].key).file_stem().unwrap().to_string_lossy()));
        assert_eq!(std::fs::read(out(0)).unwrap(), std::fs::read(&s.photos[0].files[0]).unwrap(), "unedited: the camera JPG as is");
        let luma = |p: &Path| analysis::quality(&analysis::decode(p).unwrap()).luma;
        println!("edited luma {:.3} -> {:.3}", luma(&edited), luma(&out(1)));
        assert!(luma(&out(1)) > luma(&edited) + 0.05, "RapidRAW applied the +1.5 EV edit");
        ledger.save(&d.ledger).unwrap();
        // unchanged: nothing redone; a star down: our file goes
        let r = export(&s.photos, Path::new(&s.export), &mut ledger, &rapidraw::export, |_, _| {});
        assert_eq!((r.made, r.same), (0, 2));
        rapidraw::write(&files(0), Mark { rating: 4, rejected: false }).unwrap();
        let s = scan(std::slice::from_ref(&folder), &data, |_, _| {}).unwrap();
        let r = export(&s.photos, Path::new(&s.export), &mut ledger, &rapidraw::export, |_, _| {});
        assert_eq!((r.made, r.same, r.removed), (0, 1, 1));
        assert!(!out(0).exists() && out(1).exists() && Path::new(&s.photos[0].files[0]).exists());
        // editor: the day now reads its photos from the export folder
        assert_eq!(crate::photos::export_dir(&day), Some(PathBuf::from(&s.export)));
        let _ = std::fs::remove_dir_all(&root);
    }
}
