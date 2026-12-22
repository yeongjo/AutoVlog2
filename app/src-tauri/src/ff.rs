//! ffmpeg / ffprobe as external commands.
use std::cell::RefCell;
use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle, RawHandle};
use std::process::{Child, Command, Output, Stdio};
use std::sync::{Arc, Mutex, MutexGuard};

#[link(name = "kernel32")]
extern "system" {
    fn CreateJobObjectW(security: *const std::ffi::c_void, name: *const u16) -> RawHandle;
    fn AssignProcessToJobObject(job: RawHandle, process: RawHandle) -> i32;
    fn TerminateJobObject(job: RawHandle, exit_code: u32) -> i32;
}

/// A child process and all it starts, as a Windows job object: they end together and at once
/// (`taskkill /T` took up to 12 s on a busy PC, and `Child::kill` stops only the top one).
#[derive(Clone)]
struct Tree(Arc<OwnedHandle>);

impl Tree {
    /// Right after the spawn, before the child has started any of its own.
    fn of(child: &Child) -> Result<Tree, String> {
        // SAFETY: plain calls on handles that are alive here; the job handle is owned from its creation on
        unsafe {
            let job = CreateJobObjectW(std::ptr::null(), std::ptr::null());
            if job.is_null() { return Err(std::io::Error::last_os_error().to_string()); }
            let job = OwnedHandle::from_raw_handle(job);
            // it fails for a child that is already done, which needs no killing
            AssignProcessToJobObject(job.as_raw_handle(), child.as_raw_handle());
            Ok(Tree(Arc::new(job)))
        }
    }
    fn kill(&self) {
        // SAFETY: the handle lives as long as self
        unsafe { TerminateJobObject(self.0.as_raw_handle(), 1); }
    }
}

/// Jobs the screen stopped (`read_cancel`) and the child processes running for a job. A job is one reading of a folder:
/// its commands carry the same id, so stopping it also covers those that have not started yet.
#[derive(Default)]
struct Jobs {
    stopped: Vec<String>,
    running: Vec<(String, u32, Tree)>,
}
static JOBS: Mutex<Jobs> = Mutex::new(Jobs { stopped: vec![], running: vec![] });
thread_local! { static JOB: RefCell<Option<String>> = const { RefCell::new(None) }; }
pub const STOPPED: &str = "읽기를 멈췄어요";

fn jobs() -> MutexGuard<'static, Jobs> {
    JOBS.lock().unwrap_or_else(|e| e.into_inner())
}

/// Runs `f` as a part of `job` (None = cannot be stopped). Err when the job was stopped, whatever `f` made of it.
/// The job belongs to this thread: work `f` hands to other threads is not covered.
pub fn with_job<R>(job: Option<String>, f: impl FnOnce() -> R) -> Result<R, String> {
    struct Reset;
    impl Drop for Reset {
        fn drop(&mut self) { JOB.set(None); }
    }
    JOB.set(job);
    let _reset = Reset;
    go_on()?;
    let r = f();
    go_on()?;
    Ok(r)
}

/// Whether the job this thread works for was stopped.
pub fn stopped() -> bool {
    JOB.with_borrow(|j| j.as_ref().is_some_and(|j| jobs().stopped.contains(j)))
}

pub fn go_on() -> Result<(), String> {
    if stopped() { Err(STOPPED.into()) } else { Ok(()) }
}

/// Stops a job: no further command of it starts, and the ones running are killed with their own children.
pub fn stop(job: String) {
    let mut j = jobs();
    j.running.iter().filter(|r| r.0 == job).for_each(|r| r.2.kill());
    j.stopped.push(job);
}

/// Runs a command to its end like `Command::output`, or until this thread's job is stopped.
pub fn output(mut c: Command) -> Result<Output, String> {
    let name = c.get_program().to_string_lossy().into_owned();
    #[cfg(windows)]
    std::os::windows::process::CommandExt::creation_flags(&mut c, 0x0800_0000); // no console window
    c.stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped());
    let job = JOB.with_borrow(Clone::clone);
    let (child, pid) = {
        let mut j = jobs(); // held over the start, so `stop` either prevents it or knows the process
        if job.as_ref().is_some_and(|job| j.stopped.contains(job)) { return Err(STOPPED.into()); }
        let child = c.spawn().map_err(|e| format!("{name} 실행 실패: {e}"))?;
        let pid = child.id();
        if let Some(job) = &job { j.running.push((job.clone(), pid, Tree::of(&child)?)); }
        (child, pid)
    };
    let r = child.wait_with_output().map_err(|e| format!("{name} 실행 실패: {e}"));
    if job.is_some() { jobs().running.retain(|r| r.1 != pid); }
    go_on()?;
    r
}

/// The right to write the temp and cache files of `key`; a second worker on the same source waits until the first is done
/// or (just stopped) gone, so two never write one file.
pub struct Claim(String);
static CLAIMS: Mutex<Vec<String>> = Mutex::new(vec![]);

pub fn claim(key: &str) -> Result<Claim, String> {
    loop {
        go_on()?;
        {
            let mut c = CLAIMS.lock().unwrap_or_else(|e| e.into_inner());
            if !c.iter().any(|k| k == key) {
                c.push(key.into());
                return Ok(Claim(key.into()));
            }
        }
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
}

impl Drop for Claim {
    fn drop(&mut self) {
        CLAIMS.lock().unwrap_or_else(|e| e.into_inner()).retain(|k| *k != self.0);
    }
}

pub(crate) fn cmd(exe: &str, args: &[String]) -> Result<Output, String> {
    let mut c = Command::new(exe);
    c.args(args);
    output(c)
}

/// Runs ffmpeg; Ok only on exit 0. Returns (stdout, stderr).
pub fn ffmpeg(args: &[&str]) -> Result<(String, String), String> {
    let a: Vec<String> = args.iter().map(|s| s.to_string()).collect();
    let o = cmd("ffmpeg", &a)?;
    let (out, err) = (String::from_utf8_lossy(&o.stdout).into(), String::from_utf8_lossy(&o.stderr).into());
    if o.status.success() { Ok((out, err)) } else { Err(format!("ffmpeg 실패: {}", tail(&err))) }
}

pub fn ffprobe_json(args: &[&str]) -> Result<serde_json::Value, String> {
    let mut a: Vec<String> = vec!["-v".into(), "error".into(), "-of".into(), "json".into()];
    a.extend(args.iter().map(|s| s.to_string()));
    let o = cmd("ffprobe", &a)?;
    serde_json::from_slice(&o.stdout).map_err(|e| format!("ffprobe 결과 오류: {e}"))
}

/// The lines of an external tool's log that say why it died (panic/error lines), or the whole log.
fn failure_lines(log: &str) -> String {
    let hit: Vec<&str> = log.lines().filter(|l| l.contains("panicked") || l.contains("ERROR") || l.contains("rror:")).collect();
    if hit.is_empty() { log.to_string() } else { hit.join("
") }
}

fn tail(s: &str) -> String {
    let t: Vec<&str> = s.lines().rev().take(4).collect();
    t.into_iter().rev().collect::<Vec<_>>().join(" | ")
}

/// Mono 16 kHz signed 16-bit little-endian samples of a file's audio (for onset detection).
pub fn ffmpeg_pcm(path: &str) -> Result<Vec<u8>, String> {
    let a: Vec<String> = ["-v", "error", "-i", path, "-vn", "-ac", "1", "-ar", "16000", "-f", "s16le", "-"].iter().map(|s| s.to_string()).collect();
    let o = cmd("ffmpeg", &a)?;
    if o.status.success() { Ok(o.stdout) } else { Err(format!("ffmpeg 실패: {}", tail(&String::from_utf8_lossy(&o.stderr)))) }
}

/// Fixed home of the external tools the app relies on (`beatenv`, `llama`, `models`): `%LOCALAPPDATA%\AutoVlog`.
pub fn tools_dir() -> Option<std::path::PathBuf> {
    Some(std::path::PathBuf::from(std::env::var_os("LOCALAPPDATA")?).join("AutoVlog"))
}

/// Python for sidecars: `env` var, else the app venv %LOCALAPPDATA%/AutoVlog/beatenv (setup in docs/PROGRESS.md), else `python`.
pub fn venv_python(env: &str) -> String {
    std::env::var(env).ok().or_else(|| tools_dir().map(|d| d.join("beatenv/Scripts/python.exe")).filter(|p| p.exists()).map(|p| p.to_string_lossy().into_owned())).unwrap_or("python".into())
}

/// ffmpeg that is killed after `secs` (an `apad` chain was seen to stall on sources whose audio starts late); Err on timeout or failure.
pub fn ffmpeg_timeout(args: &[&str], secs: u64) -> Result<(), String> {
    run_timeout("ffmpeg", args, secs)
}

/// Any external command, killed after `secs`; Err on timeout or non-zero exit.
/// Output goes to a log file, not a pipe: Gyroflow (Qt) crashes on null handles and a pipe nobody reads would fill up.
pub fn run_timeout(exe: impl AsRef<std::ffi::OsStr>, args: &[&str], secs: u64) -> Result<(), String> {
    run_watch(None, exe, args, secs, |_| true)
}

/// Kills a process held elsewhere (its owner sees the pipes close) and everything it started.
pub fn kill_pid(pid: u32) {
    let mut c = Command::new("taskkill");
    c.args(["/T", "/F", "/PID", &pid.to_string()]).stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null());
    #[cfg(windows)]
    std::os::windows::process::CommandExt::creation_flags(&mut c, 0x0800_0000);
    let _ = c.status();
}

/// `run_timeout` with a working directory and a watcher: about twice a second `tick` gets the output so far
/// and returning false stops the command (and its child processes) with an Err containing "취소".
pub fn run_watch(dir: Option<&std::path::Path>, exe: impl AsRef<std::ffi::OsStr>, args: &[&str], secs: u64, mut tick: impl FnMut(&str) -> bool) -> Result<(), String> {
    static N: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
    let name = exe.as_ref().to_string_lossy().into_owned();
    let log = std::env::temp_dir().join(format!("autovlog-run-{}-{}.log", std::process::id(), N.fetch_add(1, std::sync::atomic::Ordering::Relaxed)));
    let out = std::fs::File::create(&log).map_err(|e| e.to_string())?;
    let err = out.try_clone().map_err(|e| e.to_string())?;
    let mut c = Command::new(exe);
    c.args(args).stdin(std::process::Stdio::null()).stdout(out).stderr(err);
    if let Some(d) = dir {
        c.current_dir(d);
    }
    #[cfg(windows)]
    std::os::windows::process::CommandExt::creation_flags(&mut c, 0x0800_0000);
    let mut child = c.spawn().map_err(|e| format!("{name} 실행 실패: {e}"))?;
    let tree = Tree::of(&child)?;
    let kill_tree = |child: &mut Child| {
        tree.kill();
        let _ = child.kill();
        let _ = child.wait();
    };
    let end = std::time::Instant::now() + std::time::Duration::from_secs(secs);
    let read = || String::from_utf8_lossy(&std::fs::read(&log).unwrap_or_default()).into_owned();
    let r = 'run: {
        for n in 0u64.. {
            if let Some(st) = child.try_wait().map_err(|e| e.to_string())? {
                break 'run if st.success() { Ok(()) } else { Err(format!("{name} 실패: {st} | {}", tail(&failure_lines(&read())))) };
            }
            if std::time::Instant::now() >= end {
                kill_tree(&mut child);
                break 'run Err(format!("{name} {secs}초 초과로 중단"));
            }
            if stopped() {
                kill_tree(&mut child);
                break 'run Err(STOPPED.into());
            }
            if n % 10 == 9 && !tick(&read()) {
                kill_tree(&mut child);
                break 'run Err(format!("{name} 취소됨"));
            }
            std::thread::sleep(std::time::Duration::from_millis(50));
        }
        unreachable!()
    };
    let _ = std::fs::remove_file(&log);
    r
}

#[cfg(test)]
mod tests {
    use super::*;

    /// `output` returns when every process holding its pipes is gone, so the time it takes to come back is the time the
    /// whole tree (cmd and the ping it started) needs to die.
    #[test]
    fn stopping_a_job_kills_its_processes_and_starts_no_more() {
        let ping = || { let mut c = Command::new("cmd"); c.args(["/c", "ping -n 40 127.0.0.1 & echo end"]); output(c) };
        let run = std::thread::spawn(move || with_job(Some("tree".into()), ping));
        let other = std::thread::spawn(|| with_job(Some("other".into()), || cmd("ping", &["-n".into(), "3".into(), "127.0.0.1".into()])));
        let t = std::time::Instant::now();
        while jobs().running.iter().filter(|r| r.0 == "tree" || r.0 == "other").count() < 2 { assert!(t.elapsed().as_secs() < 20); std::thread::sleep(std::time::Duration::from_millis(10)); }
        std::thread::sleep(std::time::Duration::from_millis(300)); // cmd has started its ping
        let t = std::time::Instant::now();
        stop("tree".into());
        assert!(t.elapsed().as_millis() < 500, "the screen does not wait for the kill");
        assert_eq!(run.join().unwrap().unwrap_err(), STOPPED);
        println!("process tree gone {} ms after the stop", t.elapsed().as_millis());
        assert!(t.elapsed().as_secs() < 10, "ping would have run for 40 s");
        assert!(with_job(Some("tree".into()), || panic!("must not start")).is_err());
        assert!(other.join().unwrap().unwrap().unwrap().status.success(), "another job goes on");
    }

    #[test]
    fn stalled_ffmpeg_is_killed() {
        let t = std::time::Instant::now();
        let r = ffmpeg_timeout(&["-v", "error", "-f", "lavfi", "-i", "anullsrc", "-f", "null", "-"], 1);
        assert!(r.unwrap_err().contains("초과") && t.elapsed().as_secs() < 5);
        assert!(ffmpeg_timeout(&["-v", "error", "-f", "lavfi", "-i", "anullsrc", "-t", "0.1", "-f", "null", "-"], 10).is_ok());
    }
}
