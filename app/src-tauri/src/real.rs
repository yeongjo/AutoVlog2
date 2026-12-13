//! Checks on the owner's real days (260725 and 260726 videos); `cargo test real_ -- --ignored --nocapture`.
//! Taste answers here are scripted by a rule (the owner's own taste is not available to a test), the rest is the real pipeline.
use crate::{analysis, answer_in, media, prefs, rank_in, render, selector, shake};
use std::path::{Path, PathBuf};

const DAYS: [&str; 2] = ["C:/Users/syj24/Pictures/cam/260725", "C:/Users/syj24/Pictures/cam/260726"];

/// A data folder for the test whose `cache` is the app's real cache (proxies of the 4K files take minutes to make).
fn data(tag: &str) -> PathBuf {
    let real = PathBuf::from(std::env::var("APPDATA").unwrap()).join("com.autovlog.app/cache");
    let d = std::env::temp_dir().join(format!("autovlog_real_{tag}"));
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(&d).unwrap();
    let st = std::process::Command::new("cmd").args(["/c", "mklink", "/J", d.join("cache").to_str().unwrap(), &real.to_string_lossy().replace('/', "\\")]).output().unwrap();
    assert!(st.status.success(), "junction: {}", String::from_utf8_lossy(&st.stdout));
    d
}

fn analyzed(dir: &Path) -> Vec<(media::Media, analysis::Analysis)> {
    DAYS.iter()
        .flat_map(|day| media::scan(day))
        .filter(|m| m.kind == "video")
        .map(|m| {
            let a = analysis::analyze(&m.path, m.duration, &dir.join("cache")).unwrap();
            (m, a)
        })
        .collect()
}

fn name(p: &str) -> &str {
    p.rsplit(['/', '\\']).next().unwrap()
}

/// Rule standing in for a taste: the busier half of each video's recommended spans is liked, the calmer half disliked.
fn answer_all(dir: &Path, vids: &[(media::Media, analysis::Analysis)], flip: impl Fn(&str) -> bool) -> prefs::Status {
    let mut st = None;
    for (m, a) in vids {
        let mut c = a.candidates.clone();
        c.sort_by(|x, y| y.motion.total_cmp(&x.motion));
        let n = c.len();
        for (i, k) in c.iter().enumerate() {
            let liked = i < n / 2;
            st = Some(answer_in(dir, &m.path, &m.taken_at, k.start, k.end, liked != flip(&m.path)).unwrap());
        }
    }
    st.unwrap()
}

#[test]
#[ignore = "needs the owner's 260725/260726 videos, their cached proxies and the CLIP model"]
fn real_taste_learns_approves_reorders_and_refuses_regressions() {
    let dir = data("taste");
    let vids = analyzed(&dir);
    assert!(vids.len() >= 5, "{} videos", vids.len());
    for (m, a) in &vids {
        eprintln!("{} gyro={} cands={} aesthetic={:?}", name(&m.path), a.gyro, a.candidates.len(), a.candidates.iter().map(|c| (c.aesthetic * 100.0).round() / 100.0).collect::<Vec<_>>());
    }
    assert!(vids.iter().any(|(_, a)| a.candidates.iter().any(|c| c.aesthetic > 0.0)), "CLIP aesthetic scores are off");
    let order = |dir: &Path| -> Vec<Vec<f64>> {
        vids.iter().map(|(m, a)| { let mut a = a.clone(); rank_in(dir, &m.path, &m.taken_at, &mut a); a.candidates.iter().map(|c| c.start).collect() }).collect()
    };
    let before = order(&dir);
    let st = answer_all(&dir, &vids, |_| false);
    eprintln!("answers: liked {} disliked {}", st.liked, st.disliked);
    assert_eq!(order(&dir), before, "answers alone must not change the ranking");
    let st = crate::taste_edit(&dir, |s| { s.evaluate(); Ok(()) }).unwrap();
    let e = st.evaluation.unwrap();
    eprintln!("evaluation: {:?} train {} holdout {} acc {:?}->{:?} loss {:?}->{:?}", e.verdict, e.training_count, e.holdout_count, e.baseline_accuracy, e.candidate_accuracy, e.baseline_loss, e.candidate_loss);
    assert_eq!(e.verdict, prefs::Verdict::Passed, "{}", e.message);
    let st = crate::taste_edit(&dir, |s| s.approve()).unwrap();
    assert_eq!(st.version, 1);
    let after = order(&dir);
    for ((m, _), (b, a)) in vids.iter().zip(before.iter().zip(&after)) {
        eprintln!("{}: before {:?}\n   after  {:?}", name(&m.path), b, a);
    }
    assert_ne!(before, after, "approved taste must change the recommendation order");
    // the taste likes busy spans: where the busiest span of each video sits in the order (informational; the model is small)
    let rank_of_busiest = |ord: &Vec<Vec<f64>>| -> f64 {
        vids.iter().zip(ord).map(|((_, a), o)| { let best = a.candidates.iter().max_by(|x, y| x.motion.total_cmp(&y.motion)).unwrap().start; o.iter().position(|s| *s == best).unwrap() as f64 }).sum()
    };
    eprintln!("sum of positions of each video's busiest span: before {} after {}", rank_of_busiest(&before), rank_of_busiest(&after));
    // rollback restores the old order, answers stay
    let st = crate::taste_edit(&dir, |s| if s.rollback() { Ok(()) } else { Err("x".into()) }).unwrap();
    assert_eq!((st.version, order(&dir)), (0, before.clone()));
    assert_eq!(st.liked + st.disliked, 30); // every recommended span of the five videos

    // a second profile whose 260726 answers contradict its 260725 answers must not be approvable
    let bad = data("taste_bad");
    answer_all(&bad, &vids, |p| p.contains("260726"));
    let st = crate::taste_edit(&bad, |s| { s.evaluate(); Ok(()) }).unwrap();
    let e = st.evaluation.unwrap();
    eprintln!("contradicting evaluation: {:?} acc {:?}->{:?} loss {:?}->{:?}", e.verdict, e.baseline_accuracy, e.candidate_accuracy, e.baseline_loss, e.candidate_loss);
    assert_ne!(e.verdict, prefs::Verdict::Passed);
    assert!(crate::taste_edit(&bad, |s| s.approve()).is_err());
}

#[test]
#[ignore = "needs the owner's 260725/260726 videos, their cached proxies, ffmpeg and Gyroflow"]
fn real_only_shaky_cuts_are_stabilized_and_gyro_clips_use_gyroflow() {
    let dir = data("shake");
    let vids = analyzed(&dir);
    let mut all = vec![];
    for (m, a) in &vids {
        let s: Vec<f64> = a.candidates.iter().map(|c| (c.shake * 1000.0).round() / 1000.0).collect();
        eprintln!("{} gyro={} per-second shake mean {:.3} max {:.3}; candidate shake {:?}", name(&m.path), a.gyro, a.shake.iter().sum::<f64>() / a.shake.len().max(1) as f64, a.shake.iter().cloned().fold(0.0, f64::max), s);
        all.extend(a.candidates.iter().map(|c| (m.path.clone(), a.gyro, c.clone())));
    }
    let shaky = all.iter().filter(|x| x.2.shake >= shake::THRESHOLD).count();
    eprintln!("{} of {} recommended spans are shaky (>= {})", shaky, all.len(), shake::THRESHOLD);
    assert!(shaky > 0 && shaky < all.len(), "real spans must fall on both sides of the threshold");
    // one shakiest and one steadiest span, preferring a gyro video for the shaky one
    let steady = all.iter().min_by(|a, b| a.2.shake.total_cmp(&b.2.shake)).unwrap();
    let shaky_gyro = all.iter().filter(|x| x.1).max_by(|a, b| a.2.shake.total_cmp(&b.2.shake)).unwrap();
    let shaky_plain = all.iter().filter(|x| !x.1).max_by(|a, b| a.2.shake.total_cmp(&b.2.shake));
    let mk = |x: &(String, bool, analysis::Candidate)| render::Cut { kind: "video".into(), path: x.0.clone(), start: x.2.start, dur: 3.0, subs: vec![], talk: vec![], stabilize: true, shake: x.2.shake, gyro: x.1, caption: None };
    let mut cuts = vec![mk(steady), mk(shaky_gyro)];
    if let Some(p) = shaky_plain { cuts.push(mk(p)); }
    for c in &cuts { eprintln!("cut {} @{} shake {:.3} gyro {}", name(&c.path), c.start, c.shake, c.gyro); }
    let want = cuts.iter().filter(|c| c.shake >= shake::THRESHOLD).count();
    let out = std::env::temp_dir().join("autovlog_real_shake_out.mp4");
    let r = render::render(&cuts, None, &out, &std::env::temp_dir().join("autovlog_real_shake_work"), |_, _, _| {}).unwrap();
    eprintln!("render: stabilized {} (gyroflow {}) duration {:.2} decode_ok {} -> {}", r.stabilized, r.gyroflow, r.duration, r.decode_ok, out.display());
    assert!(r.decode_ok);
    assert_eq!(r.stabilized, want, "only shaky cuts are stabilized");
    assert_eq!(r.gyroflow, cuts.iter().filter(|c| c.shake >= shake::THRESHOLD && c.gyro).count());
    let _ = selector::mid_key;
}

/// The real 260725 photos as contact sheets; open `%TEMP%/autovlog_real_sheet/e/photos_sheet_*.jpg` to check the labels.
#[test]
#[ignore]
fn real_photo_sheets() {
    let d = std::env::temp_dir().join("autovlog_real_sheet");
    let _ = std::fs::remove_dir_all(&d);
    let sources: Vec<crate::exchange::Source> = media::scan(DAYS[0]).into_iter().filter(|m| m.kind == "photo").map(|m| crate::exchange::Source {
        reference: Some(m.path.clone()), path: m.path, kind: m.kind.into(), taken_at: String::new(), duration: 0.0, speech: vec![], candidates: vec![],
    }).collect();
    let dir = PathBuf::from(crate::exchange::export(&d, "e", &sources, &[], &crate::exchange::Brief { target: 60.0, ..Default::default() }).unwrap());
    let sheets = (0..).take_while(|n| dir.join(format!("photos_sheet_{n}.jpg")).exists()).count();
    println!("{} photos -> {sheets} sheets in {}", sources.len(), dir.display());
    assert_eq!(sheets, sources.len().div_ceil(12));
}

/// A real portrait photo (Sony JPG stored 6000x4000 with EXIF Orientation 6; ffmpeg turns it upright) as two photo cuts
/// (zoom in, zoom out). `AUTOVLOG_PORTRAIT` picks another photo. Output stays in `%TEMP%/autovlog_real_portrait/o.mp4`.
#[test]
#[ignore]
fn real_portrait_photo() {
    let p = std::env::var("AUTOVLOG_PORTRAIT").unwrap_or("C:/Users/syj24/Pictures/cam/260706/DSC03063.JPG".into());
    let d = std::env::temp_dir().join("autovlog_real_portrait");
    let _ = std::fs::remove_dir_all(&d);
    let cut = render::Cut { kind: "photo".into(), path: p.clone(), start: 0.0, dur: 3.0, subs: vec![], talk: vec![], stabilize: false, shake: 0.0, gyro: false, caption: None };
    let out = d.join("o.mp4");
    let t = std::time::Instant::now();
    let r = render::render(&[cut.clone(), cut], None, &out, &d.join("work"), |_, _, _| {}).unwrap();
    println!("{p} -> {} ({:.2}s, decode ok {}, {:.1}s to render)", out.display(), r.duration, r.decode_ok, t.elapsed().as_secs_f64());
    assert!(r.decode_ok && r.decode_error.is_empty(), "{}", r.decode_error);
}

/// A real day (260517 by default, `AUTOVLOG_DAY`) as a subscription-AI exchange folder: photo sheets, one scene sheet per video,
/// subtitles in seconds. Open `%TEMP%/autovlog_real_ai/e/scenes_*.jpg` to check the labels. With `AUTOVLOG_REAL_AI=claude`
/// it also runs Claude (sonnet) once and prints the spans it picked with their reasons.
#[test]
#[ignore]
fn real_ai_exchange() {
    let day = std::env::var("AUTOVLOG_DAY").unwrap_or("C:/Users/syj24/Pictures/cam/260517".into());
    let d = data("ai");
    let cache = d.join("cache");
    let sources: Vec<crate::exchange::Source> = media::scan(&day).into_iter().map(|m| {
        let (reference, speech, candidates) = if m.kind == "video" {
            let a = analysis::analyze(&m.path, m.duration, &cache).unwrap();
            let speech = crate::speech::transcribe(&a.proxy, &analysis::cache_key(&m.path), &cache).unwrap_or_default();
            (Some(a.proxy.clone()), speech, a.candidates)
        } else { (Some(m.path.clone()), vec![], vec![]) };
        crate::exchange::Source { path: m.path, kind: m.kind.into(), taken_at: m.taken_at, duration: if m.kind == "video" { m.duration } else { 0.0 }, reference, speech, candidates }
    }).collect();
    let timeline: Vec<crate::exchange::Clip> = sources.iter().map(|s| {
        let (a, b) = if s.kind == "video" { crate::exchange::local_pick(s) } else { (0.0, 1.3) };
        crate::exchange::Clip { source_id: s.path.clone(), start: a, dur: b - a, subtitle: None, reason: None }
    }).collect();
    let brief = crate::exchange::Brief { target: 60.0, ..Default::default() };
    let root = d.join("ai");
    if std::env::var("AUTOVLOG_REAL_AI").as_deref() == Ok("claude") {
        let t = std::time::Instant::now();
        let clips = crate::ai::edit("claude", "sonnet", &root, &sources, &timeline, &brief, |s| if !s.is_empty() { println!("  .. {s}") }).unwrap();
        println!("claude sonnet: {} clips in {:.0}s", clips.len(), t.elapsed().as_secs_f64());
        for c in &clips { println!("{:<20} {:6.1}-{:6.1} ({:.1}s) {}", name(&c.source_id), c.start, c.start + c.dur, c.dur, c.reason.as_deref().unwrap_or("")); }
    } else {
        let dir = PathBuf::from(crate::exchange::export(&root, "e", &sources, &timeline, &brief).unwrap());
        println!("{} sources -> {}", sources.len(), dir.display());
    }
    println!("{}", std::fs::read_to_string(root.join("exchange.log")).unwrap());
}
