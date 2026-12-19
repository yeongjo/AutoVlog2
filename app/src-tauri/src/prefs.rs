//! Taste model: explicit 👍/👎 on spans -> small regularized logistic classifier over 858 features
//! (bias, quality, motion, shake, time of day, signal hashes, and the 768-d CLIP embedding of the span's frame).
//! Ported from the Flutter app's HighlightPreferences + PreferenceModelVersions, with the same rules:
//! - answering the same file+range again replaces the earlier answer; at most 256 answers are kept;
//! - changing answers never changes the active model; only an approved evaluation does;
//! - evaluation holds out whole parent folders (a folder stands in for one shooting session) and approves only
//!   when balanced accuracy and log loss do not get worse than the active model and at least one improves;
//! - one previous model can be restored; reset clears answers, model, evaluation and previous model together.
//! Automatic picks, chip clicks, trims and deletes are never fed in; only `record` from an explicit answer.
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::Path;

pub const SIZE: usize = 858;
const LIMIT: usize = 256;
/// Largest nudge the taste model may give a candidate's rank score.
pub const MAX_ADJUST: f64 = 0.15;

#[derive(Serialize, Deserialize, Clone, PartialEq, Debug)]
pub struct Example {
    pub id: String,
    pub liked: bool,
    pub features: Vec<f64>,
}

#[derive(Serialize, Deserialize, Clone, PartialEq, Debug, Default)]
pub struct Model {
    pub version: u32,
    pub weights: Option<Vec<f64>>,
}

#[derive(Serialize, Deserialize, Clone, Copy, PartialEq, Debug)]
#[serde(rename_all = "snake_case")]
pub enum Verdict {
    Passed,
    Failed,
    Insufficient,
}

#[derive(Serialize, Deserialize, Clone, PartialEq, Debug)]
pub struct Evaluation {
    pub verdict: Verdict,
    pub message: String,
    pub training_groups: Vec<String>,
    pub holdout_groups: Vec<String>,
    pub training_count: usize,
    pub holdout_count: usize,
    pub baseline_accuracy: Option<f64>,
    pub candidate_accuracy: Option<f64>,
    pub baseline_loss: Option<f64>,
    pub candidate_loss: Option<f64>,
}

impl Evaluation {
    fn insufficient(reason: &str) -> Self {
        Evaluation {
            verdict: Verdict::Insufficient,
            message: format!("{reason} 폴더 2곳 이상, 학습·검증 양쪽에 좋아요와 싫어요가 모두 있어야 합니다."),
            training_groups: vec![], holdout_groups: vec![], training_count: 0, holdout_count: 0,
            baseline_accuracy: None, candidate_accuracy: None, baseline_loss: None, candidate_loss: None,
        }
    }
}

#[derive(Serialize, Deserialize, Default)]
pub struct Store {
    history: Vec<Example>,
    active: Model,
    previous: Option<Model>,
    /// last passing/failing evaluation and the digest of the answers+model it was made for
    pending: Option<(Evaluation, String)>,
}

/// What the screen shows.
#[derive(Serialize)]
pub struct Status {
    pub liked: usize,
    pub disliked: usize,
    pub version: u32,
    pub can_rollback: bool,
    pub evaluation: Option<Evaluation>,
}

fn dot(a: &[f64], b: &[f64]) -> f64 {
    a.iter().zip(b).map(|(x, y)| x * y).sum()
}

fn sigmoid(m: f64) -> f64 {
    1.0 / (1.0 + (-m.clamp(-30.0, 30.0)).exp())
}

/// 160 steps of L2-regularized gradient descent, exactly as the Dart version.
fn train(rows: &[Example]) -> Vec<f64> {
    let mut w = vec![0.0; SIZE];
    let n = rows.len() as f64;
    for _ in 0..160 {
        let mut g = vec![0.0; SIZE];
        for e in rows {
            let err = sigmoid(dot(&w, &e.features)) - if e.liked { 1.0 } else { 0.0 };
            for i in 0..SIZE {
                g[i] += err * e.features[i] / n;
            }
        }
        for i in 0..SIZE {
            w[i] -= 0.5 * (g[i] + 0.05 * w[i]);
        }
    }
    w
}

/// (balanced accuracy, log loss) of `weights` (None = neutral 0.5) on `rows`.
fn metrics(weights: Option<&[f64]>, rows: &[&Example]) -> (f64, f64) {
    let (mut pos, mut neg, mut tp, mut tn, mut loss) = (0.0, 0.0, 0.0, 0.0, 0.0);
    for e in rows {
        let p = sigmoid(weights.map_or(0.0, |w| dot(w, &e.features)));
        if e.liked {
            pos += 1.0;
            tp += (p >= 0.5) as u8 as f64;
            loss -= p.ln();
        } else {
            neg += 1.0;
            tn += (p < 0.5) as u8 as f64;
            loss -= (1.0 - p).ln();
        }
    }
    ((tp / pos + tn / neg) / 2.0, loss / rows.len() as f64)
}

/// A folder stands in for a shooting session.
fn group(id: &str) -> Option<String> {
    let v: serde_json::Value = serde_json::from_str(id).ok()?;
    let path = v[0].as_str()?.replace('\\', "/");
    let dir = path.rsplit_once('/').map_or("", |d| d.0);
    Some(if path.contains(':') || v[0].as_str()?.contains('\\') { dir.to_lowercase() } else { dir.to_string() })
}

pub fn span_id(path: &str, start: f64, end: f64) -> String {
    serde_json::json!([path.replace('\\', "/").to_lowercase(), (start * 1e6).round() as i64, (end * 1e6).round() as i64]).to_string()
}

impl Store {
    pub fn load(file: &Path) -> Self {
        std::fs::read_to_string(file).ok().and_then(|s| serde_json::from_str::<Store>(&s).ok()).filter(Store::valid).unwrap_or_default()
    }

    fn valid(&self) -> bool {
        let w = |m: &Model| m.weights.as_ref().map_or(m.version == 0, |w| m.version > 0 && w.len() == SIZE && w.iter().all(|x| x.is_finite()));
        self.history.len() <= LIMIT
            && self.history.iter().all(|e| e.features.len() == SIZE && e.features.iter().all(|x| x.is_finite()) && group(&e.id).is_some())
            && w(&self.active)
            && self.previous.as_ref().map_or(true, w)
    }

    /// Temp file + rename, so a crash never leaves a half-written model.
    pub fn save(&self, file: &Path) -> Result<(), String> {
        let tmp = file.with_extension("json.tmp");
        if let Some(d) = file.parent() {
            std::fs::create_dir_all(d).map_err(|e| e.to_string())?;
        }
        std::fs::write(&tmp, serde_json::to_string(self).unwrap()).and_then(|_| std::fs::rename(&tmp, file)).map_err(|e| e.to_string())
    }

    fn digest(&self) -> String {
        use std::hash::{Hash, Hasher};
        let mut h = std::collections::hash_map::DefaultHasher::new();
        serde_json::to_string(&(&self.history, &self.active)).unwrap().hash(&mut h);
        format!("{:016x}", h.finish())
    }

    pub fn status(&self) -> Status {
        let liked = self.history.iter().filter(|e| e.liked).count();
        Status {
            liked,
            disliked: self.history.len() - liked,
            version: self.active.version,
            can_rollback: self.previous.is_some(),
            evaluation: self.pending.as_ref().filter(|p| p.1 == self.digest()).map(|p| p.0.clone()),
        }
    }

    pub fn can_train(&self) -> bool {
        self.history.iter().any(|e| e.liked) && self.history.iter().any(|e| !e.liked)
    }

    pub fn answered(&self, path: &str, start: f64, end: f64) -> bool {
        let id = span_id(path, start, end);
        self.history.iter().any(|e| e.id == id)
    }

    /// Replaces an earlier answer for the same range and drops any pending evaluation.
    pub fn record(&mut self, path: &str, start: f64, end: f64, liked: bool, features: Vec<f64>) -> Result<(), String> {
        if path.is_empty() || path.len() > 4096 || !(start >= 0.0) || !(end >= start) || features.len() != SIZE || features.iter().any(|x| !x.is_finite()) {
            return Err("잘못된 취향 응답".into());
        }
        let id = span_id(path, start, end);
        self.history.retain(|e| e.id != id);
        self.history.push(Example { id, liked, features });
        if self.history.len() > LIMIT {
            self.history.remove(0);
        }
        self.pending = None;
        Ok(())
    }

    /// -1..1; 0 until a model has been approved.
    pub fn score(&self, features: &[f64]) -> f64 {
        self.active.weights.as_ref().map_or(0.0, |w| 2.0 * sigmoid(dot(w, features)) - 1.0)
    }

    /// Trains on the training folders only and compares with the active model on the held-out folders. Changes nothing but `pending`.
    pub fn evaluate(&mut self) -> Evaluation {
        let r = self.evaluate_inner();
        self.pending = Some((r.clone(), self.digest()));
        r
    }

    fn evaluate_inner(&self) -> Evaluation {
        let mut groups: BTreeMap<String, Vec<&Example>> = BTreeMap::new();
        for e in &self.history {
            match group(&e.id) {
                Some(g) => groups.entry(g).or_default().push(e),
                None => return Evaluation::insufficient("응답 경로가 잘못됐습니다."),
            }
        }
        if groups.len() < 2 {
            return Evaluation::insufficient(&format!("폴더 {}곳뿐입니다.", groups.len()));
        }
        let names: Vec<&String> = groups.keys().collect();
        let (pos, neg) = (self.history.iter().filter(|e| e.liked).count(), self.history.iter().filter(|e| !e.liked).count());
        let valid = |sel: &[&String]| {
            let y = sel.iter().flat_map(|n| &groups[*n]).filter(|e| e.liked).count();
            let n = sel.iter().flat_map(|n| &groups[*n]).filter(|e| !e.liked).count();
            y > 0 && n > 0 && y < pos && n < neg
        };
        // deterministic search that never looks at metrics: one folder, then a pair of folders
        let mut holdout: Option<Vec<&String>> = None;
        'find: for i in 0..names.len() {
            if valid(&[names[i]]) {
                holdout = Some(vec![names[i]]);
                break;
            }
            for j in i + 1..names.len() {
                if valid(&[names[i], names[j]]) {
                    holdout = Some(vec![names[i], names[j]]);
                    break 'find;
                }
            }
        }
        let Some(holdout) = holdout else { return Evaluation::insufficient("폴더를 나눠도 양쪽에 두 종류가 없습니다.") };
        let split = |keep: bool| -> Vec<&Example> { names.iter().filter(|n| holdout.contains(n) == keep).flat_map(|n| groups[*n].clone()).collect() };
        let (hold, training) = (split(true), split(false));
        let owned: Vec<Example> = training.iter().map(|e| (*e).clone()).collect();
        let weights = train(&owned);
        let base = metrics(self.active.weights.as_deref(), &hold);
        let cand = metrics(Some(&weights), &hold);
        const EPS: f64 = 1e-10;
        let passed = cand.0 + EPS >= base.0 && cand.1 <= base.1 + EPS && (cand.0 > base.0 + EPS || cand.1 < base.1 - EPS);
        Evaluation {
            verdict: if passed { Verdict::Passed } else { Verdict::Failed },
            message: if passed { "검증 통과: 승인하면 적용됩니다." } else { "검증 실패: 이전보다 나빠 승인할 수 없습니다." }.into(),
            training_groups: names.iter().filter(|n| !holdout.contains(n)).map(|n| n.to_string()).collect(),
            holdout_groups: holdout.iter().map(|n| n.to_string()).collect(),
            training_count: training.len(),
            holdout_count: hold.len(),
            baseline_accuracy: Some(base.0), candidate_accuracy: Some(cand.0), baseline_loss: Some(base.1), candidate_loss: Some(cand.1),
        }
    }

    /// Activates a model trained on all answers, only if the pending evaluation passed for exactly these answers.
    pub fn approve(&mut self) -> Result<(), String> {
        let ok = self.pending.as_ref().is_some_and(|(e, d)| e.verdict == Verdict::Passed && *d == self.digest());
        if !ok {
            self.pending = None;
            return Err("통과한 검증이 필요합니다. 응답이 바뀌었으면 다시 평가하세요.".into());
        }
        let weights = train(&self.history);
        let next = Model { version: self.active.version + 1, weights: Some(weights) };
        self.previous = Some(std::mem::replace(&mut self.active, next));
        self.pending = None;
        Ok(())
    }

    /// Back to the model before the last approval; answers stay.
    pub fn rollback(&mut self) -> bool {
        match self.previous.take() {
            Some(m) => {
                self.active = m;
                self.pending = None;
                true
            }
            None => false,
        }
    }

    pub fn reset(&mut self) {
        *self = Store::default();
    }
}

fn bucket(s: &str, n: usize) -> usize {
    s.encode_utf16().fold(0u32, |h, u| h.wrapping_mul(31).wrapping_add(u as u32) & 0x7fff_ffff) as usize % n
}

/// What one span looks like to the model. `quality` is the CLIP aesthetic score 0..1.
pub struct Sig<'a> {
    pub quality: f64,
    pub motion: f64,
    pub shake: f64,
    /// local hour of capture, if known
    pub hour: Option<u32>,
    /// named 0..1 signals (e.g. "audio", "scene"), hashed into 32 slots
    pub signals: &'a [(&'a str, f64)],
    pub embedding: Option<&'a [f32]>,
}

pub fn features(s: &Sig) -> Vec<f64> {
    let unit = |v: f64| if v.is_finite() { v.clamp(0.0, 1.0) } else { 0.0 };
    let mut x = vec![0.0; SIZE];
    x[0] = 1.0;
    x[1] = unit(s.quality);
    x[2] = unit(s.motion);
    x[3] = unit(s.shake);
    // x[4] (people) and x[10..58] (keyword hashes) are kept free: no person/keyword detector feeds them yet
    x[5 + match s.hour { Some(5..=11) => 0, Some(12..=17) => 1, Some(18..=21) => 2, Some(_) => 3, None => 4 }] = 1.0;
    let mut sig: Vec<&(&str, f64)> = s.signals.iter().filter(|(k, _)| !k.is_empty() && k.len() <= 64).collect();
    sig.sort_by(|a, b| a.0.cmp(b.0));
    for (k, v) in sig.into_iter().take(32) {
        let i = 58 + bucket(k, 32);
        x[i] = x[i].max(unit(*v));
    }
    if let Some(e) = s.embedding.filter(|e| e.len() == 768) {
        for (i, v) in e.iter().enumerate() {
            if v.is_finite() {
                x[90 + i] = (*v as f64).clamp(-1.0, 1.0);
            }
        }
    }
    x
}

/// Local hour from "2026-07-25T16:14:05".
pub fn hour(taken_at: &str) -> Option<u32> {
    taken_at.get(11..13)?.parse().ok().filter(|h| *h < 24)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Two kinds of spans: busy (liked in the tests) and still. `bit` gives a few distinct variants.
    fn busy(bit: usize) -> Vec<f64> {
        let mut e = vec![0.0; 768];
        e[bit] = 1.0;
        features(&Sig { quality: 0.5, motion: 0.9, shake: 0.0, hour: Some(10), signals: &[("audio", 0.8)], embedding: Some(&e.iter().map(|v| *v as f32).collect::<Vec<_>>()) })
    }
    fn still(bit: usize) -> Vec<f64> {
        let mut e = vec![0.0; 768];
        e[100 + bit] = 1.0;
        features(&Sig { quality: 0.5, motion: 0.05, shake: 0.0, hour: Some(10), signals: &[("audio", 0.1)], embedding: Some(&e.iter().map(|v| *v as f32).collect::<Vec<_>>()) })
    }
    fn put(s: &mut Store, folder: &str, n: usize, liked: bool) {
        s.record(&format!("C:\\cam\\{folder}\\v.mp4"), n as f64, n as f64 + 4.0, liked, if liked { busy(n) } else { still(n) }).unwrap();
    }
    /// Answers in three folders: the same taste everywhere.
    fn learned() -> Store {
        let mut s = Store::default();
        for f in ["a", "b", "c"] {
            for n in 0..3 {
                put(&mut s, f, n, true);
                put(&mut s, f, n + 10, false);
            }
        }
        s
    }
    fn json(s: &Store) -> String {
        serde_json::to_string(s).unwrap()
    }

    #[test]
    fn only_explicit_opposite_labels_permit_training_and_nothing_is_active_before_approval() {
        let mut s = Store::default();
        assert_eq!((s.can_train(), s.score(&busy(0))), (false, 0.0));
        put(&mut s, "a", 0, true);
        put(&mut s, "b", 0, true);
        assert!(!s.can_train() && s.evaluate().verdict == Verdict::Insufficient);
        assert!(s.approve().is_err());
        let mut s = learned();
        assert!(s.can_train());
        assert_eq!((s.score(&busy(0)), s.status().version), (0.0, 0), "answers alone do not change the model");
    }

    #[test]
    fn same_range_replaces_the_earlier_answer_other_ranges_stay() {
        let mut s = Store::default();
        s.record("a.mp4", 1.0, 3.0, true, busy(0)).unwrap();
        assert!(s.answered("a.mp4", 1., 3.) && !s.answered("a.mp4", 1., 4.));
        s.record("a.mp4", 1.0, 3.0, false, busy(0)).unwrap();
        assert_eq!((s.status().liked, s.status().disliked), (0, 1));
        s.record("a.mp4", 1.000001, 3.0, true, busy(0)).unwrap();
        s.record("b.mp4", 1.0, 3.0, true, busy(0)).unwrap();
        assert_eq!(s.history.len(), 3);
        assert!(s.record("a.mp4", -1.0, 3.0, true, busy(0)).is_err() && s.record("a.mp4", 3.0, 1.0, true, busy(0)).is_err());
        assert!(s.record("", 0.0, 1.0, true, busy(0)).is_err() && s.record("a", 0.0, 1.0, true, vec![0.0; 5]).is_err());
    }

    #[test]
    fn keeps_only_the_newest_256_answers() {
        let mut s = Store::default();
        for i in 0..300 {
            s.record("a.mp4", i as f64, i as f64 + 1.0, i % 2 == 0, busy(0)).unwrap();
        }
        assert_eq!(s.history.len(), 256);
        assert!(s.history[0].id.contains("44000000"), "oldest 44 dropped: {}", s.history[0].id);
    }

    #[test]
    fn a_passing_evaluation_holds_out_whole_folders_and_approval_changes_ranking() {
        let mut s = learned();
        let before = serde_json::to_string(&(&s.history, &s.active)).unwrap();
        let e = s.evaluate();
        assert_eq!(e.verdict, Verdict::Passed, "{e:?}");
        assert_eq!((e.baseline_accuracy, e.candidate_accuracy), (Some(0.5), Some(1.0)));
        assert!(e.candidate_loss.unwrap() < e.baseline_loss.unwrap());
        assert_eq!((e.holdout_groups.len(), e.training_groups.len(), e.training_count + e.holdout_count), (1, 2, 18));
        assert!(e.holdout_groups.iter().all(|g| !e.training_groups.contains(g)));
        assert_eq!(before, serde_json::to_string(&(&s.history, &s.active)).unwrap()); // evaluation alone leaves answers and model untouched
        assert_eq!((s.history.len(), s.status().version, s.score(&busy(1))), (18, 0, 0.0));
        s.approve().unwrap();
        assert_eq!(s.status().version, 1);
        assert!(s.score(&busy(5)) > 0.2 && s.score(&still(5)) < -0.2, "{} {}", s.score(&busy(5)), s.score(&still(5)));
        assert!(s.status().can_rollback && s.status().evaluation.is_none());
    }

    #[test]
    fn contradicting_answers_fail_the_evaluation_and_cannot_be_approved() {
        let mut s = learned();
        s.evaluate();
        s.approve().unwrap(); // active model now likes busy spans
        // a new folder whose answers contradict that model: busy disliked, still liked
        for n in 0..4 {
            put(&mut s, "z", n, false);
            s.record("C:\\cam\\z\\v.mp4", 50.0 + n as f64, 54.0 + n as f64, true, still(n)).unwrap();
            s.record("C:\\cam\\z\\v.mp4", 80.0 + n as f64, 84.0 + n as f64, false, busy(n)).unwrap();
        }
        let e = s.evaluate();
        assert_ne!(e.verdict, Verdict::Passed, "{e:?}");
        assert!(s.approve().is_err());
        assert_eq!(s.status().version, 1, "the active model is unchanged");
    }

    #[test]
    fn stale_answers_block_approval_and_rollback_keeps_answers() {
        let mut s = learned();
        s.evaluate();
        s.record("C:\\cam\\a\\v.mp4", 99.0, 103.0, true, busy(9)).unwrap();
        assert!(s.status().evaluation.is_none() && s.approve().is_err());
        s.evaluate();
        s.approve().unwrap();
        let n = s.history.len();
        assert!(s.rollback() && !s.rollback());
        assert_eq!((s.status().version, s.history.len(), s.score(&busy(1))), (0, n, 0.0));
    }

    #[test]
    fn one_folder_or_a_missing_label_is_insufficient() {
        let mut s = Store::default();
        for n in 0..3 {
            put(&mut s, "a", n, true);
            put(&mut s, "a", n + 10, false);
        }
        let e = s.evaluate();
        assert_eq!(e.verdict, Verdict::Insufficient);
        assert!(e.message.contains("폴더"));
        let mut t = Store::default();
        for f in ["a", "b"] {
            put(&mut t, f, 0, true);
        }
        assert_eq!(t.evaluate().verdict, Verdict::Insufficient);
    }

    #[test]
    fn pending_evaluation_and_model_survive_restart_and_reset_clears_everything() {
        let file = std::env::temp_dir().join("autovlog_prefs_test/p.json");
        let mut s = learned();
        s.evaluate();
        s.save(&file).unwrap();
        let mut back = Store::load(&file);
        assert_eq!(json(&back), json(&s));
        assert!(back.status().evaluation.is_some());
        back.approve().unwrap();
        back.save(&file).unwrap();
        let mut again = Store::load(&file);
        assert_eq!((again.status().version, again.status().can_rollback), (1, true));
        again.reset();
        again.save(&file).unwrap();
        let empty = Store::load(&file);
        assert_eq!((empty.history.len(), empty.status().version, empty.status().can_rollback), (0, 0, false));
        // garbage never erases or breaks anything: it just loads as an empty model
        std::fs::write(&file, "{ nope").unwrap();
        assert_eq!(Store::load(&file).history.len(), 0);
    }

    #[test]
    fn features_layout_matches_the_dart_model() {
        let e: Vec<f32> = (0..768).map(|i| i as f32 / 768.0).collect();
        let x = features(&Sig { quality: 0.4, motion: 2.0, shake: f64::NAN, hour: Some(19), signals: &[("audio", 0.7), ("score", 0.1)], embedding: Some(&e) });
        assert_eq!((x.len(), x[0], x[1], x[2], x[3], x[5 + 2]), (858, 1.0, 0.4, 1.0, 0.0, 1.0));
        assert!((x[90 + 767] - 767.0 / 768.0).abs() < 1e-6);
        assert_eq!(x[58..90].iter().filter(|v| **v > 0.0).count(), 2); // "audio" and "score" both land in a slot
        assert_eq!(hour("2026-07-25T16:14:05"), Some(16));
    }
}
