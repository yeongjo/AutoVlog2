use crate::{ff, render::Cut};
use std::path::{Path, PathBuf};

#[derive(serde::Serialize)]
pub struct Row {
    #[serde(flatten)]
    pub render: crate::renders::Render,
    pub thumb: Option<PathBuf>,
}

// Prefer sharp detail while discounting clipped highlights and shadows.
fn score(gray: &[u8]) -> u64 {
    let detail: u64 = gray
        .chunks_exact(160)
        .flat_map(|row| row.windows(2))
        .map(|pair| pair[0].abs_diff(pair[1]) as u64)
        .sum();
    detail * gray.iter().filter(|&&p| (16..240).contains(&p)).count() as u64
}

// Sample at most six cut centers, avoiding transitions and bounding work on long exports.
pub fn create(out: &Path, cuts: &[Cut]) {
    let jpg = out.with_extension("jpg");
    if jpg.exists() {
        return;
    }
    let video = out.to_string_lossy();
    let count = cuts.len().min(6);
    let best = (0..count)
        .filter_map(|i| {
            let k = (2 * i + 1) * cuts.len() / (2 * count);
            let time = (cuts[..k].iter().map(|c| c.dur).sum::<f64>()
                + (cuts[k].dur * 30.0 / 2.0).floor() / 30.0)
                .to_string();
            let args = [
                "-v",
                "error",
                "-ss",
                &time,
                "-i",
                &video,
                "-frames:v",
                "1",
                "-vf",
                "scale=160:90",
                "-pix_fmt",
                "gray",
                "-f",
                "rawvideo",
                "-",
            ];
            let frame = ff::cmd("ffmpeg", &args.map(String::from)).ok()?;
            (frame.status.success() && frame.stdout.len() == 160 * 90)
                .then(|| (score(&frame.stdout), time))
        })
        .max_by_key(|p| p.0);
    if let Some((_, time)) = best {
        let _ = ff::ffmpeg_timeout(
            &[
                "-n",
                "-v",
                "error",
                "-ss",
                &time,
                "-i",
                &video,
                "-frames:v",
                "1",
                "-vf",
                "scale=1280:720:flags=lanczos",
                "-q:v",
                "2",
                "-update",
                "1",
                &jpg.to_string_lossy(),
            ],
            20,
        );
    }
}

#[test]
fn favors_detail_over_black_and_flat_frames() {
    let sharp = score(&[65, 180].repeat(80));
    assert!(sharp > score(&[0; 160]) && sharp > score(&[128; 160]));
}
