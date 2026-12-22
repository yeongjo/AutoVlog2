#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
mod ai;
mod analysis;
mod beat;
mod clip;
mod cull;
mod exchange;
mod ff;
mod gemma;
mod gyro;
mod media;
mod mix;
mod photos;
mod precheck;
mod prefs;
mod rapidraw;
#[cfg(test)]
mod real;
mod render;
mod sets;
mod renders;
mod thumbnail;
mod selector;
mod shake;
mod session;
mod overview;
mod speech;
mod versions;

use std::path::PathBuf;
use tauri::{Emitter, Manager};

fn data_dir(app: &tauri::AppHandle) -> Result<PathBuf, String> {
    app.path().app_data_dir().map_err(|e| e.to_string())
}

/// The webview may only load files from the folder the user chose, the day's export folder (which may sit outside it)
/// and the proxy cache. The scope is not persisted, so a restored session asks again. Returns the real folders.
/// `folder` may be a set (sets.rs), here and in every command below.
fn allow(app: &tauri::AppHandle, folder: &str) -> Result<Vec<String>, String> {
    let dir = data_dir(app)?;
    let folders = sets::folders(&dir, folder)?;
    let exports = folders.iter().filter_map(|f| photos::export_dir(std::path::Path::new(f)));
    for d in folders.iter().map(PathBuf::from).chain(exports).chain([dir.join("cache")]) {
        app.asset_protocol_scope().allow_directory(d, true).map_err(|e| e.to_string())?;
    }
    Ok(folders)
}

/// Blocking work of a reading the screen can stop with `read_cancel(job)`; Err once it was stopped.
async fn reading<R: Send + 'static>(job: Option<String>, f: impl FnOnce() -> R + Send + 'static) -> Result<R, String> {
    tauri::async_runtime::spawn_blocking(move || ff::with_job(job, f)).await.map_err(|e| e.to_string())?
}

/// Stops everything running for `job`, its child processes included. `opened` = the project whose opening it was:
/// a set tied just for that is untied again.
#[tauri::command]
fn read_cancel(app: tauri::AppHandle, job: String, opened: Option<String>) -> Result<(), String> {
    ff::stop(job);
    match opened { Some(id) => sets::forget_unused(&data_dir(&app)?, &id), None => Ok(()) }
}

/// The set of these folders (made when there is none), to be opened by its id like a folder.
#[tauri::command(async)]
fn set_open(app: tauri::AppHandle, folders: Vec<String>) -> Result<sets::Set, String> {
    sets::open(&data_dir(&app)?, folders)
}

#[tauri::command]
fn set_update(app: tauri::AppHandle, folder: String, name: String, folders: Vec<String>) -> Result<sets::Info, String> {
    sets::update(&data_dir(&app)?, &folder, &name, folders)
}

/// Name and real folders of a project (a folder or a set).
#[tauri::command(async)]
fn project_info(app: tauri::AppHandle, folder: String) -> Result<sets::Info, String> {
    sets::info(&data_dir(&app)?, &folder)
}

/// Which of these files are in none of the folders (a folder taken out of a set).
#[tauri::command]
fn outside(folders: Vec<String>, paths: Vec<String>) -> Vec<String> {
    paths.into_iter().filter(|p| sets::home(&folders, p).is_none()).collect()
}

#[tauri::command]
fn allow_folder(app: tauri::AppHandle, folder: String) -> Result<(), String> {
    allow(&app, &folder).map(|_| ())
}

#[tauri::command]
async fn scan(app: tauri::AppHandle, folder: String, include_excluded: Option<bool>, known: Option<Vec<String>>, only: Option<Vec<String>>, job: Option<String>) -> Result<Vec<media::Media>, String> {
    if folder.trim().is_empty() {
        return Err("폴더를 고르세요".into());
    }
    let folders = allow(&app, &folder)?;
    reading(job, move || {
        let mut list = photos::material(&folders, &known.unwrap_or_default(), only.as_deref());
        if include_excluded != Some(true) { list.retain(|m| !m.excluded); }
        list
    }).await
}

/// Every photo and video of the project as it is now, without the (slow) burst choice of `scan`. `known` = the files the
/// edit has, so a file stored twice is offered as the copy already there.
#[tauri::command]
async fn folder_media(app: tauri::AppHandle, folder: String, known: Option<Vec<String>>) -> Result<Vec<media::Media>, String> {
    let folders = allow(&app, &folder)?;
    tauri::async_runtime::spawn_blocking(move || media::parts(&folders, &known.unwrap_or_default()).into_iter().flat_map(|p| p.0).collect()).await.map_err(|e| e.to_string())
}

/// Which of these files are gone. Off the main thread: a dropped network drive answers slowly.
#[tauri::command(async)]
fn missing_files(paths: Vec<String>) -> Vec<String> {
    precheck::missing(paths)
}

/// Seconds of silence in each span.
#[tauri::command]
async fn silences(spans: Vec<precheck::Span>) -> Result<Vec<f64>, String> {
    tauri::async_runtime::spawn_blocking(move || precheck::silences(&spans)).await.map_err(|e| e.to_string())
}

/// Earlier versions of a folder's edit, oldest first.
#[tauri::command]
fn version_list(app: tauri::AppHandle, folder: String) -> Result<Vec<serde_json::Value>, String> {
    versions::list(&data_dir(&app)?, &folder)
}

#[tauri::command]
fn version_add(app: tauri::AppHandle, version: serde_json::Value) -> Result<(), String> {
    versions::add(&data_dir(&app)?, version)
}

#[tauri::command]
async fn strip(proxy: String, duration: f64) -> Result<(String, String), String> {
    tauri::async_runtime::spawn_blocking(move || analysis::strip(&proxy, duration)).await.map_err(|e| e.to_string())
}

#[tauri::command]
async fn frames(proxy: String, duration: f64) -> Result<(String, usize), String> {
    tauri::async_runtime::spawn_blocking(move || analysis::frames(&proxy, duration)).await.map_err(|e| e.to_string())
}

#[tauri::command]
async fn analyze(app: tauri::AppHandle, path: String, duration: f64, taken_at: String, job: Option<String>) -> Result<analysis::Analysis, String> {
    let dir = data_dir(&app)?;
    reading(job, move || analyze_in(&dir, &path, duration, &taken_at)).await?
}

fn analyze_in(dir: &std::path::Path, path: &str, duration: f64, taken_at: &str) -> Result<analysis::Analysis, String> {
    let cache = dir.join("cache");
    let key = analysis::cache_key(path);
    let mut a = analysis::analyze(path, duration, &cache)?;
    // Gemma scene scores (cached per video, keyed by span start); no model/runtime -> desc stays 0 and ranking is unchanged
    if let Some(g) = gemma::find() {
        let file = cache.join(format!("{key}.gemma2.json"));
        let cached: Option<Vec<(f64, f64)>> = std::fs::read_to_string(&file).ok().and_then(|s| serde_json::from_str(&s).ok());
        let by_start = match cached.filter(|v| a.candidates.iter().all(|c| v.iter().any(|x| x.0 == c.start))) {
            Some(v) => v,
            None => {
                let work = cache.join("tmp").join(&key); // its own: two videos are scored at a time
                std::fs::create_dir_all(&work).map_err(|e| e.to_string())?;
                let v: Vec<(f64, f64)> = gemma::score(&g, &a.proxy, &a.candidates, &work).into_iter().zip(&a.candidates).map(|(x, c)| (c.start, x.unwrap_or(0.0))).collect();
                ff::go_on()?; // the scores a stop cut off are no zeros to keep
                let _ = std::fs::write(&file, serde_json::to_string(&v).unwrap());
                v
            }
        };
        a.candidates.iter_mut().for_each(|c| c.desc = by_start.iter().find(|x| x.0 == c.start).map_or(0.0, |x| x.1));
    }
    rank_in(dir, path, taken_at, &mut a);
    Ok(a)
}

/// Orders an analysis's candidates best first: evidence + Gemma + aesthetic + taste.
fn rank_in(dir: &std::path::Path, path: &str, taken_at: &str, a: &mut analysis::Analysis) {
    let taste = selector::Taste::load(dir);
    let embs = selector::embeddings(&dir.join("cache"), &analysis::cache_key(path), &a.proxy, &a.candidates);
    let r = |c: &analysis::Candidate| selector::rank(c, &taste, taken_at, &embs);
    a.candidates.sort_by(|x, y| r(y).total_cmp(&r(x)));
}

#[tauri::command]
async fn render(app: tauri::AppHandle, batch: Option<bool>, folder: String, cuts: Vec<render::Cut>, bgm: Option<String>, bgm_start: Option<f64>, bgm_end: Option<f64>) -> Result<render::Report, String> {
    let dir = data_dir(&app)?;
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    let lock = std::fs::File::options().create(true).read(true).write(true).truncate(false).open(dir.join("render.lock")).map_err(|e| e.to_string())?;
    lock.try_lock().map_err(|_| "다른 렌더가 진행 중입니다".to_string())?;
    let stamp = chrono::Local::now().format("%Y%m%d-%H%M%S-%f");
    let out = dir.join("out").join(format!("autovlog-{stamp}.mp4"));
    let work = dir.join("work");
    let file = out.to_string_lossy().to_string();
    let report = tauri::async_runtime::spawn_blocking(move || {
        render::render(&cuts, bgm.as_deref().filter(|b| !b.is_empty()).map(|b| (b, mix::Pin::from_args(bgm_start, bgm_end))), &out, &work, |stage, done, total| {
            let _ = app.emit("render-progress", (stage, done, total));
        })
    })
    .await
    .map_err(|e| e.to_string())??;
    if !folder.trim().is_empty() {
        let at = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_millis() as u64);
        renders::add(&dir, renders::Render { folder, file, at, duration: report.duration, url: None, gone: false, keep: batch.unwrap_or(false) })?;
    }
    Ok(report)
}

/// A day folder's renders and those of no known folder, newest first (files deleted outside the app drop out).
#[tauri::command]
fn render_list(app: tauri::AppHandle, folder: String) -> Result<Vec<thumbnail::Row>, String> {
    let dir = data_dir(&app)?;
    Ok(renders::of(&dir, &sets::keys(&folder, &sets::folders(&dir, &folder)?))?.into_iter().map(|render| {
        let thumb = out_file(&app, &render.file).ok()
            .map(|_| PathBuf::from(&render.file).with_extension("jpg"))
            .filter(|p| p.is_file() && !p.is_symlink() && app.asset_protocol_scope().allow_file(p).is_ok());
        thumbnail::Row { render, thumb }
    }).collect())
}

/// Deletes a render (file and record).
#[tauri::command]
fn render_remove(app: tauri::AppHandle, file: String) -> Result<(), String> {
    renders::remove(&data_dir(&app)?, &file)
}

#[tauri::command]
fn render_cancel() {
    render::cancel()
}

/// A rendered file (or, with `folder`, Explorer at it) or a YouTube link, opened outside the app.
/// Only the app's own `out/` files and youtu.be links, so the screen cannot launch anything else.
#[tauri::command]
fn open_out(app: tauri::AppHandle, target: String, folder: bool) -> Result<(), String> {
    let link = target.starts_with("https://youtu.be/") && target[17..].chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_');
    if !link {
        out_file(&app, &target)?;
    }
    let mut c = std::process::Command::new("explorer.exe");
    if folder { c.arg(format!("/select,{target}")); } else { c.arg(&target); }
    c.spawn().map(|_| ()).map_err(|e| e.to_string()) // explorer's exit code is not an error signal
}

/// `path` must be an MP4 the render wrote into the app's `out/` folder.
fn out_file(app: &tauri::AppHandle, path: &str) -> Result<PathBuf, String> {
    let out = data_dir(app)?.join("out").canonicalize().map_err(|e| e.to_string())?;
    let p = PathBuf::from(path).canonicalize().map_err(|e| e.to_string())?;
    if p.parent() == Some(out.as_path()) && p.extension().is_some_and(|e| e == "mp4") { Ok(p) } else { Err("렌더한 파일이 아닙니다".into()) }
}

static TASTE_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

/// Runs a change of the taste model and saves it; the lock keeps two quick clicks from overwriting each other.
fn taste_edit(dir: &std::path::Path, f: impl FnOnce(&mut prefs::Store) -> Result<(), String>) -> Result<prefs::Status, String> {
    let file = dir.join("taste.json");
    let _g = TASTE_LOCK.lock().map_err(|e| e.to_string())?;
    let mut st = prefs::Store::load(&file);
    f(&mut st)?;
    st.save(&file)?;
    Ok(st.status())
}

/// The span [start, end) of an analyzed video as a candidate (signals measured over exactly that range).
fn span_candidate(a: &analysis::Analysis, cache: &std::path::Path, path: &str, start: f64, end: f64) -> (analysis::Candidate, Option<clip::Emb>) {
    let (audio, motion) = (analysis::span_mean(&a.audio, start, end), analysis::span_mean(&a.motion, start, end));
    // the recommended span that covers most of this one lends its Gemma score
    let iou = |c: &analysis::Candidate| ((c.end.min(end) - c.start.max(start)).max(0.0)) / (c.end.max(end) - c.start.min(start)).max(1e-9);
    let key = analysis::cache_key(path);
    let scene_scores: Vec<(f64, f64)> = std::fs::read(cache.join(format!("{key}.gemma2.json")))
        .ok().and_then(|data| serde_json::from_slice(&data).ok()).unwrap_or_default();
    let desc = a.candidates.iter().filter(|c| iou(c) >= 0.5)
        .filter_map(|c| scene_scores.iter().find(|x| x.0 == c.start).map(|x| x.1))
        .fold(0.0, f64::max);
    let emb = clip::embed(cache, &key, &a.proxy, &[(start + end) / 2.0]).remove(0);
    let c = analysis::Candidate {
        start, end, audio, motion, desc, score: 0.6 * audio + 0.4 * motion,
        aesthetic: emb.as_ref().map_or(0.0, |e| clip::norm(e.aesthetic)), shake: analysis::span_mean(&a.shake, start, end),
    };
    (c, emb)
}

#[cfg(test)]
fn answer_in(dir: &std::path::Path, path: &str, taken_at: &str, start: f64, end: f64, liked: bool) -> Result<prefs::Status, String> {
    record_span(dir, path, taken_at, start, end, liked, false)
}

/// Records a span. The legacy classifier learns only when CLIP is unavailable.
fn record_span(dir: &std::path::Path, path: &str, taken_at: &str, start: f64, end: f64, liked: bool, inferred: bool) -> Result<prefs::Status, String> {
    let cache = dir.join("cache");
    let a = analysis::cached(path, &cache).ok_or("분석 전입니다")?;
    if !(start.is_finite() && end.is_finite() && start >= 0.0 && end > start) {
        return Err("잘못된 취향 응답".into());
    }
    let (c, emb) = span_candidate(&a, &cache, path, start, end);
    let f = selector::model_features(&c, taken_at, emb.as_ref().map(|e| e.vec.as_slice()));
    taste_edit(dir, |st| {
        if inferred && st.answered(path, start, end) { return Ok(()); }
        st.record(path, start, end, liked, f)?;
        if emb.is_none() {
            let file = dir.join("prefs.json");
            let mut simple = selector::Prefs::load(&file);
            simple.record(prefs::span_id(path, start, end), selector::features(&c, c.desc), liked);
            simple.save(&file)?;
        }
        Ok(())
    })
}

/// 👍/👎 on the span [start, end) of a video. Explicit answers override inferred preferences.
#[tauri::command]
async fn taste_answer(app: tauri::AppHandle, path: String, taken_at: String, start: f64, end: f64, liked: bool, inferred: Option<bool>) -> Result<prefs::Status, String> {
    let dir = data_dir(&app)?;
    tauri::async_runtime::spawn_blocking(move || record_span(&dir, &path, &taken_at, start, end, liked, inferred.unwrap_or(false))).await.map_err(|e| e.to_string())?
}

#[tauri::command]
fn taste_status(app: tauri::AppHandle) -> Result<prefs::Status, String> {
    Ok(prefs::Store::load(&data_dir(&app)?.join("taste.json")).status())
}

/// Trains on some folders, tests on the others, and says whether the result may be approved.
#[tauri::command]
async fn taste_evaluate(app: tauri::AppHandle) -> Result<prefs::Status, String> {
    let dir = data_dir(&app)?;
    tauri::async_runtime::spawn_blocking(move || taste_edit(&dir, |st| { st.evaluate(); Ok(()) })).await.map_err(|e| e.to_string())?
}

#[tauri::command]
fn taste_approve(app: tauri::AppHandle) -> Result<prefs::Status, String> {
    taste_edit(&data_dir(&app)?, |st| st.approve())
}

#[tauri::command]
fn taste_rollback(app: tauri::AppHandle) -> Result<prefs::Status, String> {
    taste_edit(&data_dir(&app)?, |st| if st.rollback() { Ok(()) } else { Err("복원할 이전 모델이 없습니다".into()) })
}

/// Forgets the answers, the model, its evaluation and the previous model (also the 4-signal fallback).
#[tauri::command]
fn taste_reset(app: tauri::AppHandle) -> Result<prefs::Status, String> {
    let dir = data_dir(&app)?;
    taste_edit(&dir, |st| {
        match std::fs::remove_file(dir.join("prefs.json")) {
            Ok(()) => {}
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return Err(e.to_string()),
        }
        st.reset();
        Ok(())
    })
}

/// Speech segments of a video (from its proxy); Err when SenseVoice is unavailable.
#[tauri::command]
async fn transcribe(app: tauri::AppHandle, path: String, proxy: String, job: Option<String>) -> Result<Vec<speech::Seg>, String> {
    let cache = data_dir(&app)?.join("cache");
    reading(job, move || speech::transcribe(&proxy, &analysis::cache_key(&path), &cache)).await?
}

#[tauri::command]
fn protect(start: f64, end: f64, segs: Vec<speech::Seg>, duration: f64) -> (f64, f64) {
    speech::protect(start, end, &segs, duration)
}

/// Writes the Codex/Claude edit bundle into `parent/autovlog_edit_<time>`; returns that folder.
#[tauri::command]
fn export_edit(parent: String, sources: Vec<exchange::Source>, timeline: Vec<exchange::Clip>, target: f64) -> Result<String, String> {
    exchange::export(std::path::Path::new(&parent), &format!("autovlog_edit_{}", chrono::Local::now().format("%Y%m%d-%H%M%S")), &sources, &timeline, &exchange::Brief { target, ..Default::default() })
}

/// Installed subscription AI CLIs, as (id, label, models).
#[tauri::command]
fn ai_engines() -> Vec<(&'static str, &'static str, &'static [&'static str])> {
    ai::installed()
}

/// Has a subscription AI CLI write the edit plan; returns its validated clips (the exchange folder stays in `ai/`).
/// Emits `ai-progress` with the CLI's current step while it runs.
#[tauri::command]
async fn ai_edit(app: tauri::AppHandle, engine: String, model: String, sources: Vec<exchange::Source>, timeline: Vec<exchange::Clip>, brief: exchange::Brief) -> Result<Vec<exchange::Clip>, String> {
    let root = data_dir(&app)?.join("ai");
    tauri::async_runtime::spawn_blocking(move || ai::edit(&engine, &model, &root, &sources, &timeline, &brief, |s| { let _ = app.emit("ai-progress", s); }))
        .await.map_err(|e| e.to_string())?
}

/// Stops a running `ai_edit` (the CLI and the processes it started).
#[tauri::command]
fn ai_cancel() {
    ai::cancel()
}

/// Reads an edited `edit.json` and returns its validated clips.
#[tauri::command]
fn import_edit(file: String, sources: Vec<exchange::Source>) -> Result<Vec<exchange::Clip>, String> {
    exchange::import(&std::fs::read_to_string(&file).map_err(|e| e.to_string())?, &sources)
}

/// Edit session (folders, BGM, cuts with their analysis) as one JSON text, autosaved by the screen.
#[tauri::command]
fn batch_session(app: tauri::AppHandle, folder: String, json: Option<String>) -> Result<Option<String>, String> {
    session::batch(&data_dir(&app)?, &folder, json.as_deref())
}

#[tauri::command]
fn save_session(app: tauri::AppHandle, json: String) -> Result<(), String> {
    session::save(&data_dir(&app)?, &json)
}

/// The latest saved session, or the given folder's, as it was saved; None when there is none.
#[tauri::command]
fn load_session(app: tauri::AppHandle, folder: Option<String>) -> Option<String> {
    session::load(&data_dir(&app).ok()?, folder.as_deref())
}

/// Folders edited before, newest first, for the start screen; their thumbnails become loadable.
#[tauri::command]
fn recent_projects(app: tauri::AppHandle) -> Result<Vec<session::Project>, String> {
    let dir = data_dir(&app)?;
    let mut list = session::recent(&dir);
    let history = renders::all(&dir).unwrap_or_default();
    for p in &mut list {
        let keys: Vec<String> = sets::keys(&p.folder, &p.folders).iter().map(|k| session::norm(k)).collect();
        let mine: Vec<_> = history.iter().filter(|r| keys.contains(&session::norm(&r.folder))).collect();
        (p.rendered, p.uploaded) = (mine.iter().any(|r| !r.gone), mine.iter().any(|r| r.url.is_some()));
    }
    let scope = app.asset_protocol_scope();
    scope.allow_directory(dir.join("cache"), true).map_err(|e| e.to_string())?;
    for t in list.iter().filter_map(|p| p.thumb.as_ref()).filter(|t| t.0 == "photo") {
        scope.allow_file(&t.1).map_err(|e| e.to_string())?;
    }
    Ok(list)
}

/// The day folders under the registered shooting folder with their counts and edit state (start screen).
#[tauri::command]
async fn shoot_days(app: tauri::AppHandle, root: String) -> Result<Vec<overview::Day>, String> {
    let dir = data_dir(&app)?;
    app.asset_protocol_scope().allow_directory(dir.join("cache"), true).map_err(|e| e.to_string())?;
    tauri::async_runtime::spawn_blocking(move || {
        let history = renders::all(&dir).unwrap_or_default();
        overview::list(std::path::Path::new(&root), &dir, &session::recent(&dir), &sets::all(&dir)?, &history)
    }).await.map_err(|e| e.to_string())?
}

/// A small cached JPG of one day folder's cover file (in the cache folder the webview may load).
#[tauri::command]
async fn shoot_thumb(app: tauri::AppHandle, file: String) -> Result<String, String> {
    let dir = data_dir(&app)?.join("cache").join("overview");
    tauri::async_runtime::spawn_blocking(move || overview::thumb(&file, &dir)).await.map_err(|e| e.to_string())?
}

/// Drops a folder or a set from the start screen (its saved edit only; the source files stay).
#[tauri::command]
fn forget_project(app: tauri::AppHandle, folder: String) -> Result<(), String> {
    let dir = data_dir(&app)?;
    session::forget(&dir, &folder)?;
    if sets::is_set(&folder) { sets::forget(&dir, &folder) } else { Ok(()) }
}

/// Beats/downbeats of a music file (beat_this sidecar, cached).
#[tauri::command]
async fn analyze_beats(app: tauri::AppHandle, music: String, job: Option<String>) -> Result<beat::Beats, String> {
    // the webview plays the music while the user taps along
    app.asset_protocol_scope().allow_file(&music).map_err(|e| e.to_string())?;
    let cache = data_dir(&app)?.join("cache");
    reading(job, move || beat::analyze(&music, &analysis::cache_key(&music), &cache)).await?
}

#[tauri::command]
fn taps_to_beats(taps: Vec<f64>, music_len: f64) -> Option<beat::Beats> {
    beat::from_taps(&taps, music_len)
}

/// Strong sounds of a video, strongest first (empty when the clip has no usable audio).
#[tauri::command]
async fn clip_onsets(app: tauri::AppHandle, path: String, proxy: String, job: Option<String>) -> Result<Vec<f64>, String> {
    let cache = data_dir(&app)?.join("cache");
    reading(job, move || beat::clip_onsets(&proxy, &analysis::cache_key(&path), &cache)).await?
}

#[tauri::command]
fn beat_snap(cuts: Vec<beat::CutIn>, beats: beat::Beats, bgm_start: Option<f64>, bgm_end: Option<f64>) -> Result<Vec<(f64, f64)>, String> {
    let pin = mix::Pin::from_args(bgm_start, bgm_end);
    pin.check(beat::music_len(&beats))?;
    Ok(beat::snap(&cuts, &beats, pin))
}

/// Google Photos / YouTube upload and cleanup for a project, through the original sync script (node).
/// `what` is photos | cleanup (each of its folders' export in turn, one report) | final (the rendered `file`, titled `day`);
/// the script prints one JSON report.
#[tauri::command]
async fn sync(app: tauri::AppHandle, what: String, day: String, file: Option<String>, folder: Option<String>) -> Result<serde_json::Value, String> {
    if !["photos", "cleanup", "final"].contains(&what.as_str()) {
        return Err("알 수 없는 동작".into());
    }
    let dir = data_dir(&app)?;
    let file = match (what == "final", file) {
        (true, Some(f)) => Some(out_file(&app, &f)?.to_string_lossy().trim_start_matches(r"\\?\").to_string()),
        (true, None) => return Err("올릴 파일이 없습니다".into()),
        _ => None,
    };
    let dev = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../tools/upload-sync/sync.mjs");
    let script = [dev, std::env::current_exe().map_err(|e| e.to_string())?.parent().unwrap().join("tools/upload-sync/sync.mjs")]
        .into_iter().find(|p| p.exists()).ok_or("sync.mjs 없음")?;
    let mut days = vec![day];
    if let Some(f) = folder.as_deref().filter(|_| what != "final") {
        days = sets::folders(&dir, f)?.iter().map(|f| sets::basename(f)).collect();
        days.sort();
        days.dedup();
    }
    tauri::async_runtime::spawn_blocking(move || {
        let v = sync_days(&days, |day| {
            let mut c = std::process::Command::new("node");
            c.args([script.to_str().unwrap(), &what, day]).args(&file);
            run_sync(c, |p| { let _ = app.emit("upload-progress", p); })
        })?;
        if let (Some(f), Some(url)) = (&file, v["url"].as_str()) {
            renders::uploaded(&dir, f, url, folder.as_deref().unwrap_or(""))?;
        }
        Ok(v)
    }).await.map_err(|e| e.to_string())?
}

/// Runs `one` for each day and joins the reports' lists. One day's error is listed as a failure so the others still go,
/// except a cancel, or when it is the only day.
fn sync_days(days: &[String], mut one: impl FnMut(&str) -> Result<serde_json::Value, String>) -> Result<serde_json::Value, String> {
    let mut all = serde_json::Value::Null;
    for day in days {
        let v = match one(day) {
            Err(e) if days.len() > 1 && e != SYNC_CANCELLED => serde_json::json!({ "uploaded": [], "trashed": [], "kept": [], "failed": [format!("{day}: {e}")] }),
            r => r?,
        };
        if all.is_null() { all = v; continue; }
        for (k, x) in v.as_object().into_iter().flatten() {
            match (all[k].as_array_mut(), x.as_array()) {
                (Some(a), Some(x)) => a.extend(x.iter().cloned()),
                _ => all[k] = x.clone(),
            }
        }
    }
    Ok(all)
}

static CULL_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

/// Every shot of a day folder scored, grouped and with the person's stars; emits `cull-progress` (done, total, job).
#[tauri::command]
async fn cull_scan(app: tauri::AppHandle, folder: String, job: Option<String>) -> Result<cull::Scan, String> {
    let folders = allow(&app, &folder)?;
    let data = data_dir(&app)?;
    reading(job.clone(), move || {
        let _g = CULL_LOCK.lock().map_err(|e| e.to_string())?;
        cull::scan(&folders, &data, |i, n| { let _ = app.emit("cull-progress", (i, n, &job)); })
    }).await?
}

/// A person's stars (0 = none) or rejection for one shot, written into its RapidRAW/XMP sidecars and the photo taste.
#[tauri::command]
async fn cull_rate(app: tauri::AppHandle, folder: String, files: Vec<String>, rating: u8, rejected: bool) -> Result<(), String> {
    if rating > 5 || files.is_empty() { return Err("별점은 0~5".into()); }
    let data = data_dir(&app)?;
    let folder = sets::home(&sets::folders(&data, &folder)?, &files[0]).ok_or("이 폴더의 사진이 아닙니다")?.clone();
    let d = cull::Dirs::new(&data, &folder);
    tauri::async_runtime::spawn_blocking(move || {
        let _g = CULL_LOCK.lock().map_err(|e| e.to_string())?;
        let paths: Vec<PathBuf> = files.iter().map(PathBuf::from).collect();
        let mark = rapidraw::Mark { rating, rejected };
        rapidraw::write(&paths, mark)?;
        let cache: std::collections::BTreeMap<String, cull::Feat> = std::fs::read_to_string(&d.cache).ok().and_then(|s| serde_json::from_str(&s).ok()).unwrap_or_default();
        if let Some(f) = cache.get(&analysis::cache_key(&files[0])) {
            let mut t = cull::Taste::load(&d.taste);
            t.note(&files[0], f, Some(mark).filter(|m| m.rating > 0 || m.rejected), &folder);
            t.save(&d.taste)?;
        }
        Ok(())
    }).await.map_err(|e| e.to_string())?
}

/// The sidecar stars and RapidRAW edits of these shots as they are now (RapidRAW may have changed them).
#[tauri::command(async)]
fn cull_marks(shots: Vec<Vec<String>>) -> Vec<(Option<rapidraw::Mark>, bool)> {
    shots.iter().map(|files| {
        let paths: Vec<PathBuf> = files.iter().map(PathBuf::from).collect();
        (rapidraw::read(&paths).filter(|m| m.rating > 0 || m.rejected), paths.iter().any(|p| rapidraw::edited(p)))
    }).collect()
}

/// Opens photos of the folder in RapidRAW; returns how many went (the command line has a length limit).
#[tauri::command]
fn cull_open(app: tauri::AppHandle, folder: String, files: Vec<String>) -> Result<usize, String> {
    let folders = sets::folders(&data_dir(&app)?, &folder)?;
    if files.iter().any(|f| sets::home(&folders, f).is_none()) {
        return Err("이 폴더의 사진이 아닙니다".into());
    }
    rapidraw::open(&files)
}

/// Brings the export folder of each day in line with the 5-star photos (RapidRAW develops edited and RAW-only ones).
#[tauri::command]
async fn cull_export(app: tauri::AppHandle, folder: String) -> Result<cull::Report, String> {
    let data = data_dir(&app)?;
    let folders = sets::folders(&data, &folder)?;
    let r = tauri::async_runtime::spawn_blocking(move || {
        let _g = CULL_LOCK.lock().map_err(|e| e.to_string())?;
        let scan = cull::scan(&folders, &data, |_, _| {})?;
        let d = cull::Dirs::new(&data, "");
        let mut ledger = cull::Ledger::load(&d.ledger);
        let r = cull::export_all(&folders, &scan.photos, &mut ledger, &rapidraw::export, |i, n| { let _ = app.emit("cull-progress", (i, n, None::<String>)); });
        ledger.save(&d.ledger)?;
        Ok::<_, String>(r)
    }).await.map_err(|e| e.to_string())??;
    Ok(r)
}

static SYNC_PID: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
static SYNC_CANCEL: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
const SYNC_CANCELLED: &str = "업로드를 취소했어요";

/// Runs the sync script, handing each `{"progress": …}` line to `on_progress` as it comes; the last other line is the result.
fn run_sync(mut c: std::process::Command, mut on_progress: impl FnMut(serde_json::Value)) -> Result<serde_json::Value, String> {
    use std::io::BufRead;
    use std::sync::atomic::Ordering::Relaxed;
    c.stdin(std::process::Stdio::null()).stdout(std::process::Stdio::piped()).stderr(std::process::Stdio::piped());
    #[cfg(windows)]
    std::os::windows::process::CommandExt::creation_flags(&mut c, 0x0800_0000);
    SYNC_CANCEL.store(false, Relaxed);
    let mut child = c.spawn().map_err(|e| format!("node 실행 실패: {e}"))?;
    SYNC_PID.store(child.id(), Relaxed);
    let mut last = String::new();
    for line in std::io::BufReader::new(child.stdout.take().unwrap()).lines().map_while(Result::ok) {
        match serde_json::from_str::<serde_json::Value>(&line) {
            Ok(mut v) if v.get("progress").is_some() => on_progress(v["progress"].take()),
            _ if !line.trim().is_empty() => last = line,
            _ => {}
        }
    }
    let o = child.wait_with_output().map_err(|e| e.to_string())?; // ponytail: stderr is read after stdout ends; fine for node's short warnings
    SYNC_PID.store(0, Relaxed);
    if SYNC_CANCEL.load(Relaxed) {
        return Err(SYNC_CANCELLED.into());
    }
    let v: serde_json::Value = serde_json::from_str(&last).map_err(|_| format!("결과를 읽지 못함: {}", String::from_utf8_lossy(&o.stderr).trim()))?;
    match v["error"].as_str() { Some(e) => Err(e.into()), None => Ok(v) }
}

/// Stops a running upload (node and anything it started). What finished before stays recorded; the cut-off file goes next time.
#[tauri::command]
fn sync_cancel() {
    let pid = SYNC_PID.load(std::sync::atomic::Ordering::Relaxed);
    if pid != 0 {
        SYNC_CANCEL.store(true, std::sync::atomic::Ordering::Relaxed);
        ff::kill_pid(pid);
    }
}

fn main() {
    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .invoke_handler(tauri::generate_handler![set_open, set_update, project_info, outside, read_cancel, scan, folder_media, missing_files, silences, version_list, version_add, allow_folder, strip, frames, analyze, render, taste_answer, taste_status, taste_evaluate, taste_approve, taste_rollback, taste_reset, transcribe, protect, export_edit, import_edit, ai_engines, ai_edit, ai_cancel, analyze_beats, taps_to_beats, clip_onsets, beat_snap, sync, sync_cancel, render_cancel, render_list, render_remove, open_out, batch_session, save_session, load_session, recent_projects, shoot_days, shoot_thumb, forget_project, cull_scan, cull_rate, cull_marks, cull_open, cull_export])
        .run(tauri::generate_context!())
        .expect("AutoVlog 실행 실패");
}

#[cfg(test)]
mod tests {
    #[test]
    fn a_set_uploads_every_day_and_joins_the_reports() {
        let days = ["260724".to_string(), "260725".to_string()];
        let one = |d: &str| if d == "260724" { Err("x".into()) } else { Ok(serde_json::json!({ "uploaded": [d], "failed": [] })) };
        let v = super::sync_days(&days, one).unwrap();
        assert_eq!((&v["uploaded"], &v["failed"]), (&serde_json::json!(["260725"]), &serde_json::json!(["260724: x"])));
        assert!(super::sync_days(&days[..1], one).is_err());
        assert!(super::sync_days(&days, |_| Err(super::SYNC_CANCELLED.into())).is_err());
    }

    #[test]
    fn sync_progress_lines_stream_and_the_last_line_is_the_result() {
        let mut c = std::process::Command::new("node");
        c.args(["-e", r#"console.log('{"progress":[0,10,1,2]}'); console.log('{"progress":[10,10,1,2]}'); console.log('{"videoId":"x"}')"#]);
        let mut seen = vec![];
        let v = super::run_sync(c, |p| seen.push(p)).unwrap();
        assert_eq!(v["videoId"], "x");
        assert_eq!(seen, vec![serde_json::json!([0, 10, 1, 2]), serde_json::json!([10, 10, 1, 2])]);
    }
}
