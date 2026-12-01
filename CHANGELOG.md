# Changelog

## 0.2.0 — 2026-12-01

First public release.

### Windows & Linux desktop app, web UI, releases

- Desktop app for Windows, Linux and macOS (`desktop/`, Tauri v2). It runs the bundled `deskctl serve` in the
  background (Python 3.9+ required; a dialog links to python.org when it is missing) and shows one frameless window
  per enabled widget on the desktop, or a single Dashboard window. Positions and sizes are remembered.
- Tray menu: show/hide widgets, open dashboard, lock widget positions, start at login, open data folder, restart
  server, quit. Single instance; the background server is stopped on quit and when the app crashes (job object on
  Windows, process group + watchdog on macOS/Linux).
- PM permission / question popup as an always-on-top window, native notifications on Windows.
- Web UI served by `deskctl serve` (localhost only, per-run token), shared by the desktop app and any browser.
- GitHub Releases: `.msi` and `-setup.exe` (Windows), `.AppImage` and `.deb` (Linux), `.dmg` (desktop app for macOS)
  and `DeskWidgets-macOS.zip` (native SwiftUI app), built by GitHub Actions into a draft release. CI runs the Python
  tests on Linux/Windows/macOS, `cargo check` for the desktop app and `build.sh` for the native app.
- `install.sh` also supports Linux (CLI, skill, config and hooks; `--cli-only` on macOS), and the new `install.ps1`
  does the same on Windows (`deskctl.cmd` in `%LOCALAPPDATA%\DeskWidgets\bin` on the user PATH, skill, optional hooks
  merged with a backup, `-Uninstall`).
- README rewritten: downloads per OS, installation steps (SmartScreen / Gatekeeper), quick start, Claude Code setup,
  backends per OS, privacy, building from source, FAQ.

### macOS app, CLI and Claude Code integration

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
