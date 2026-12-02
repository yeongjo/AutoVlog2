#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
mod analysis;
mod beat;
mod exchange;
mod ff;
mod gemma;
mod media;
mod mix;
mod photos;
mod render;
mod selector;
mod session;
mod speech;

use std::path::PathBuf;
use tauri::{Emitter, Manager};

fn data_dir(app: &tauri::AppHandle) -> Result<PathBuf, String> {
    app.path().app_data_dir().map_err(|e| e.to_string())
}

#[tauri::command]
async fn scan(app: tauri::AppHandle, photos: String, videos: String) -> Result<Vec<media::Media>, String> {
    // the webview may only load files from folders the user chose
    let export = photos::export_dir(std::path::Path::new(&photos)).map(|d| d.to_string_lossy().into_owned()).unwrap_or_default();
    for d in [&photos, &videos, &export] {
        if !d.is_empty() {
            app.asset_protocol_scope().allow_directory(d, true).map_err(|e| e.to_string())?;
        }
    }
    app.asset_protocol_scope().allow_directory(data_dir(&app)?.join("cache"), true).map_err(|e| e.to_string())?;
    tauri::async_runtime::spawn_blocking(move || {
        // an export folder for the day wins; otherwise keep the best photo of each duplicate group
        let export = photos::export_dir(std::path::Path::new(&photos));
        let mut list = media::scan(export.as_ref().map(|d| d.to_string_lossy().into_owned()).as_deref().unwrap_or(&photos), &videos);
        if export.is_none() && !photos.is_empty() {
            let paths: Vec<String> = list.iter().filter(|m| m.kind == "photo").map(|m| m.path.clone()).collect();
            let keep: std::collections::HashSet<String> = photos::select(&photos, &paths).into_iter().filter(|p| p.pick).map(|p| p.path).collect();
            list.retain(|m| m.kind != "photo" || keep.contains(&m.path));
        }
        list
    }).await.map_err(|e| e.to_string())
}

#[tauri::command]
async fn analyze(app: tauri::AppHandle, path: String, duration: f64) -> Result<analysis::Analysis, String> {
    let cache = data_dir(&app)?.join("cache");
    let key = path.clone();
    let prefs = selector::Prefs::load(&data_dir(&app)?.join("prefs.json"));
    let mut a = tauri::async_runtime::spawn_blocking(move || analysis::analyze(&path, duration, &cache)).await.map_err(|e| e.to_string())??;
    // Gemma scene scores (cached per video); no model/runtime -> desc stays 0 and ranking is unchanged
    if let Some(g) = gemma::find() {
        let cache = data_dir(&app)?.join("cache");
        let file = cache.join(format!("{}.gemma.json", analysis::cache_key(&key)));
        let cached: Option<Vec<f64>> = std::fs::read_to_string(&file).ok().and_then(|s| serde_json::from_str(&s).ok()).filter(|v: &Vec<f64>| v.len() == a.candidates.len());
        let scores = cached.unwrap_or_else(|| {
            let v: Vec<f64> = gemma::score(&g, &a.proxy, &a.candidates, &cache).into_iter().map(|x| x.unwrap_or(0.0)).collect();
            let _ = std::fs::write(&file, serde_json::to_string(&v).unwrap());
            v
        });
        a.candidates.iter_mut().zip(scores).for_each(|(c, d)| c.desc = d);
    }
    let s = |c: &analysis::Candidate| c.score + 0.3 * c.desc + prefs.adjust(selector::features(c, c.desc));
    a.candidates.sort_by(|x, y| s(y).total_cmp(&s(x)));
    Ok(a)
}

#[tauri::command]
async fn render(app: tauri::AppHandle, cuts: Vec<render::Cut>, bgm: Option<String>) -> Result<render::Report, String> {
    let dir = data_dir(&app)?;
    let stamp = chrono::Local::now().format("%Y%m%d-%H%M%S");
    let out = dir.join("out").join(format!("autovlog-{stamp}.mp4"));
    let work = dir.join("work");
    tauri::async_runtime::spawn_blocking(move || {
        render::render(&cuts, bgm.as_deref().filter(|b| !b.is_empty()), &out, &work, |done, total| {
            let _ = app.emit("render-progress", (done, total));
        })
    })
    .await
    .map_err(|e| e.to_string())?
}

/// Next-best recommended span of one video that avoids the spans other cuts of it already use.
#[tauri::command]
fn replacement(app: tauri::AppHandle, cands: Vec<analysis::Candidate>, taken: Vec<(f64, f64)>) -> Result<Option<analysis::Candidate>, String> {
    let prefs = selector::Prefs::load(&data_dir(&app)?.join("prefs.json"));
    Ok(selector::replacement(&cands, &taken, &prefs, &|c| c.desc))
}

/// Remember that the user picked `chosen` over `rejected` (both are the same video's candidates).
#[tauri::command]
fn feedback(app: tauri::AppHandle, chosen: analysis::Candidate, rejected: analysis::Candidate) -> Result<(), String> {
    let p = data_dir(&app)?.join("prefs.json");
    let mut prefs = selector::Prefs::load(&p);
    prefs.record(selector::features(&chosen, chosen.desc), true);
    prefs.record(selector::features(&rejected, rejected.desc), false);
    prefs.save(&p);
    Ok(())
}

/// Speech segments of a video (from its proxy); empty list when whisper is unavailable.
#[tauri::command]
async fn transcribe(app: tauri::AppHandle, path: String, proxy: String) -> Result<Vec<speech::Seg>, String> {
    let cache = data_dir(&app)?.join("cache");
    tauri::async_runtime::spawn_blocking(move || speech::transcribe(&proxy, &analysis::cache_key(&path), &cache)).await.map_err(|e| e.to_string())?
}

#[tauri::command]
fn protect(start: f64, end: f64, segs: Vec<speech::Seg>, duration: f64) -> (f64, f64) {
    speech::protect(start, end, &segs, duration)
}

/// Writes the Codex/Claude edit bundle into `parent/autovlog_edit_<time>`; returns that folder.
#[tauri::command]
fn export_edit(parent: String, sources: Vec<exchange::Source>, timeline: Vec<exchange::Clip>, target: f64) -> Result<String, String> {
    exchange::export(std::path::Path::new(&parent), &format!("autovlog_edit_{}", chrono::Local::now().format("%Y%m%d-%H%M%S")), &sources, &timeline, target)
}

/// Reads an edited `edit.json` and returns its validated clips.
#[tauri::command]
fn import_edit(file: String, sources: Vec<exchange::Source>) -> Result<Vec<exchange::Clip>, String> {
    exchange::import(&std::fs::read_to_string(&file).map_err(|e| e.to_string())?, &sources)
}

/// Edit session (folders, BGM, cuts with their analysis) as one JSON text, autosaved by the screen.
#[tauri::command]
fn save_session(app: tauri::AppHandle, json: String) -> Result<(), String> {
    session::save(&data_dir(&app)?.join("session.json"), &json)
}

/// The saved session, minus cuts whose source file is gone; None when there is none.
#[tauri::command]
fn load_session(app: tauri::AppHandle) -> Option<String> {
    session::load(&data_dir(&app).ok()?.join("session.json"))
}

/// Beats/downbeats of a music file (beat_this sidecar, cached).
#[tauri::command]
async fn analyze_beats(app: tauri::AppHandle, music: String) -> Result<beat::Beats, String> {
    // the webview plays the music while the user taps along
    app.asset_protocol_scope().allow_file(&music).map_err(|e| e.to_string())?;
    let cache = data_dir(&app)?.join("cache");
    tauri::async_runtime::spawn_blocking(move || beat::analyze(&music, &analysis::cache_key(&music), &cache)).await.map_err(|e| e.to_string())?
}

#[tauri::command]
fn taps_to_beats(taps: Vec<f64>, music_len: f64) -> Option<beat::Beats> {
    beat::from_taps(&taps, music_len)
}

/// Strong sounds of a video, strongest first (empty when the clip has no usable audio).
#[tauri::command]
async fn clip_onsets(app: tauri::AppHandle, path: String, proxy: String) -> Result<Vec<f64>, String> {
    let cache = data_dir(&app)?.join("cache");
    tauri::async_runtime::spawn_blocking(move || beat::clip_onsets(&proxy, &analysis::cache_key(&path), &cache)).await.map_err(|e| e.to_string())?
}

#[tauri::command]
fn beat_snap(cuts: Vec<beat::CutIn>, beats: beat::Beats) -> Vec<(f64, f64)> {
    beat::snap(&cuts, &beats)
}

/// Google Photos / YouTube upload and cleanup for one day folder, through the original sync script (node).
/// `what` is photos | videos | cleanup; the script prints one JSON report.
#[tauri::command]
async fn sync(what: String, day: String) -> Result<serde_json::Value, String> {
    if !["photos", "videos", "cleanup"].contains(&what.as_str()) {
        return Err("알 수 없는 동작".into());
    }
    let dev = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../tools/upload-sync/sync.mjs");
    let script = [dev, std::env::current_exe().map_err(|e| e.to_string())?.parent().unwrap().join("tools/upload-sync/sync.mjs")]
        .into_iter().find(|p| p.exists()).ok_or("sync.mjs 없음")?;
    tauri::async_runtime::spawn_blocking(move || {
        let mut c = std::process::Command::new("node");
        c.args([script.to_str().unwrap(), &what, &day]);
        #[cfg(windows)]
        std::os::windows::process::CommandExt::creation_flags(&mut c, 0x0800_0000);
        let o = c.output().map_err(|e| format!("node 실행 실패: {e}"))?;
        let v: serde_json::Value = serde_json::from_slice(&o.stdout).map_err(|_| format!("결과를 읽지 못함: {}", String::from_utf8_lossy(&o.stderr).trim()))?;
        match v["error"].as_str() { Some(e) => Err(e.into()), None => Ok(v) }
    }).await.map_err(|e| e.to_string())?
}

fn main() {
    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .invoke_handler(tauri::generate_handler![scan, analyze, render, replacement, feedback, transcribe, protect, export_edit, import_edit, analyze_beats, taps_to_beats, clip_onsets, beat_snap, sync, save_session, load_session])
        .run(tauri::generate_context!())
        .expect("AutoVlog 실행 실패");
}
