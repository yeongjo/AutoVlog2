#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
mod analysis;
mod ff;
mod media;
mod render;

use std::path::PathBuf;
use tauri::{Emitter, Manager};

fn data_dir(app: &tauri::AppHandle) -> Result<PathBuf, String> {
    app.path().app_data_dir().map_err(|e| e.to_string())
}

#[tauri::command]
async fn scan(app: tauri::AppHandle, photos: String, videos: String) -> Result<Vec<media::Media>, String> {
    // the webview may only load files from folders the user chose
    for d in [&photos, &videos] {
        if !d.is_empty() {
            app.asset_protocol_scope().allow_directory(d, true).map_err(|e| e.to_string())?;
        }
    }
    app.asset_protocol_scope().allow_directory(data_dir(&app)?.join("cache"), true).map_err(|e| e.to_string())?;
    tauri::async_runtime::spawn_blocking(move || media::scan(&photos, &videos)).await.map_err(|e| e.to_string())
}

#[tauri::command]
async fn analyze(app: tauri::AppHandle, path: String, duration: f64) -> Result<analysis::Analysis, String> {
    let cache = data_dir(&app)?.join("cache");
    tauri::async_runtime::spawn_blocking(move || analysis::analyze(&path, duration, &cache)).await.map_err(|e| e.to_string())?
}

#[tauri::command]
async fn render(app: tauri::AppHandle, cuts: Vec<render::Cut>) -> Result<render::Report, String> {
    let dir = data_dir(&app)?;
    let stamp = chrono::Local::now().format("%Y%m%d-%H%M%S");
    let out = dir.join("out").join(format!("autovlog-{stamp}.mp4"));
    let work = dir.join("work");
    tauri::async_runtime::spawn_blocking(move || {
        render::render(&cuts, &out, &work, |done, total| {
            let _ = app.emit("render-progress", (done, total));
        })
    })
    .await
    .map_err(|e| e.to_string())?
}

fn main() {
    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .invoke_handler(tauri::generate_handler![scan, analyze, render])
        .run(tauri::generate_context!())
        .expect("AutoVlog 실행 실패");
}
