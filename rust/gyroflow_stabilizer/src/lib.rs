use std::ffi::CStr;
use std::os::raw::{c_char, c_int};
use std::path::Path;
use std::sync::Arc;

use gyroflow_core::{
    StabilizationManager,
    gpu::{Buffers, BufferDescription, BufferSource},
    stabilization::RGBA8,
    synchronization::PoseEstimator,
    gyro_source::{TimeIMU, FileMetadata},
};

pub type ProgressFn = extern "C" fn(progress: f64) -> c_int;

/// Stabilize a PNG frame sequence using gyroflow_core optical flow.
///
/// Dart calls:
///   1. ffmpeg: extract video → `frames_dir`/%06d.png  (format=rgba)
///   2. stabilize_frames()  → writes stabilized PNGs to `output_dir`
///   3. ffmpeg: encode output PNGs + original audio → video
///
/// Returns 0 on success.
#[no_mangle]
pub extern "C" fn stabilize_frames(
    frames_dir: *const c_char,
    output_dir: *const c_char,
    width: c_int,
    height: c_int,
    fps: f64,
    smoothness: f64,
    progress: Option<ProgressFn>,
) -> c_int {
    std::panic::catch_unwind(|| {
        let frames_dir = unsafe { CStr::from_ptr(frames_dir) }.to_str().unwrap_or("");
        let output_dir = unsafe { CStr::from_ptr(output_dir) }.to_str().unwrap_or("");
        match run(frames_dir, output_dir, width as u32, height as u32, fps, smoothness, progress) {
            Ok(()) => 0,
            Err(e) => { eprintln!("gyroflow_stabilizer: {e}"); 1 }
        }
    }).unwrap_or(2)
}

#[no_mangle]
pub extern "C" fn stabilizer_version() -> *const c_char {
    b"gyroflow_stabilizer 0.1.0\0".as_ptr() as *const c_char
}

fn run(
    frames_dir: &str,
    output_dir: &str,
    width: u32,
    height: u32,
    fps: f64,
    smoothness: f64,
    progress: Option<ProgressFn>,
) -> Result<(), Box<dyn std::error::Error>> {
    use std::fs;

    // Collect sorted PNG frames
    let mut paths: Vec<_> = fs::read_dir(frames_dir)?
        .filter_map(|e| e.ok())
        .map(|e| e.path())
        .filter(|p| p.extension().map_or(false, |e| e == "png"))
        .collect();
    paths.sort();

    let frame_count = paths.len();
    if frame_count == 0 { return Err("No PNG frames".into()); }

    fs::create_dir_all(output_dir)?;

    let duration_ms = frame_count as f64 / fps * 1000.0;
    let stride = width as usize * 4; // RGBA8

    // ── StabilizationManager setup ────────────────────────────────────────────
    let mgr = StabilizationManager::default();

    // Set video dimensions and basic metadata
    // init_from_video_data(duration_ms, fps, frame_count, (width, height))
    mgr.init_from_video_data(duration_ms, fps, frame_count, (width as usize, height as usize));
    mgr.set_size(width as usize, height as usize);
    mgr.set_output_size(width as usize, height as usize);

    // Optical flow method: 0 = Akaze (pure Rust, no OpenCV required)
    mgr.set_of_method(0);
    // Pose estimation method: 1 = Almeida (pure Rust). Default 0 = FindEssentialMat requires OpenCV.
    mgr.pose_estimator.pose_method.store(1, std::sync::atomic::Ordering::SeqCst);

    // Smoothing — index 0 = Gaussian. set_smoothing_param invalidates automatically.
    mgr.smoothing.write().set_current(0);
    mgr.set_smoothing_param("smoothness", smoothness * 0.5);

    // Adaptive zoom crops stabilization black borders
    let zoom = (smoothness * 0.15 + 0.05).min(0.2); // 5%–20% crop
    mgr.set_adaptive_zoom(zoom);

    // ── Pass 1: optical flow feature detection (grayscale) ───────────────────
    let of_method = mgr.params.read().of_method;
    for (i, path) in paths.iter().enumerate() {
        let rgba = image::open(path)?.into_rgba8();
        // Convert RGBA → grayscale for feature detector
        // gyroflow-core slices the buffer to stride*height internally, then reads past that end.
        // Pad by 64 bytes so any such overread is safe regardless of alignment.
        let mut raw = rgba.into_raw();
        raw.extend_from_slice(&[0u8; 64]);
        let gray = PoseEstimator::rgba_to_gray(width, height, width, &raw);
        let mut gray_raw = gray.into_raw();
        gray_raw.extend_from_slice(&[0u8; 64]);
        let gray_padded = image::ImageBuffer::<image::Luma<u8>, Vec<u8>>::from_raw(width, height, gray_raw)
            .ok_or("Failed to reconstruct gray buffer")?;
        let gray_arc = Arc::new(gray_padded);
        let timestamp_us = frame_to_us(i, fps);

        mgr.pose_estimator.detect_features(i, timestamp_us, gray_arc, width, height, of_method);

        if let Some(cb) = progress {
            if cb(i as f64 / (frame_count * 2) as f64) == 0 {
                return Err("Cancelled".into());
            }
        }
    }

    // Compute inter-frame rotations from detected features
    {
        let compute_params = gyroflow_core::stabilization::ComputeParams::from_manager(&mgr);
        mgr.pose_estimator.process_detected_frames(fps, fps, &compute_params);
    }

    // Convert optical flow rotations → estimated_gyro (TimeIMU data)
    mgr.pose_estimator.recalculate_gyro_data(fps, true);

    // Load optical-flow-derived gyro data into GyroSource via FileMetadata
    {
        let estimated = mgr.pose_estimator.estimated_gyro.read().clone();
        let imu_data: Vec<TimeIMU> = estimated.into_values().collect();
        if imu_data.is_empty() {
            return Err("Optical flow produced no motion data — video may be too short or featureless".into());
        }
        let mut telemetry = FileMetadata::default();
        telemetry.raw_imu = imu_data;
        mgr.gyro.write().load_from_telemetry(telemetry);
    }

    // Compute smoothed stabilization transforms
    mgr.recompute_blocking();

    // ── Pass 2: apply stabilization to each frame ────────────────────────────
    for (i, path) in paths.iter().enumerate() {
        let rgba = image::open(path)?.into_rgba8();
        let mut input = rgba.into_raw();
        input.extend_from_slice(&[0u8; 64]);
        let mut output = vec![0u8; stride * height as usize + 64];
        let timestamp_us = frame_to_us(i, fps);

        let mut buffers = Buffers {
            input: BufferDescription {
                size: (width as usize, height as usize, stride),
                rect: None,
                rotation: None,
                data: BufferSource::Cpu { buffer: &mut input },
                texture_copy: false,
            },
            output: BufferDescription {
                size: (width as usize, height as usize, stride),
                rect: None,
                rotation: None,
                data: BufferSource::Cpu { buffer: &mut output },
                texture_copy: false,
            },
        };

        mgr.process_pixels::<RGBA8>(timestamp_us, Some(i), &mut buffers)?;

        let stem = path.file_stem().unwrap_or_default().to_string_lossy();
        let out = Path::new(output_dir).join(format!("{stem}.png"));
        image::save_buffer(out, &output, width, height, image::ColorType::Rgba8)?;

        if let Some(cb) = progress {
            if cb(0.5 + i as f64 / (frame_count * 2) as f64) == 0 {
                return Err("Cancelled".into());
            }
        }
    }

    Ok(())
}

#[inline]
fn frame_to_us(frame: usize, fps: f64) -> i64 {
    (frame as f64 / fps * 1_000_000.0).round() as i64
}
