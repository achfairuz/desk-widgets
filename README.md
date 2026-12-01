# DeskWidgets

Desktop widgets for macOS that sit on your wallpaper and keep a **Claude Code "PM" session** and you in sync:
a task board the PM updates through a CLI, today's schedule, a timer, daily notes, and a prompt box that sends
text and screenshots straight into the PM's terminal — with popups when the PM needs your permission or an answer.

Built with SwiftUI, no Xcode project: `build.sh` compiles `Sources/*.swift` with `swiftc`.
**Platform:** the desktop widget app is macOS 14+ (SwiftUI/AppKit, EventKit). On every OS (macOS, Linux, Windows)
`deskctl serve` gives the same widgets as a local web UI (see [Web UI](#web-ui-all-platforms)); the `deskctl` CLI,
the Claude Code skill and the hooks are plain Python (3.9+, stdlib only)/Markdown/JSON.

Note: the widget UI labels are currently in Indonesian.

> **Screenshot:** _placeholder — add `docs/screenshot.png` and replace this line with_ `![DeskWidgets](docs/screenshot.png)`.

## Features

| Widget | What it does |
|---|---|
| **Audit** (`audit`) | Task list with status *belum → berjalan → review → revisi → selesai / dibatalkan*, priorities, estimates, PR chips (`app #12`) that open GitHub. Updated by `deskctl audit …`. |
| **Calendar** (`calendar`) | Month view; days with task activity get a dot. |
| **Schedule** (`schedule`) | Today's events from macOS Calendar (EventKit). `deskctl` creates blocks in a calendar named `Audit UI` (configurable). |
| **Timer** (`timer`) | Countdown, started by `deskctl audit start` / `deskctl timer`. |
| **Notes** (`notes`) | One note file per day. |
| **Prompt** (`prompt`) | Send instructions (and pasted/dropped images) to the PM session, quick-action chips, reply history, notifications when the PM answers, reply popup with buttons for numbered choices. |
| **PM dialog** (`pmDialog`) | Floating popup when the PM session asks for permission or asks a question. Buttons forward *your* click; nothing is ever answered automatically. |
| **herdr** (`herdr`) | Opens/focuses herdr in Terminal (only with the herdr backend). |
| **Emulator** (`emulator`) | Live mirror of an Android emulator via `adb` (off by default). |

Themes: Pastel, Anime, Comic (menu bar ☁︎ → Tema).

## Requirements

- macOS 14 (Sonoma) or newer
- Xcode Command Line Tools (`xcode-select --install`) — provides `swiftc` and `python3`
- One way to reach your PM session: herdr, `tmux`, or Terminal.app / iTerm2
- Optional: Android SDK platform-tools (`adb`) for the emulator widget

## Install

```bash
git clone https://github.com/achfairuz/desk-widgets.git
cd desk-widgets
./install.sh
```

`install.sh` will:

1. build `DeskWidgets.app` and copy it to `/Applications` (or `~/Applications`),
2. link `deskctl` to `~/.local/bin/deskctl`,
3. copy the Claude Code skill to `~/.claude/skills/deskwidgets/`,
4. create `config.json` interactively (backend, target, repos, PM folder),
5. offer to merge the PM hooks into `~/.claude/settings.json` (backup first, other hooks untouched).

Non-interactive: `./install.sh --yes --backend tmux --target pm:0.0 --repo my-org/my-app:app --pm-cwd ~/work/pm --hooks`.
Remove with `./uninstall.sh` (add `--purge` to also delete your data).

Build only: `./build.sh` → `build/DeskWidgets.app`. The bundle id defaults to `io.github.deskwidgets.DeskWidgets`;
override with `DESKWIDGETS_BUNDLE_ID=…`. If a DeskWidgets.app is already installed, its bundle id is reused so
Calendar/Notification permissions and window positions survive upgrades.

## Web UI (all platforms)

```bash
deskctl serve --open                 # dashboard in your browser (Linux/macOS)
python deskctl serve --open          # Windows (or: deskctl.cmd serve --open)
```

`deskctl serve [--host 127.0.0.1] [--port 47823] [--open] [--token-file PATH]` starts a small HTTP server (Python
standard library) on this computer only and prints `DESKWIDGETS_READY http://127.0.0.1:<port>` when it is ready.

- `/` shows every enabled widget (task board with filters and detail popup, PR chips, status buttons, schedule, timer,
  notes with date history, prompt box with templates and pasted/dropped images, PM messages and replies, PM
  permission/question popups). `/?widget=<id>` shows one widget (`audit`, `schedule`, `timer`, `notes`, `prompt`,
  `pmdialog`, `messages`) for a separate small window. Light/dark mode, English UI with Indonesian available.
- It reads and writes the same files as the macOS app, so the app and a browser can be used side by side.
- Security: a random token per run is written to `serve-token` in the data folder (or `--token-file`). Open the UI
  once as `http://127.0.0.1:<port>/?token=<token>` (`--open` does this); the page keeps it for that tab. Every API
  call needs the token, the `Host` header must be this server and foreign browser origins are refused.
- Updates are pushed with Server-Sent Events (`/api/events`); desktop notifications use `osascript` (macOS, when the
  app is not running) or `notify-send` (Linux), and are sent to the page as `notify` events (used by the desktop
  shell on Windows).
- Schedule: the web UI shows `schedule.json`, a local copy of every block `deskctl` creates. On macOS the app still
  writes the same blocks to Calendar.

Data folder when `DESKWIDGETS_HOME` is not set: macOS `~/Library/Application Support/DeskWidgets`, Linux
`$XDG_DATA_HOME/deskwidgets` (default `~/.local/share/deskwidgets`), Windows `%APPDATA%\DeskWidgets`.

## Configuration

Everything lives in `~/Library/Application Support/DeskWidgets/config.json` (or `$DESKWIDGETS_HOME/config.json`).
Edit it with `deskctl config …`, or via menu bar ☁︎ → *Pengaturan (config.json)…*. The app reloads it within
two seconds. Full example: [`examples/config.example.json`](examples/config.example.json).

```bash
deskctl config show
deskctl config set-backend tmux pm:0.0                 # or: herdr w1:p2 | terminal "" --app iTerm2
deskctl config add-repo my-org/my-app app              # PR chip "app #12" -> github.com/my-org/my-app/pull/12
deskctl config add-repo website web --owner another-org   # repos can live in different orgs
deskctl config default-repo my-app                     # a bare "#12" means my-app#12
deskctl config disable-widget emulator                 # hidden and no polling (no adb calls)
deskctl config enable-widget emulator
deskctl config add-template "Deploy" "please deploy to staging"
deskctl config remove-template "Buka PR"
deskctl config set prompt.prefix "[Widget #{item}]"    # prefix of messages sent from the widget
deskctl config set calendar.name "Work"
deskctl config set emulator.adbPath ~/Library/Android/sdk/platform-tools/adb
deskctl config set theme.wallpaperDir ~/Pictures/Wallpaper   # optional: pastel-cute.png, anime-dusk-wallpaper.png, comic-wallpaper.png
deskctl config set pm.cwd '["~/work/pm"]'
```

| Key | Default | Meaning |
|---|---|---|
| `terminal.backend` | detected: herdr → tmux → terminal (Linux/Windows: tmux → clipboard) | How the widget talks to the PM session |
| `terminal.target` | empty | herdr pane/agent, tmux `session:window.pane`, or Terminal `""` / `"<window>:<tab>"` / `"/dev/ttys003"` |
| `terminal.app` | `Terminal` | `Terminal` or `iTerm2` (terminal backend; tmux: app to bring forward) |
| `terminal.herdrPath`, `terminal.herdrSocket`, `terminal.tmuxPath` | auto | Binary/socket overrides |
| `widgets.enabled` | all except `emulator` | Active widgets |
| `prompt.prefix` | `[Widget Audit #{item}]` | `{item}` = task id; without a task the ` #{item}` part is dropped |
| `prompt.templates` | Status?, Mulai item ini, Tandai selesai, Buka PR, Merge aja | Quick-action chips `{label, text}` |
| `repos`, `default`, `org` | none | PR chips; each repo `{owner, name, label}` |
| `pm.cwd`, `pm.acceptAllSessions`, `pm.hookPopups` | `[]`, `false`, `auto` | Which sessions may raise popups via hooks (see below) |
| `calendar.name` | `Audit UI` | Calendar used for task blocks (`· Review`, `· Revisi` variants too) |
| `emulator.adbPath`, `emulator.device`, `emulator.avd` | auto | Emulator widget |
| `theme.wallpaperDir` | none | Folder with theme wallpapers; empty = wallpaper is never changed |

**Upgrading from the private version:** an old `config.json` (only `org`/`default`/`repos`) keeps working: the
backend stays `herdr`, the target is read from the old `prompt.target` setting, and all widgets stay on except the
ones you had switched off. Run `deskctl config migrate --target <pane>` once to write the new format (a backup is
made next to the file).

## Terminal backends

| Backend | Send prompt | Read screen (status, replies, dialogs) | Answer dialogs from popup |
|---|---|---|---|
| `herdr` | `herdr agent prompt` | yes (`herdr pane read`) | yes (`send-keys` / `send-text`) |
| `tmux` | `load-buffer` + `paste-buffer -p` (bracketed paste) + `Enter` | yes (`capture-pane`) | yes (`send-keys`) |
| `terminal` | AppleScript `do script` (Terminal) / `write text` (iTerm2) | no — use `deskctl reply` + hooks | iTerm2: yes; Terminal.app: shows instructions + *Open terminal* |
| `clipboard` | copies the prompt to the clipboard (`pbcopy`, `wl-copy`, `xclip`/`xsel`, `clip.exe`) and notifies you to paste it | no — use `deskctl reply` + hooks | no (web UI only; not used by the macOS app) |

On Windows the `tmux` backend runs `wsl tmux …`, so the PM session can live in tmux inside WSL.

Text is never put through a shell: tmux gets it on stdin, AppleScript gets it as an `argv` item, herdr as a
process argument. Multiline prompts are sent as a bracketed paste so newlines do not submit early. Images are sent
as `[gambar] /path/to/file.png` lines; Claude Code reads the file.

With the `terminal` backend the widget cannot see the PM's answer, so the PM sends it with
`deskctl reply "<text>" --item <id>` (the skill tells it to). Replies also work on the other backends.

## PM popups with Claude Code hooks

On herdr and tmux the widget reads the PM screen and shows permission/question dialogs by itself. For Terminal.app /
iTerm2 (or to force hook-based popups everywhere with `pm.hookPopups = "always"`), install the hooks from
[`examples/claude-settings.hooks.json`](examples/claude-settings.hooks.json) (`install.sh --hooks` merges them):

- `Notification` → `deskctl hook` writes `pm-hook-event.json`; the app shows a modal popup
  (permission prompt or "waiting for input" with a reply box).
- `Stop`, `UserPromptSubmit`, `PostToolUse` → `deskctl hook --clear` closes it once the session moves on.

Only the PM session may raise popups. A hook event is accepted when `DESKWIDGETS_ROLE=pm` is set in the PM's
environment (any other value rejects it), or when its `cwd` is inside one of `pm.cwd`, or when
`pm.acceptAllSessions` is `true`. Rejected events are logged to `hook.log` in the data folder. The hook prints
nothing and always exits 0, so it cannot disturb Claude Code.

## Claude Code skill

`skills/deskwidgets/SKILL.md` teaches the PM session how to use `deskctl`: add every new task, mark review only with
an open PR number, use repo prefixes for non-default repos, send `notify` for important news, answer widget prompts
(and `deskctl reply` on the terminal backend). Add [`examples/CLAUDE.md.snippet`](examples/CLAUDE.md.snippet) to the
`CLAUDE.md` of your PM project.

## deskctl

```
deskctl audit add "<area>" "<task>" <Tinggi|Sedang|Rendah> <estimate>
deskctl audit start|review|revise|done|cancel|set|list|resync …
deskctl note "<text>"            deskctl timer <min> ["label"]      deskctl schedule "<title>" <HH:MM> <min>
deskctl notify "<title>" "<body>" [--item <id>] [--url <link>]
deskctl reply "<text>" [--item <id>]
deskctl hook [--clear]           deskctl config …
```

Run `deskctl help` for the full list. Set `DESKWIDGETS_HOME=/some/dir` to use another data folder (handy for tests).

## Privacy

DeskWidgets sends nothing anywhere. Its only network code is `deskctl serve`, which listens on `127.0.0.1` by
default and needs a per-run token. All data stays in the data folder (macOS `~/Library/Application Support/DeskWidgets/`) (`audit.json`, `notes/`, `pm-messages.json`, `prompt-history.json`,
`prompt-images/` — pasted images are deleted after 7 days — `config.json`, `hook.log`). It talks only to the tools you
configure: your terminal backend, macOS Calendar (EventKit), `adb` if the emulator widget is on, and your browser when
you click a PR chip. The repository never contains your data; `.gitignore` excludes data files.

## Development

```bash
python3 -m unittest discover -s tests       # deskctl, web server, per-OS paths (any OS)
DESKWIDGETS_HOME=$(mktemp -d) DESKWIDGETS_DRY_RUN=1 ./deskctl serve --port 0   # web UI; backend commands only logged
./build.sh
DESKWIDGETS_HOME=$(mktemp -d) build/DeskWidgets.app/Contents/MacOS/DeskWidgets --selftest config
build/DeskWidgets.app/Contents/MacOS/DeskWidgets --selftest pr "app#12 https://github.com/o/r/pull/3"
build/DeskWidgets.app/Contents/MacOS/DeskWidgets --selftest backend "two\nlines"   # print commands, run nothing
```

`--selftest` never opens windows. Other checks: `hook`, `messages`, `status`, `read`, `inputstate`, `osascripts <dir>`.

## License

[MIT](LICENSE) © DeskWidgets contributors
