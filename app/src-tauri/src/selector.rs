//! Candidate ranking and replacement choice (ported from the Dart HighlightSelector).
//! Rank = evidence score + 0.3 × Gemma scene score + 0.3 × CLIP aesthetic score + taste (at most ±0.15).
//! Taste comes from the approved CLIP model (prefs.rs) when there is one; otherwise from the small 4-signal
//! classifier below, which stays as the fallback. Taste never rescues a span whose evidence score is under the floor.
use crate::analysis::Candidate;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::Path;

const LIMIT: usize = 256;
pub const N: usize = 4;

pub fn features(c: &Candidate, desc: f64) -> [f64; N] {
    [c.audio, c.motion, c.score, desc]
}

#[derive(Serialize, Deserialize, Default)]
pub struct Prefs {
    history: Vec<(Vec<f64>, bool)>,
    weights: Option<Vec<f64>>,
    #[serde(default)]
    spans: Vec<String>,
}

impl Prefs {
    pub fn load(p: &Path) -> Self {
        std::fs::read_to_string(p).ok().and_then(|s| serde_json::from_str(&s).ok()).unwrap_or_default()
    }
    pub fn save(&self, p: &Path) -> Result<(), String> {
        if let Some(d) = p.parent() {
            std::fs::create_dir_all(d).map_err(|e| e.to_string())?;
        }
        let tmp = p.with_extension("json.tmp");
        std::fs::write(&tmp, serde_json::to_string(self).unwrap())
            .and_then(|_| std::fs::rename(&tmp, p)).map_err(|e| e.to_string())
    }
    /// Records one like/dislike and retrains (needs both labels, otherwise stays neutral).
    pub fn record(&mut self, span: String, f: [f64; N], liked: bool) {
        self.spans.resize(self.history.len(), String::new());
        if let Some(i) = self.spans.iter().position(|s| *s == span) {
            self.history.remove(i);
            self.spans.remove(i);
        }
        self.history.push((f.to_vec(), liked));
        self.spans.push(span);
        if self.history.len() > LIMIT {
            self.history.remove(0);
            self.spans.remove(0);
        }
        self.retrain();
    }
    fn retrain(&mut self) {
        if !(self.history.iter().any(|e| e.1) && self.history.iter().any(|e| !e.1)) {
            self.weights = None;
            return;
        }
        let mut w = vec![0.0; N];
        let n = self.history.len() as f64;
        for _ in 0..160 {
            let mut g = vec![0.0; N];
            for (x, liked) in &self.history {
                let m = dot(&w, x).clamp(-30.0, 30.0);
                let e = 1.0 / (1.0 + (-m).exp()) - if *liked { 1.0 } else { 0.0 };
                for i in 0..N {
                    g[i] += e * x[i] / n;
                }
            }
            for i in 0..N {
                w[i] -= 0.5 * (g[i] + 0.05 * w[i]);
            }
        }
        self.weights = Some(w);
    }
    /// -0.15..0.15 added to a candidate's score
    pub fn adjust(&self, f: [f64; N]) -> f64 {
        let Some(w) = &self.weights else { return 0.0 };
        let m = dot(w, &f).clamp(-30.0, 30.0);
        (2.0 / (1.0 + (-m).exp()) - 1.0).clamp(-1.0, 1.0) * 0.15
    }
}

fn dot(a: &[f64], b: &[f64]) -> f64 {
    a.iter().zip(b).map(|(x, y)| x * y).sum()
}

/// Evidence under this score is never pushed up by taste.
const FLOOR: f64 = 0.4;

/// Both taste sources for one ranking pass.
pub struct Taste {
    pub model: crate::prefs::Store,
    pub simple: Prefs,
}

impl Taste {
    pub fn load(dir: &Path) -> Self {
        Taste { model: crate::prefs::Store::load(&dir.join("taste.json")), simple: Prefs::load(&dir.join("prefs.json")) }
    }
}

/// The model's view of a candidate (see `prefs::features`).
pub fn model_features(c: &Candidate, taken_at: &str, emb: Option<&[f32]>) -> Vec<f64> {
    crate::prefs::features(&crate::prefs::Sig {
        quality: c.aesthetic, motion: c.motion, shake: c.shake, hour: crate::prefs::hour(taken_at),
        signals: &[("audio", c.audio), ("scene", c.desc)], embedding: emb,
    })
}

/// Candidate embeddings by span middle, in whole milliseconds (what `clip::embed` caches by).
pub type Embs = HashMap<u64, Vec<f32>>;

pub fn mid_key(c: &Candidate) -> u64 {
    (((c.start + c.end) / 2.0) * 1000.0).round().max(0.0) as u64
}

pub fn embeddings(cache: &Path, key: &str, proxy: &str, cands: &[Candidate]) -> Embs {
    let mids: Vec<f64> = cands.iter().map(|c| (c.start + c.end) / 2.0).collect();
    crate::clip::embed(cache, key, proxy, &mids).into_iter().zip(cands).filter_map(|(e, c)| Some((mid_key(c), e?.vec))).collect()
}

/// Taste nudge (-0.15..0.15) for one candidate.
pub fn taste(c: &Candidate, t: &Taste, taken_at: &str, embs: &Embs) -> f64 {
    let embedding = embs.get(&mid_key(c)).map(Vec::as_slice);
    let raw = if let Some(embedding) = embedding {
        t.model.score(&model_features(c, taken_at, Some(embedding))) * crate::prefs::MAX_ADJUST
    } else {
        t.simple.adjust(features(c, c.desc))
    };
    if c.score < FLOOR { raw.min(0.0) } else { raw }
}

pub fn rank(c: &Candidate, t: &Taste, taken_at: &str, embs: &Embs) -> f64 {
    c.score + 0.3 * c.desc + 0.3 * c.aesthetic + taste(c, t, taken_at, embs)
}

/// Best candidate by rank that does not overlap `taken` spans of the same source.
pub fn replacement(cands: &[Candidate], taken: &[(f64, f64)], t: &Taste, taken_at: &str, embs: &Embs) -> Option<Candidate> {
    cands
        .iter()
        .filter(|c| taken.iter().all(|x| c.start >= x.1 || c.end <= x.0))
        .max_by(|a, b| rank(a, t, taken_at, embs).total_cmp(&rank(b, t, taken_at, embs)).then(b.start.total_cmp(&a.start)))
        .cloned()
}

#[cfg(test)]
mod tests {
    use super::*;
    fn c(start: f64, score: f64, audio: f64) -> Candidate {
        Candidate { start, end: start + 4.0, score, audio, motion: 0.0, ..Default::default() }
    }
    fn taste_of(simple: Prefs) -> Taste {
        Taste { model: crate::prefs::Store::default(), simple }
    }

    #[test]
    fn replacement_skips_taken_and_fallback_preference_is_bounded() {
        let cs = [c(0.0, 0.9, 1.0), c(2.0, 0.8, 1.0), c(10.0, 0.5, 0.0)];
        let none = Embs::new();
        assert_eq!(replacement(&cs, &[(0.0, 4.0)], &taste_of(Prefs::default()), "", &none).unwrap().start, 10.0);
        // likes loud candidates, dislikes silent ones: preference flips a close call but stays within 0.15
        let mut p = Prefs::default();
        p.record("first".into(), features(&cs[0], 0.0), true);
        p.record("second".into(), features(&cs[2], 0.0), false);
        assert!(p.adjust(features(&cs[1], 0.0)) > 0.0 && p.adjust(features(&cs[2], 0.0)) < 0.0);
        assert!(p.adjust(features(&cs[1], 0.0)).abs() <= 0.15);
        assert!(Prefs::default().adjust(features(&cs[0], 0.0)) == 0.0);
        p.record("first".into(), features(&cs[1], 0.0), false);
        assert_eq!(p.history.len(), 2);
        assert_eq!(p.adjust(features(&cs[1], 0.0)), 0.0);
    }

    /// Without any model or answers the order is the old one; aesthetic breaks ties; taste cannot lift weak evidence.
    #[test]
    fn rank_without_taste_is_unchanged_and_taste_cannot_rescue_weak_evidence() {
        let t = taste_of(Prefs::default());
        let none = Embs::new();
        let a = c(0.0, 0.7, 0.0);
        assert_eq!(rank(&a, &t, "", &none), 0.7);
        let pretty = Candidate { aesthetic: 1.0, ..c(5.0, 0.7, 0.0) };
        assert!(rank(&pretty, &t, "", &none) > rank(&a, &t, "", &none));
        let mut p = Prefs::default();
        let (weak, good) = (c(0.0, 0.3, 1.0), c(8.0, 0.9, 0.0));
        p.record("first".into(), features(&weak, 0.0), true);
        p.record("second".into(), features(&good, 0.0), false);
        assert!(p.adjust(features(&weak, 0.0)) > 0.0, "the preference does like it");
        assert_eq!(taste(&weak, &taste_of(p), "", &none), 0.0, "but cannot raise evidence under the floor");
    }

    /// An approved model changes the order: it likes the span the evidence score ranks lower.
    #[test]
    fn approved_model_reorders_candidates() {
        let mut st = crate::prefs::Store::default();
        let (loud, quiet) = (c(0.0, 0.62, 1.0), c(10.0, 0.60, 0.0));
        let emb = |i: usize| { let mut v = vec![0f32; 768]; v[i] = 1.0; v };
        let (el, eq) = (emb(3), emb(4));
        let f = |c: &Candidate, e: &[f32]| model_features(c, "", Some(e));
        for folder in ["a", "b", "c"] {
            for n in 0..2 {
                st.record(&format!("C:/{folder}/v.mp4"), n as f64, n as f64 + 4.0, false, f(&loud, &el)).unwrap();
                st.record(&format!("C:/{folder}/v.mp4"), 20.0 + n as f64, 24.0 + n as f64, true, f(&quiet, &eq)).unwrap();
            }
        }
        let t0 = Taste { model: crate::prefs::Store::default(), simple: Prefs::default() };
        let embs: Embs = [(mid_key(&loud), el), (mid_key(&quiet), eq)].into();
        assert_eq!(replacement(&[loud.clone(), quiet.clone()], &[], &t0, "", &embs).unwrap().start, 0.0);
        st.evaluate();
        st.approve().unwrap();
        let t1 = Taste { model: st, simple: Prefs::default() };
        assert_eq!(replacement(&[loud, quiet], &[], &t1, "", &embs).unwrap().start, 10.0);
    }
}
