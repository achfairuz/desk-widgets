# Changelog

## 0.3.0 — unreleased

Cross-platform web UI.

- `deskctl serve`: local web dashboard (all widgets) and single-widget pages (`/?widget=<id>`) for any browser
  and for the desktop shell on Windows/Linux. Stdlib HTTP server bound to localhost, per-session token,
  Host/Origin checks, Server-Sent Events for live updates.
- `deskctl` is now a Python program (3.9+, standard library only) instead of bash with embedded Python. Commands,
  arguments, output and data files are unchanged; it runs on macOS, Linux and Windows (`python deskctl …` or
  `deskctl.cmd`). Exit codes are now 0 after a successful `audit done` / `audit cancel` (was 1 in some cases).
- Data folder per OS when `DESKWIDGETS_HOME` is not set: Linux `$XDG_DATA_HOME/deskwidgets`, Windows
  `%APPDATA%\DeskWidgets` (macOS unchanged).
- New terminal backend `clipboard` (copy the prompt, paste it yourself); `tmux` runs through `wsl` on Windows.
- Shared state files for the web UI: `timer-state.json` (written with every timer command) and `schedule.json`
  (local copy of every calendar command; the macOS app still writes to Calendar).
- `tests/` with stdlib `unittest` (server auth, Host/Origin checks, endpoints, SSE, per-OS paths, CLI).

## 0.2.0 — 2026-12-01

First public release.

- Terminal backends selectable in `config.json` (`terminal.backend`): `herdr`, `tmux`, and `terminal`
  (Terminal.app / iTerm2 via AppleScript). Multiline text and image paths are passed without shell
  quoting (stdin / argv), with bracketed paste for multiline prompts.
- `deskctl reply` for backends that cannot read the screen; replies show up in the Prompt widget and
  as notifications.
- Claude Code hooks (`deskctl hook`) for PM permission / question popups on any backend, filtered to
  the PM session (`DESKWIDGETS_ROLE=pm` or `pm.cwd`).
- Per-user config: enabled widgets (disabled widgets do not poll), prompt templates and prefix,
  calendar name, emulator adb path / device, optional wallpaper folder, multi-org repos for PR chips.
- `deskctl config` subcommands: `show`, `get`, `set`, `unset`, `set-backend`, `enable-widget`,
  `disable-widget`, `add-template`, `remove-template`, `add-repo --owner`, `remove-repo`, `migrate`.
- `DESKWIDGETS_HOME` to point the app and `deskctl` at another data folder.
- `install.sh` / `uninstall.sh`, Claude Code skill (`skills/deskwidgets`), example hooks and CLAUDE.md snippet.
- Bundle id is configurable at build time (`DESKWIDGETS_BUNDLE_ID`); an existing install keeps its id.
- `DeskWidgets --selftest …` runs headless checks (config, PR links, backend commands, hook popups).

## 0.1.0

Private version: audit task widget, schedule (EventKit), timer, daily notes, Prompt widget for a
herdr-hosted PM session, PM permission popup, herdr and emulator mirror widgets, `deskctl notify`.
