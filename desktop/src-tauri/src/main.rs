// DeskWidgets desktop shell (Windows, Linux, macOS).
//
// Starts `deskctl serve` (Python) as a child process and shows the web UI it serves:
// one frameless window per enabled widget that sits on the desktop, or one normal
// "Dashboard" window. A tray icon controls everything; server-sent events from the
// server raise native notifications and the PM dialog popup.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod server;

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use tauri::menu::{CheckMenuItem, Menu, MenuItem, PredefinedMenuItem};
use tauri::tray::TrayIconBuilder;
use tauri::webview::PageLoadEvent;
use tauri::{AppHandle, Manager, RunEvent, Url, WebviewUrl, WebviewWindowBuilder, WindowEvent, Wry};
use tauri_plugin_autostart::{MacosLauncher, ManagerExt as _};
use tauri_plugin_dialog::{DialogExt, MessageDialogButtons, MessageDialogKind};
use tauri_plugin_notification::NotificationExt;
use tauri_plugin_opener::OpenerExt;
use tauri_plugin_window_state::{AppHandleExt as _, StateFlags};

/// Widgets that get their own desktop window: (id, title, default width, default height).
/// `pmdialog` and `agents` are not here: they are popups opened on server events (`pmdialog`, `agents`).
const WIDGETS: &[(&str, &str, f64, f64)] = &[
    ("audit", "Tasks", 380.0, 520.0),
    ("schedule", "Schedule", 320.0, 360.0),
    ("timer", "Timer", 280.0, 200.0),
    ("notes", "Notes", 320.0, 320.0),
    ("prompt", "Prompt", 380.0, 420.0),
    ("messages", "Messages", 360.0, 360.0),
    ("emulator", "Emulator", 300.0, 560.0),
    ("herdr", "herdr", 280.0, 160.0),
];
const DEFAULT_PORT: u16 = 47615;
const PM_DIALOG: &str = "pmdialog";
/// Popup listing coding agents in other terminal panes that wait for the user (`agents` event).
const AGENTS: &str = "agents";
const DASHBOARD: &str = "dashboard";
const WIDGET_PREFIX: &str = "widget-";
const PYTHON_DOWNLOAD: &str = "https://www.python.org/downloads/";

/// Injected into every page the shell opens. Marks a drag region when the page does not declare
/// one (header), blocks dragging while positions are locked, and tags <html> so the web UI can
/// use a transparent background.
const SHELL_JS: &str = r#"
(function () {
  if (window.__DW_SHELL__) return;
  window.__DW_SHELL__ = true;
  window.__DW_LOCKED = false;
  window.__dwSetLocked = function (v) {
    window.__DW_LOCKED = !!v;
    if (document.documentElement) document.documentElement.classList.toggle('dw-locked', !!v);
  };
  window.addEventListener('mousedown', function (e) {
    if (!window.__DW_LOCKED) return;
    var t = e.target;
    if (t && t.closest && t.closest('[data-tauri-drag-region]')) e.stopImmediatePropagation();
  }, true);
  function mark() {
    if (document.querySelector('[data-tauri-drag-region]')) return;
    var h = document.querySelector('[data-dw-drag], .dw-header, .widget-header, header');
    if (h) h.setAttribute('data-tauri-drag-region', 'deep');
  }
  document.addEventListener('DOMContentLoaded', function () {
    document.documentElement.classList.add('dw-desktop');
    document.documentElement.classList.toggle('dw-locked', !!window.__DW_LOCKED);
    mark();
    new MutationObserver(mark).observe(document.documentElement, { childList: true, subtree: true });
  });
})();
"#;

#[derive(Serialize, Deserialize, Clone, Default)]
#[serde(default, rename_all = "camelCase")]
struct Settings {
    /// Widget windows cannot be moved or resized.
    locked: bool,
    /// Widget windows are hidden (tray "Hide widgets").
    widgets_hidden: bool,
    /// The dashboard window was open when the app quit.
    dashboard: bool,
    /// Last port the server used (keeps the page origin stable).
    port: u16,
}

#[derive(Clone)]
struct TrayItems {
    toggle: MenuItem<Wry>,
    lock: CheckMenuItem<Wry>,
    autostart: CheckMenuItem<Wry>,
}

struct Shell {
    settings: Mutex<Settings>,
    settings_path: PathBuf,
    server: Mutex<Option<server::Server>>,
    python: Mutex<Option<server::Python>>,
    deskctl: Mutex<PathBuf>,
    enabled: Mutex<Vec<String>>,
    tray: Mutex<Option<TrayItems>>,
    quitting: AtomicBool,
}

fn shell(app: &AppHandle) -> Arc<Shell> {
    app.state::<Arc<Shell>>().inner().clone()
}

fn load_settings(path: &Path) -> Settings {
    std::fs::read_to_string(path)
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_default()
}

fn save_settings(sh: &Shell) {
    let s = sh.settings.lock().unwrap().clone();
    if let Some(dir) = sh.settings_path.parent() {
        let _ = std::fs::create_dir_all(dir);
    }
    if let Ok(json) = serde_json::to_string_pretty(&s) {
        let _ = std::fs::write(&sh.settings_path, json);
    }
}

fn update_settings(app: &AppHandle, f: impl FnOnce(&mut Settings)) -> Settings {
    let sh = shell(app);
    let s = {
        let mut g = sh.settings.lock().unwrap();
        f(&mut g);
        g.clone()
    };
    save_settings(&sh);
    s
}

/// (base url, token) of the running server.
fn conn(app: &AppHandle) -> Option<(String, String)> {
    shell(app)
        .server
        .lock()
        .unwrap()
        .as_ref()
        .map(|s| (s.base_url.clone(), s.token.clone()))
}

fn page_url(base: &str, token: &str, widget: Option<&str>) -> Option<Url> {
    let mut url = Url::parse(&format!("{base}/")).ok()?;
    {
        let mut q = url.query_pairs_mut();
        if let Some(w) = widget {
            q.append_pair("widget", w);
        }
        q.append_pair("shell", "desktop");
        q.append_pair("token", token);
    }
    Some(url)
}

fn lock_js(locked: bool) -> String {
    format!("window.__dwSetLocked && window.__dwSetLocked({locked});")
}

fn quitting(app: &AppHandle) -> bool {
    shell(app).quitting.load(Ordering::SeqCst)
}

// ---------------------------------------------------------------------------------------------
// Server lifecycle

fn locate_deskctl(app: &AppHandle) -> PathBuf {
    if let Ok(p) = std::env::var("DESKWIDGETS_DESKCTL") {
        if !p.trim().is_empty() {
            return PathBuf::from(p);
        }
    }
    if let Ok(res) = app.path().resource_dir() {
        let p = res.join("deskctl");
        if p.exists() {
            return p;
        }
    }
    // `cargo tauri dev` from a checkout: desktop/src-tauri/../../deskctl
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("..").join("..").join("deskctl")
}

fn start_server(app: &AppHandle) -> Result<(), String> {
    let sh = shell(app);
    let py = sh
        .python
        .lock()
        .unwrap()
        .clone()
        .ok_or_else(|| "Python 3.9+ was not found".to_string())?;
    let deskctl = sh.deskctl.lock().unwrap().clone();
    if !deskctl.exists() {
        return Err(format!("deskctl not found at {}", deskctl.display()));
    }
    // Stop the old server first so its port can be reused.
    let old = sh.server.lock().unwrap().take();
    if let Some(mut old) = old {
        old.stop();
    }
    let preferred = match sh.settings.lock().unwrap().port {
        0 => DEFAULT_PORT,
        p => p,
    };
    let token_file = server::data_dir().join("desktop-token");
    let srv = server::Server::start(&py, &deskctl, &token_file, preferred)?;
    let port = Url::parse(&srv.base_url).ok().and_then(|u| u.port()).unwrap_or(srv.port);
    *sh.server.lock().unwrap() = Some(srv);
    update_settings(app, |s| s.port = port);
    Ok(())
}

fn stop_server(app: &AppHandle) {
    let server = shell(app).server.lock().unwrap().take();
    if let Some(mut s) = server {
        s.stop();
    }
}

fn boot(app: AppHandle, start_dashboard: bool) {
    let sh = shell(&app);
    let Some(py) = server::find_python() else {
        python_missing(&app);
        return;
    };
    *sh.python.lock().unwrap() = Some(py);
    *sh.deskctl.lock().unwrap() = locate_deskctl(&app);
    if let Err(e) = start_server(&app) {
        error_dialog(
            &app,
            "DeskWidgets could not start",
            &format!("The local server (deskctl serve) did not start.\n\n{e}\n\nUse the tray menu → Restart server to try again."),
        );
        return;
    }
    if start_dashboard {
        update_settings(&app, |s| s.dashboard = true);
    }
    refresh_enabled(&app);
    apply_windows(&app, true);
    if dialog_pending(&app) {
        pm_dialog(&app, true);
    }
    if agents_pending(&app) {
        agents_popup(&app, true);
    }
    spawn_event_thread(&app);
    spawn_monitor(&app);
}

fn restart_server(app: &AppHandle) {
    match start_server(app) {
        Ok(()) => {
            refresh_enabled(app);
            reload_windows(app);
            apply_windows(app, false);
        }
        Err(e) => error_dialog(app, "DeskWidgets could not restart its server", &e),
    }
}

/// Restarts the server when it exits on its own (at most 3 times in 5 minutes).
fn spawn_monitor(app: &AppHandle) {
    let app = app.clone();
    std::thread::spawn(move || {
        let mut restarts: Vec<Instant> = Vec::new();
        loop {
            std::thread::sleep(Duration::from_secs(3));
            if quitting(&app) {
                return;
            }
            let sh = shell(&app);
            let dead = match sh.server.lock().unwrap().as_mut() {
                Some(s) => !s.is_running(),
                None => false,
            };
            if !dead {
                continue;
            }
            restarts.retain(|t| t.elapsed() < Duration::from_secs(300));
            if restarts.len() >= 3 {
                stop_server(&app);
                let _ = app
                    .notification()
                    .builder()
                    .title("DeskWidgets server stopped")
                    .body("The local server keeps exiting. Use the tray menu → Restart server.")
                    .show();
                continue;
            }
            restarts.push(Instant::now());
            if start_server(&app).is_ok() {
                refresh_enabled(&app);
                reload_windows(&app);
            }
        }
    });
}

// ---------------------------------------------------------------------------------------------
// Windows

fn default_enabled() -> Vec<String> {
    WIDGETS
        .iter()
        .map(|w| w.0.to_string())
        .filter(|id| id != "emulator")
        .collect()
}

/// `GET /api/state` → `widgets: [{id, visible, …}]`: the web UI's own list of widgets to show
/// (enabled in config.json and supported on this platform).
fn parse_state_widgets(state: &serde_json::Value) -> Option<Vec<String>> {
    let list = state.get("widgets")?.as_array()?;
    let ids: Vec<String> = list
        .iter()
        .filter(|w| {
            w.get("visible").and_then(|v| v.as_bool()).unwrap_or_else(|| {
                w.get("enabled").and_then(|v| v.as_bool()).unwrap_or(false)
                    && w.get("supported").and_then(|v| v.as_bool()).unwrap_or(true)
            })
        })
        .filter_map(|w| w.get("id").and_then(|v| v.as_str()))
        .map(|s| s.to_ascii_lowercase())
        .collect();
    if list.is_empty() {
        None
    } else {
        Some(ids)
    }
}

/// `GET /api/config` → `widgets` (or `widgets.enabled`): config.json ids, mapped to web widget ids.
fn parse_config_widgets(cfg: &serde_json::Value) -> Option<Vec<String>> {
    let w = cfg.get("widgets")?;
    let list = w.as_array().or_else(|| w.get("enabled").and_then(|e| e.as_array()))?;
    let mut ids = Vec::new();
    for id in list.iter().filter_map(|v| v.as_str()).map(|s| s.to_ascii_lowercase()) {
        match id.as_str() {
            "calendar" => ids.push("schedule".to_string()),
            "prompt" => {
                ids.push("prompt".to_string());
                ids.push("messages".to_string());
            }
            _ => ids.push(id),
        }
    }
    Some(ids)
}

fn refresh_enabled(app: &AppHandle) {
    let Some((base, token)) = conn(app) else { return };
    let list = server::get_json(&base, &token, "/api/state")
        .ok()
        .and_then(|v| parse_state_widgets(&v))
        .or_else(|| {
            server::get_json(&base, &token, "/api/config")
                .ok()
                .and_then(|v| parse_config_widgets(&v))
        })
        .unwrap_or_else(default_enabled);
    *shell(app).enabled.lock().unwrap() = list;
}

/// `GET /api/dialog` → `{dialog: {...} | null}`: is a PM permission / question popup pending?
fn dialog_pending(app: &AppHandle) -> bool {
    let Some((base, token)) = conn(app) else { return false };
    server::get_json(&base, &token, "/api/dialog")
        .map(|v| v.get("dialog").map(|d| d.is_object()).unwrap_or(false))
        .unwrap_or(false)
}

/// True when an agent waits for the user and its popup was not dismissed (and detection is on).
fn agents_pending(app: &AppHandle) -> bool {
    let Some((base, token)) = conn(app) else { return false };
    server::get_json(&base, &token, "/api/agents")
        .map(|v| {
            let on = v
                .get("settings")
                .and_then(|s| s.get("enabled"))
                .and_then(|e| e.as_bool())
                .unwrap_or(true);
            on && v
                .get("alerts")
                .and_then(|a| a.as_array())
                .map(|a| {
                    a.iter()
                        .any(|x| !x.get("dismissed").and_then(|d| d.as_bool()).unwrap_or(false))
                })
                .unwrap_or(false)
        })
        .unwrap_or(false)
}

/// Brings the windows in line with the enabled widgets and the settings.
fn apply_windows(app: &AppHandle, include_dashboard: bool) {
    let sh = shell(app);
    let settings = sh.settings.lock().unwrap().clone();
    let enabled = sh.enabled.lock().unwrap().clone();
    let Some((base, token)) = conn(app) else { return };
    let mut slot = 0usize;
    for (id, title, w, h) in WIDGETS {
        let label = format!("{WIDGET_PREFIX}{id}");
        let is_enabled = enabled.iter().any(|e| e == id);
        let want = is_enabled && !settings.widgets_hidden;
        match app.get_webview_window(&label) {
            Some(win) if want => {
                let _ = win.show();
            }
            Some(win) if !is_enabled => {
                let _ = win.destroy();
            }
            Some(win) => {
                let _ = win.hide();
            }
            None if want => {
                if let Err(e) = create_widget(app, id, title, *w, *h, slot, &base, &token, settings.locked) {
                    eprintln!("deskwidgets: cannot open widget {id}: {e}");
                }
            }
            None => {}
        }
        if is_enabled {
            slot += 1;
        }
    }
    if include_dashboard && settings.dashboard {
        open_dashboard(app);
    }
    update_tray(app);
}

#[allow(clippy::too_many_arguments)]
fn create_widget(
    app: &AppHandle,
    id: &str,
    title: &str,
    width: f64,
    height: f64,
    slot: usize,
    base: &str,
    token: &str,
    locked: bool,
) -> Result<(), String> {
    let url = page_url(base, token, Some(id)).ok_or("bad server url")?;
    // First run: three columns from the top-left. Saved positions are restored by the
    // window-state plugin when the window is ready.
    let x = 40.0 + (slot % 3) as f64 * 400.0;
    let y = 60.0 + (slot / 3) as f64 * 380.0;
    let sh = shell(app);
    let win = WebviewWindowBuilder::new(app, format!("{WIDGET_PREFIX}{id}"), WebviewUrl::External(url))
        .title(format!("DeskWidgets - {title}"))
        .inner_size(width, height)
        .min_inner_size(180.0, 100.0)
        .position(x, y)
        .decorations(false)
        .transparent(true)
        .shadow(false)
        .skip_taskbar(true)
        .always_on_top(false)
        .always_on_bottom(true)
        .maximizable(false)
        .minimizable(false)
        .resizable(!locked)
        .focused(false)
        .initialization_script(SHELL_JS)
        .on_page_load(move |w, p| {
            if matches!(p.event(), PageLoadEvent::Finished) {
                let locked = sh.settings.lock().unwrap().locked;
                let _ = w.eval(lock_js(locked));
            }
        })
        .build()
        .map_err(|e| e.to_string())?;
    let w2 = win.clone();
    win.on_window_event(move |e| {
        // Alt+F4 & co. hide a widget instead of destroying it; the tray brings it back.
        if let WindowEvent::CloseRequested { api, .. } = e {
            if !quitting(w2.app_handle()) {
                api.prevent_close();
                let _ = w2.hide();
            }
        }
    });
    Ok(())
}

fn open_dashboard(app: &AppHandle) {
    update_settings(app, |s| s.dashboard = true);
    if let Some(w) = app.get_webview_window(DASHBOARD) {
        let _ = w.show();
        let _ = w.unminimize();
        let _ = w.set_focus();
        return;
    }
    let Some((base, token)) = conn(app) else { return };
    let Some(url) = page_url(&base, &token, None) else { return };
    let built = WebviewWindowBuilder::new(app, DASHBOARD, WebviewUrl::External(url))
        .title("DeskWidgets")
        .inner_size(1100.0, 760.0)
        .min_inner_size(640.0, 480.0)
        .center()
        .focused(true)
        .initialization_script(SHELL_JS)
        .build();
    match built {
        Ok(win) => {
            let handle = app.clone();
            win.on_window_event(move |e| {
                if let WindowEvent::CloseRequested { .. } = e {
                    if !quitting(&handle) {
                        update_settings(&handle, |s| s.dashboard = false);
                    }
                }
            });
            let _ = win.set_focus();
        }
        Err(e) => eprintln!("deskwidgets: cannot open dashboard: {e}"),
    }
}

/// Popup for the PM permission / question dialog. Always on top and focused.
fn pm_dialog(app: &AppHandle, open: bool) {
    popup(app, PM_DIALOG, "DeskWidgets - PM needs you", 480.0, 380.0, open);
}

fn agents_popup(app: &AppHandle, open: bool) {
    popup(app, AGENTS, "DeskWidgets - Agent needs you", 440.0, 360.0, open);
}

/// Shows (or hides) a frameless always-on-top popup window with one widget page (`?widget=<label>`).
fn popup(app: &AppHandle, label: &str, title: &str, width: f64, height: f64, open: bool) {
    if let Some(w) = app.get_webview_window(label) {
        if open {
            let _ = w.show();
            let _ = w.unminimize();
            let _ = w.set_always_on_top(true);
            let _ = w.set_focus();
        } else {
            let _ = w.hide();
        }
        return;
    }
    if !open {
        return;
    }
    let Some((base, token)) = conn(app) else { return };
    let Some(url) = page_url(&base, &token, Some(label)) else { return };
    let built = WebviewWindowBuilder::new(app, label, WebviewUrl::External(url))
        .title(title)
        .inner_size(width, height)
        .min_inner_size(320.0, 200.0)
        .center()
        .decorations(false)
        .transparent(true)
        .always_on_top(true)
        .skip_taskbar(false)
        .focused(true)
        .initialization_script(SHELL_JS)
        .build();
    match built {
        Ok(win) => {
            let w2 = win.clone();
            win.on_window_event(move |e| {
                if let WindowEvent::CloseRequested { api, .. } = e {
                    if !quitting(w2.app_handle()) {
                        api.prevent_close();
                        let _ = w2.hide();
                    }
                }
            });
            let _ = win.set_focus();
        }
        Err(e) => eprintln!("deskwidgets: cannot open popup {label}: {e}"),
    }
}

/// Points every open window at the (new) server after a restart.
fn reload_windows(app: &AppHandle) {
    let Some((base, token)) = conn(app) else { return };
    for (label, w) in app.webview_windows() {
        let widget = if label == DASHBOARD {
            None
        } else if label == PM_DIALOG || label == AGENTS {
            Some(label.to_string())
        } else if let Some(id) = label.strip_prefix(WIDGET_PREFIX) {
            Some(id.to_string())
        } else {
            continue;
        };
        if let Some(url) = page_url(&base, &token, widget.as_deref()) {
            let _ = w.navigate(url);
        }
    }
}

fn set_widgets_hidden(app: &AppHandle, hidden: bool) {
    update_settings(app, |s| s.widgets_hidden = hidden);
    apply_windows(app, false);
}

fn toggle_lock(app: &AppHandle) {
    let s = update_settings(app, |s| s.locked = !s.locked);
    for (label, w) in app.webview_windows() {
        if label.starts_with(WIDGET_PREFIX) {
            let _ = w.set_resizable(!s.locked);
            let _ = w.eval(lock_js(s.locked));
        }
    }
    update_tray(app);
}

fn toggle_autostart(app: &AppHandle) {
    let al = app.autolaunch();
    let on = al.is_enabled().unwrap_or(false);
    let res = if on { al.disable() } else { al.enable() };
    if let Err(e) = res {
        error_dialog(app, "Start at login", &format!("Could not change the login item: {e}"));
    }
    update_tray(app);
}

// ---------------------------------------------------------------------------------------------
// Events from the server

fn spawn_event_thread(app: &AppHandle) {
    let app = app.clone();
    std::thread::spawn(move || loop {
        if quitting(&app) {
            return;
        }
        if let Some((base, token)) = conn(&app) {
            let a = app.clone();
            let keep_going = || !quitting(&a);
            let on_event = |name: &str, data: serde_json::Value| handle_event(&a, name, &data);
            let _ = server::read_events(&base, &token, &keep_going, &on_event);
        }
        std::thread::sleep(Duration::from_secs(2));
    });
}

fn handle_event(app: &AppHandle, name: &str, data: &serde_json::Value) {
    match name {
        // On macOS and Linux deskctl already shows the notification itself (osascript /
        // notify-send); on Windows that is left to this shell.
        "notify" if cfg!(windows) => {
            let title = data.get("title").and_then(|v| v.as_str()).unwrap_or("DeskWidgets");
            let mut body = data.get("body").and_then(|v| v.as_str()).unwrap_or("").to_string();
            if let Some(url) = data.get("url").and_then(|v| v.as_str()) {
                if !url.is_empty() {
                    body = if body.is_empty() { url.to_string() } else { format!("{body}\n{url}") };
                }
            }
            let _ = app.notification().builder().title(title).body(body).show();
        }
        "pmdialog" => {
            let open = data.get("open").and_then(|v| v.as_bool()).unwrap_or(true);
            pm_dialog(app, open);
        }
        // `agents` {open, count}: the list of agents waiting for the user changed.
        "agents" => {
            let open = data.get("open").and_then(|v| v.as_bool()).unwrap_or(true);
            agents_popup(app, open && agents_pending(app));
        }
        "config" => {
            refresh_enabled(app);
            apply_windows(app, false);
        }
        // `change` {topics: [...]}: a data file changed. Topics: audit, config, messages, history,
        // dialog, timer, schedule, agents. The pages refresh themselves; the shell only reacts to
        // config (which widgets exist) and dialog (PM popup); the agent popup follows `agents`.
        "change" => {
            let topics: Vec<&str> = data
                .get("topics")
                .and_then(|t| t.as_array())
                .map(|a| a.iter().filter_map(|v| v.as_str()).collect())
                .unwrap_or_default();
            if topics.contains(&"config") {
                refresh_enabled(app);
                apply_windows(app, false);
            }
            if topics.contains(&"dialog") {
                pm_dialog(app, dialog_pending(app));
            }
        }
        _ => {}
    }
}

// ---------------------------------------------------------------------------------------------
// Tray, dialogs, quit

fn build_tray(app: &AppHandle) -> tauri::Result<()> {
    let s = shell(app).settings.lock().unwrap().clone();
    let toggle = MenuItem::with_id(
        app,
        "toggle",
        if s.widgets_hidden { "Show widgets" } else { "Hide widgets" },
        true,
        None::<&str>,
    )?;
    let dashboard = MenuItem::with_id(app, "dashboard", "Open dashboard", true, None::<&str>)?;
    let lock = CheckMenuItem::with_id(app, "lock", "Lock widget positions", true, s.locked, None::<&str>)?;
    let autostart_on = app.autolaunch().is_enabled().unwrap_or(false);
    let autostart = CheckMenuItem::with_id(app, "autostart", "Start at login", true, autostart_on, None::<&str>)?;
    let data = MenuItem::with_id(app, "data", "Open data folder", true, None::<&str>)?;
    let restart = MenuItem::with_id(app, "restart", "Restart server", true, None::<&str>)?;
    let quit = MenuItem::with_id(app, "quit", "Quit DeskWidgets", true, None::<&str>)?;
    let sep1 = PredefinedMenuItem::separator(app)?;
    let sep2 = PredefinedMenuItem::separator(app)?;
    let menu = Menu::with_items(
        app,
        &[&toggle, &dashboard, &sep1, &lock, &autostart, &data, &restart, &sep2, &quit],
    )?;
    *shell(app).tray.lock().unwrap() = Some(TrayItems {
        toggle: toggle.clone(),
        lock: lock.clone(),
        autostart: autostart.clone(),
    });
    let mut tray = TrayIconBuilder::with_id("deskwidgets")
        .menu(&menu)
        .tooltip("DeskWidgets")
        .show_menu_on_left_click(true)
        .on_menu_event(|app, event| on_menu(app, event.id().0.as_str()));
    if let Some(icon) = app.default_window_icon() {
        tray = tray.icon(icon.clone());
    }
    tray.build(app)?;
    Ok(())
}

fn update_tray(app: &AppHandle) {
    let sh = shell(app);
    let s = sh.settings.lock().unwrap().clone();
    let autostart_on = app.autolaunch().is_enabled().unwrap_or(false);
    // Clone the items first: set_text/set_checked hop to the main thread, which may itself be
    // waiting for this mutex (menu handler), so never call them while holding it.
    let items = sh.tray.lock().unwrap().clone();
    if let Some(t) = items {
        let _ = t.toggle.set_text(if s.widgets_hidden { "Show widgets" } else { "Hide widgets" });
        let _ = t.lock.set_checked(s.locked);
        let _ = t.autostart.set_checked(autostart_on);
    }
}

/// Menu handlers run on the main thread; window work goes to a worker thread so window
/// creation never blocks the event loop (WebView2 deadlock on Windows).
fn on_menu(app: &AppHandle, id: &str) {
    let app = app.clone();
    match id {
        "toggle" => {
            std::thread::spawn(move || {
                let hidden = shell(&app).settings.lock().unwrap().widgets_hidden;
                set_widgets_hidden(&app, !hidden);
            });
        }
        "dashboard" => {
            std::thread::spawn(move || open_dashboard(&app));
        }
        "lock" => toggle_lock(&app),
        "autostart" => toggle_autostart(&app),
        "data" => {
            let dir = server::data_dir();
            let _ = std::fs::create_dir_all(&dir);
            let _ = app.opener().open_path(dir.to_string_lossy().to_string(), None::<&str>);
        }
        "restart" => {
            std::thread::spawn(move || restart_server(&app));
        }
        "quit" => quit(&app),
        _ => {}
    }
}

fn error_dialog(app: &AppHandle, title: &str, message: &str) {
    app.dialog()
        .message(message.to_string())
        .title(title.to_string())
        .kind(MessageDialogKind::Error)
        .show(|_| {});
}

/// Runs on a worker thread (blocking dialog).
fn python_missing(app: &AppHandle) {
    let hint = if cfg!(windows) {
        "Install Python from python.org and tick \"Add python.exe to PATH\" in the installer."
    } else if cfg!(target_os = "macos") {
        "Install Python from python.org or run: xcode-select --install"
    } else {
        "Install it with your package manager, e.g. sudo apt install python3"
    };
    let download = app
        .dialog()
        .message(format!(
            "DeskWidgets needs Python 3.9 or newer to run its local server (deskctl).\n\n{hint}\n\nThen start DeskWidgets again."
        ))
        .title("Python not found")
        .kind(MessageDialogKind::Error)
        .buttons(MessageDialogButtons::OkCancelCustom("Download Python".to_string(), "Quit".to_string()))
        .blocking_show();
    if download {
        let _ = app.opener().open_url(PYTHON_DOWNLOAD, None::<&str>);
    }
    quit(app);
}

fn quit(app: &AppHandle) {
    shell(app).quitting.store(true, Ordering::SeqCst);
    let _ = app.save_window_state(StateFlags::POSITION | StateFlags::SIZE);
    stop_server(app);
    app.exit(0);
}

fn main() {
    let start_dashboard = std::env::args().any(|a| a == "--dashboard");
    let app = tauri::Builder::default()
        // Must be first: a second launch only brings the running instance forward.
        .plugin(tauri_plugin_single_instance::init(|app, args, _cwd| {
            let app = app.clone();
            let dashboard = args.iter().any(|a| a == "--dashboard");
            std::thread::spawn(move || {
                if dashboard {
                    open_dashboard(&app);
                } else {
                    set_widgets_hidden(&app, false);
                }
            });
        }))
        .plugin(tauri_plugin_autostart::init(MacosLauncher::LaunchAgent, None))
        .plugin(tauri_plugin_notification::init())
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_opener::init())
        .plugin(
            tauri_plugin_window_state::Builder::default()
                .with_state_flags(StateFlags::POSITION | StateFlags::SIZE)
                .with_denylist(&[PM_DIALOG, AGENTS])
                .build(),
        )
        .setup(move |app| {
            #[cfg(target_os = "macos")]
            app.set_activation_policy(tauri::ActivationPolicy::Accessory);
            let settings_path = app.path().app_config_dir()?.join("desktop-settings.json");
            let sh = Arc::new(Shell {
                settings: Mutex::new(load_settings(&settings_path)),
                settings_path,
                server: Mutex::new(None),
                python: Mutex::new(None),
                deskctl: Mutex::new(PathBuf::new()),
                enabled: Mutex::new(Vec::new()),
                tray: Mutex::new(None),
                quitting: AtomicBool::new(false),
            });
            app.manage(sh);
            build_tray(app.handle())?;
            let handle = app.handle().clone();
            std::thread::spawn(move || boot(handle, start_dashboard));
            Ok(())
        })
        .build(tauri::generate_context!())
        .expect("error while building DeskWidgets");

    app.run(|app, event| match event {
        // Closing the last window keeps the tray app running; only Quit (or app.exit) ends it.
        RunEvent::ExitRequested { api, code, .. } => {
            if code.is_none() && !quitting(app) {
                api.prevent_exit();
            }
        }
        RunEvent::Exit => {
            shell(app).quitting.store(true, Ordering::SeqCst);
            stop_server(app);
        }
        _ => {}
    });
}
