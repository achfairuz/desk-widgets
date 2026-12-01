//! Finds Python, runs `deskctl serve` as a child process and talks to it over HTTP.
//!
//! The child is tied to this process so it never outlives the app:
//! - Windows: the child is put in a job object with `KILL_ON_JOB_CLOSE`; the job handle is closed
//!   when the app exits or crashes, which kills the server and everything it started.
//! - Unix: the child gets its own process group. `stop()` signals the whole group, and a tiny
//!   `/bin/sh` watchdog kills the group if the app dies without cleaning up (crash, `kill -9`).

use std::collections::VecDeque;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::mpsc;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

pub const TOKEN_HEADER: &str = "X-DeskWidgets-Token";
const READY_PREFIX: &str = "DESKWIDGETS_READY";
const READY_TIMEOUT: Duration = Duration::from_secs(30);

/// A Python 3.9+ interpreter: program plus leading arguments (`py -3` on Windows).
#[derive(Clone, Debug)]
pub struct Python {
    pub program: String,
    pub args: Vec<String>,
}

impl Python {
    fn command(&self) -> Command {
        let mut c = Command::new(&self.program);
        c.args(&self.args);
        apply_env(&mut c);
        hide_console(&mut c);
        c
    }

    pub fn describe(&self) -> String {
        std::iter::once(self.program.clone())
            .chain(self.args.iter().cloned())
            .collect::<Vec<_>>()
            .join(" ")
    }
}

/// Looks for Python 3.9+ (`DESKWIDGETS_PYTHON`, then `py -3` / `python` / `python3` on Windows,
/// `python3` / `python` plus the usual install locations elsewhere).
pub fn find_python() -> Option<Python> {
    let mut candidates: Vec<Python> = Vec::new();
    if let Ok(p) = std::env::var("DESKWIDGETS_PYTHON") {
        if !p.trim().is_empty() {
            candidates.push(Python { program: p, args: vec![] });
        }
    }
    #[cfg(windows)]
    {
        candidates.push(Python { program: "py".into(), args: vec!["-3".into()] });
        candidates.push(Python { program: "python".into(), args: vec![] });
        candidates.push(Python { program: "python3".into(), args: vec![] });
    }
    #[cfg(not(windows))]
    {
        for p in [
            "python3",
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3",
            "/usr/bin/python3",
            "python",
        ] {
            candidates.push(Python { program: p.into(), args: vec![] });
        }
    }
    candidates.into_iter().find(|py| {
        let mut c = py.command();
        c.args(["-c", "import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)"])
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        matches!(c.status(), Ok(s) if s.success())
    })
}

/// GUI apps start with a minimal PATH on macOS (and sometimes Linux). The server shells out to
/// herdr / tmux / adb, so add the usual user locations.
fn apply_env(c: &mut Command) {
    c.env("PYTHONUNBUFFERED", "1");
    c.env("PYTHONIOENCODING", "utf-8");
    #[cfg(unix)]
    {
        let mut parts: Vec<String> = std::env::var("PATH")
            .unwrap_or_default()
            .split(':')
            .filter(|s| !s.is_empty())
            .map(String::from)
            .collect();
        let home = std::env::var("HOME").unwrap_or_default();
        let extra = [
            format!("{home}/.local/bin"),
            "/opt/homebrew/bin".to_string(),
            "/usr/local/bin".to_string(),
            "/usr/bin".to_string(),
            "/bin".to_string(),
        ];
        for e in extra {
            if !parts.contains(&e) {
                parts.push(e);
            }
        }
        c.env("PATH", parts.join(":"));
    }
}

#[cfg(windows)]
fn hide_console(c: &mut Command) {
    use std::os::windows::process::CommandExt;
    const CREATE_NO_WINDOW: u32 = 0x0800_0000;
    c.creation_flags(CREATE_NO_WINDOW);
}

#[cfg(not(windows))]
fn hide_console(_c: &mut Command) {}

/// Data folder shared with `deskctl` (same rules as the CLI).
pub fn data_dir() -> PathBuf {
    if let Ok(h) = std::env::var("DESKWIDGETS_HOME") {
        if !h.trim().is_empty() {
            return PathBuf::from(h);
        }
    }
    #[cfg(windows)]
    {
        let base = std::env::var("APPDATA").unwrap_or_else(|_| {
            format!("{}\\AppData\\Roaming", std::env::var("USERPROFILE").unwrap_or_default())
        });
        PathBuf::from(base).join("DeskWidgets")
    }
    #[cfg(target_os = "macos")]
    {
        PathBuf::from(std::env::var("HOME").unwrap_or_default())
            .join("Library/Application Support/DeskWidgets")
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        let base = std::env::var("XDG_DATA_HOME")
            .ok()
            .filter(|s| !s.trim().is_empty())
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from(std::env::var("HOME").unwrap_or_default()).join(".local/share"));
        base.join("deskwidgets")
    }
}

/// Reuses the token in `path` or writes a new random one (file mode 0600 on Unix).
pub fn ensure_token(path: &Path) -> std::io::Result<String> {
    if let Ok(s) = std::fs::read_to_string(path) {
        let t = s.trim().to_string();
        if t.len() >= 16 {
            return Ok(t);
        }
    }
    let mut bytes = [0u8; 24];
    getrandom::getrandom(&mut bytes)
        .map_err(|e| std::io::Error::new(std::io::ErrorKind::Other, e.to_string()))?;
    let token: String = bytes.iter().map(|b| format!("{b:02x}")).collect();
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let mut opts = std::fs::OpenOptions::new();
    opts.write(true).create(true).truncate(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        opts.mode(0o600);
    }
    let mut f = opts.open(path)?;
    f.write_all(token.as_bytes())?;
    Ok(token)
}

/// `preferred` first (keeps the page origin, and so the web UI's local storage, stable across
/// restarts), else any free port.
fn pick_port(preferred: u16) -> std::io::Result<u16> {
    if preferred != 0 {
        if let Ok(l) = TcpListener::bind(("127.0.0.1", preferred)) {
            drop(l);
            return Ok(preferred);
        }
    }
    let l = TcpListener::bind(("127.0.0.1", 0))?;
    Ok(l.local_addr()?.port())
}

pub struct Server {
    child: Child,
    pub base_url: String,
    pub token: String,
    pub port: u16,
    stopped: bool,
    #[cfg(unix)]
    watchdog: Option<Child>,
    #[cfg(windows)]
    job: isize,
}

impl Server {
    /// Starts `<python> -u <deskctl> serve …` and waits for the `DESKWIDGETS_READY <url>` line.
    pub fn start(py: &Python, deskctl: &Path, token_file: &Path, preferred_port: u16) -> Result<Server, String> {
        let token = ensure_token(token_file).map_err(|e| format!("cannot write {}: {e}", token_file.display()))?;
        let port = pick_port(preferred_port).map_err(|e| format!("no free port on 127.0.0.1: {e}"))?;
        let mut cmd = py.command();
        cmd.arg("-u")
            .arg(deskctl)
            .args(["serve", "--host", "127.0.0.1", "--port", &port.to_string(), "--token-file"])
            .arg(token_file)
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        #[cfg(unix)]
        {
            use std::os::unix::process::CommandExt;
            cmd.process_group(0);
        }
        let mut child = cmd
            .spawn()
            .map_err(|e| format!("cannot start {} {}: {e}", py.describe(), deskctl.display()))?;

        #[cfg(windows)]
        let job = attach_job(&child);
        #[cfg(unix)]
        let watchdog = spawn_watchdog(child.id());

        let stdout = child.stdout.take().expect("piped stdout");
        let stderr = child.stderr.take().expect("piped stderr");
        let (tx, rx) = mpsc::channel::<String>();
        std::thread::spawn(move || {
            let mut sent = false;
            for line in BufReader::new(stdout).lines().map_while(Result::ok) {
                if !sent {
                    if let Some(rest) = line.trim().strip_prefix(READY_PREFIX) {
                        sent = tx.send(rest.trim().to_string()).is_ok();
                    }
                }
            }
        });
        let tail: Arc<Mutex<VecDeque<String>>> = Arc::new(Mutex::new(VecDeque::new()));
        let tail_w = tail.clone();
        std::thread::spawn(move || {
            let mut r = BufReader::new(stderr);
            let mut buf = Vec::new();
            while r.read_until(b'\n', &mut buf).map(|n| n > 0).unwrap_or(false) {
                let line = String::from_utf8_lossy(&buf).trim_end().to_string();
                buf.clear();
                let mut t = tail_w.lock().unwrap();
                t.push_back(line);
                while t.len() > 20 {
                    t.pop_front();
                }
            }
        });

        let mut server = Server {
            child,
            base_url: String::new(),
            token,
            port,
            stopped: false,
            #[cfg(unix)]
            watchdog,
            #[cfg(windows)]
            job,
        };

        let deadline = Instant::now() + READY_TIMEOUT;
        let url = loop {
            match rx.recv_timeout(Duration::from_millis(200)) {
                Ok(url) => break Some(url),
                Err(mpsc::RecvTimeoutError::Disconnected) => break None,
                Err(mpsc::RecvTimeoutError::Timeout) => {
                    if Instant::now() > deadline || !server.is_running() {
                        break None;
                    }
                }
            }
        };
        match url {
            Some(url) if url.starts_with("http://") => {
                server.base_url = url.trim_end_matches('/').to_string();
                // The server may have written its own token to the file.
                if let Ok(t) = std::fs::read_to_string(token_file) {
                    let t = t.trim();
                    if !t.is_empty() {
                        server.token = t.to_string();
                    }
                }
                Ok(server)
            }
            _ => {
                server.stop();
                std::thread::sleep(Duration::from_millis(100));
                let log = tail.lock().unwrap().iter().cloned().collect::<Vec<_>>().join("\n");
                Err(format!(
                    "`deskctl serve` did not report ready within {}s.\n\n{}",
                    READY_TIMEOUT.as_secs(),
                    if log.is_empty() { "(no output)".to_string() } else { log }
                ))
            }
        }
    }

    pub fn is_running(&mut self) -> bool {
        !self.stopped && matches!(self.child.try_wait(), Ok(None))
    }

    /// Stops the server and every process it started. Safe to call more than once.
    pub fn stop(&mut self) {
        if self.stopped {
            return;
        }
        self.stopped = true;
        #[cfg(unix)]
        {
            let pgid = self.child.id() as libc::pid_t;
            unsafe {
                libc::kill(-pgid, libc::SIGTERM);
            }
            let deadline = Instant::now() + Duration::from_secs(3);
            while Instant::now() < deadline {
                if matches!(self.child.try_wait(), Ok(Some(_))) {
                    break;
                }
                std::thread::sleep(Duration::from_millis(50));
            }
            unsafe {
                libc::kill(-pgid, libc::SIGKILL);
            }
            if let Some(mut w) = self.watchdog.take() {
                let _ = w.kill();
                let _ = w.wait();
            }
        }
        #[cfg(windows)]
        {
            let _ = self.child.kill();
            if self.job != 0 {
                unsafe {
                    windows_sys::Win32::Foundation::CloseHandle(self.job as windows_sys::Win32::Foundation::HANDLE);
                }
                self.job = 0;
            }
        }
        let _ = self.child.wait();
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        self.stop();
    }
}

pub fn get_json(base: &str, token: &str, path: &str) -> Result<serde_json::Value, String> {
    let resp = ureq::get(&format!("{base}{path}"))
        .set(TOKEN_HEADER, token)
        .timeout(Duration::from_secs(5))
        .call()
        .map_err(|e| e.to_string())?;
    let body = resp.into_string().map_err(|e| e.to_string())?;
    serde_json::from_str(&body).map_err(|e| e.to_string())
}

/// Reads `GET /api/events` (server-sent events) and calls `on_event(name, data)` for each event
/// until the stream ends. Events without an `event:` line use `data.type` as their name.
pub fn read_events(
    base: &str,
    token: &str,
    keep_going: &dyn Fn() -> bool,
    on_event: &dyn Fn(&str, serde_json::Value),
) -> Result<(), String> {
    let agent = ureq::AgentBuilder::new().timeout_connect(Duration::from_secs(5)).build();
    let resp = agent
        .get(&format!("{base}/api/events"))
        .set(TOKEN_HEADER, token)
        .set("Accept", "text/event-stream")
        .call()
        .map_err(|e| e.to_string())?;
    let reader: Box<dyn Read + Send + Sync> = resp.into_reader();
    let mut event = String::new();
    let mut data = String::new();
    for line in BufReader::new(reader).lines() {
        let line = line.map_err(|e| e.to_string())?;
        if !keep_going() {
            return Ok(());
        }
        let line = line.trim_end_matches('\r');
        if line.is_empty() {
            if !data.is_empty() || !event.is_empty() {
                let value = serde_json::from_str::<serde_json::Value>(&data)
                    .unwrap_or_else(|_| serde_json::Value::String(data.clone()));
                let name = if event.is_empty() || event == "message" {
                    value
                        .get("type")
                        .or_else(|| value.get("event"))
                        .and_then(|v| v.as_str())
                        .unwrap_or("message")
                        .to_string()
                } else {
                    event.clone()
                };
                on_event(&name, value);
            }
            event.clear();
            data.clear();
        } else if line.starts_with(':') {
            // comment / keep-alive
        } else if let Some(v) = line.strip_prefix("event:") {
            event = v.trim().to_string();
        } else if let Some(v) = line.strip_prefix("data:") {
            if !data.is_empty() {
                data.push('\n');
            }
            data.push_str(v.strip_prefix(' ').unwrap_or(v));
        }
    }
    Ok(())
}

#[cfg(unix)]
fn spawn_watchdog(pgid: u32) -> Option<Child> {
    // $1 = our pid, $2 = server process group. Exits (and kills the group) once we are gone.
    let script = "while kill -0 \"$1\" 2>/dev/null; do sleep 2; done; kill -TERM -- \"-$2\" 2>/dev/null; sleep 3; kill -KILL -- \"-$2\" 2>/dev/null";
    Command::new("/bin/sh")
        .args(["-c", script, "deskwidgets-watchdog"])
        .arg(std::process::id().to_string())
        .arg(pgid.to_string())
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .ok()
}

#[cfg(windows)]
fn attach_job(child: &Child) -> isize {
    use std::os::windows::io::AsRawHandle;
    use windows_sys::Win32::Foundation::{CloseHandle, HANDLE};
    use windows_sys::Win32::System::JobObjects::{
        AssignProcessToJobObject, CreateJobObjectW, JobObjectExtendedLimitInformation,
        SetInformationJobObject, JOBOBJECT_EXTENDED_LIMIT_INFORMATION, JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE,
    };
    unsafe {
        let job: HANDLE = CreateJobObjectW(std::ptr::null(), std::ptr::null());
        if job.is_null() {
            return 0;
        }
        let mut info: JOBOBJECT_EXTENDED_LIMIT_INFORMATION = std::mem::zeroed();
        info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        let ok = SetInformationJobObject(
            job,
            JobObjectExtendedLimitInformation,
            &info as *const JOBOBJECT_EXTENDED_LIMIT_INFORMATION as *const core::ffi::c_void,
            std::mem::size_of::<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>() as u32,
        );
        if ok == 0 || AssignProcessToJobObject(job, child.as_raw_handle() as HANDLE) == 0 {
            CloseHandle(job);
            return 0;
        }
        job as isize
    }
}
