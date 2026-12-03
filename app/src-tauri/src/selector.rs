//! Replacement highlight choice and a small learned preference (ported from the Dart
//! HighlightSelector / HighlightPreferences). Preference only nudges a candidate by at most ±0.15
//! and never changes the underlying evidence score. Features are the local signals only: the Dart
//! version also used CLIP embeddings (858 dims), which this app does not compute yet.
use crate::analysis::Candidate;
use serde::{Deserialize, Serialize};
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
}

impl Prefs {
    pub fn load(p: &Path) -> Self {
        std::fs::read_to_string(p).ok().and_then(|s| serde_json::from_str(&s).ok()).unwrap_or_default()
    }
    pub fn save(&self, p: &Path) {
        if let Some(d) = p.parent() {
            let _ = std::fs::create_dir_all(d);
        }
        let _ = std::fs::write(p, serde_json::to_string(self).unwrap());
    }
    /// Records one like/dislike and retrains (needs both labels, otherwise stays neutral).
    pub fn record(&mut self, f: [f64; N], liked: bool) {
        self.history.retain(|(x, _)| x[..] != f[..]);
        self.history.push((f.to_vec(), liked));
        if self.history.len() > LIMIT {
            self.history.remove(0);
        }
        self.retrain();
    }
    fn retrain(&mut self) {
        if !(self.history.iter().any(|e| e.1) && self.history.iter().any(|e| !e.1)) {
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

/// Best candidate (score + preference) that does not overlap `taken` spans of the same source.
pub fn replacement(cands: &[Candidate], taken: &[(f64, f64)], prefs: &Prefs, desc: &dyn Fn(&Candidate) -> f64) -> Option<Candidate> {
    cands
        .iter()
        .filter(|c| taken.iter().all(|t| c.start >= t.1 || c.end <= t.0))
        .max_by(|a, b| {
            let s = |c: &Candidate| c.score + prefs.adjust(features(c, desc(c)));
            s(a).total_cmp(&s(b)).then(b.start.total_cmp(&a.start))
        })
        .cloned()
}

#[cfg(test)]
mod tests {
    use super::*;
    fn c(start: f64, score: f64, audio: f64) -> Candidate {
        Candidate { start, end: start + 4.0, score, audio, motion: 0.0, ..Default::default() }
    }

    #[test]
    fn replacement_skips_taken_and_preference_is_bounded() {
        let cs = [c(0.0, 0.9, 1.0), c(2.0, 0.8, 1.0), c(10.0, 0.5, 0.0)];
        assert_eq!(replacement(&cs, &[(0.0, 4.0)], &Prefs::default(), &|_| 0.0).unwrap().start, 10.0);
        // likes loud candidates, dislikes silent ones: preference flips a close call but stays within 0.15
        let mut p = Prefs::default();
        p.record(features(&cs[0], 0.0), true);
        p.record(features(&cs[2], 0.0), false);
        assert!(p.adjust(features(&cs[1], 0.0)) > 0.0 && p.adjust(features(&cs[2], 0.0)) < 0.0);
        assert!(p.adjust(features(&cs[1], 0.0)).abs() <= 0.15);
        assert!(Prefs::default().adjust(features(&cs[0], 0.0)) == 0.0);
    }
}
