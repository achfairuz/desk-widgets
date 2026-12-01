# Changelog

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
