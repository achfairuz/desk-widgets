# DeskWidgets desktop app (Tauri v2)

Cross-platform shell for Windows, Linux and macOS. It does not ship its own frontend: on start it

1. finds Python 3.9+ (`DESKWIDGETS_PYTHON`, else `py -3` / `python` / `python3`), and shows a dialog with a
   download link when there is none,
2. runs `python -u deskctl serve --host 127.0.0.1 --port <port> --token-file <data dir>/desktop-token`
   as a child process and waits for the `DESKWIDGETS_READY http://127.0.0.1:<port>` line,
3. reads the widgets to show from `GET /api/state` (`widgets[].visible`, fallback `GET /api/config`) and opens
   one frameless window per widget (`/?widget=<id>&shell=desktop&token=…`), or a normal **Dashboard** window
   (`/?shell=desktop&token=…`),
4. listens to `GET /api/events` (SSE):
   - `change` with topic `config` → re-read the widgets; topic `dialog` → `GET /api/dialog` and show or hide
     the always-on-top PM popup (`/?widget=pmdialog`); a `pmdialog` event `{open}` does the same,
   - `notify` `{title, body}` → native notification (Windows only; on macOS/Linux `deskctl` already
     notifies through osascript / notify-send).

The child server is stopped on Quit; if the app crashes, a Windows job object (`KILL_ON_JOB_CLOSE`) or,
on macOS/Linux, a process group plus a small watchdog stops it too.

## Layout

| Path | What |
|---|---|
| `src-tauri/src/main.rs` | windows, tray, events, settings |
| `src-tauri/src/server.rs` | Python discovery, child process, HTTP + SSE client |
| `src-tauri/tauri.conf.json` | bundle config; bundles `../../deskctl`, `../../deskwidgets/`, `../../web/`, `../../skills/`, `../../examples/` as resources |
| `src-tauri/capabilities/default.json` | lets pages from `http://127.0.0.1:*` drag their own window, nothing else |
| `splash/` | placeholder `frontendDist` (the windows load the local server instead) |
| `assets/icon.svg` | icon source; `npm run icons` regenerates `src-tauri/icons/` |

## Notes for the web UI

- Mark the draggable header with `data-tauri-drag-region` (the shell falls back to the first
  `[data-dw-drag]`, `.dw-header`, `.widget-header` or `header` element).
- The shell adds the classes `dw-desktop` (and `dw-locked` while positions are locked) to `<html>` and
  passes `shell=desktop` in the URL, so the page can use a transparent background.
- The token is passed once as `?token=`; pages should keep it (e.g. `sessionStorage`) and send it as
  `X-DeskWidgets-Token`.

## Develop

Needs Rust (stable), Node 18+, Python 3.9+, and on Linux
`libwebkit2gtk-4.1-dev libappindicator3-dev librsvg2-dev patchelf`. The repository must contain `deskwidgets/` and `web/` (the Python package and web UI of `deskctl serve`).

```bash
cd desktop
npm install
npm run dev        # debug build; uses ../deskctl from the checkout
npm run build      # installers in src-tauri/target/release/bundle/
```

Environment overrides: `DESKWIDGETS_HOME` (data folder), `DESKWIDGETS_PYTHON` (interpreter),
`DESKWIDGETS_DESKCTL` (script path). Start with `--dashboard` to open the dashboard window.
Settings of the shell itself (lock, hidden, dashboard, last port) live in `desktop-settings.json` in the
app config folder; window positions in `.window-state.json` next to it.
