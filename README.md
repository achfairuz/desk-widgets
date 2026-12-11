<div align="center">

<img src="desktop/assets/icon.svg" width="96" height="96" alt="DeskWidgets icon">

# DeskWidgets

**Desktop widgets that keep you and your Claude Code "PM" session in sync.**

A task board your AI project manager updates through a CLI, today's schedule, a timer, daily notes, and a prompt box
that sends text and screenshots straight into the PM's terminal, with a popup whenever the PM needs your permission
or an answer.

[![Latest release](https://img.shields.io/github/v/release/achfairuz/desk-widgets?include_prereleases&sort=semver)](https://github.com/achfairuz/desk-widgets/releases/latest)
[![CI](https://github.com/achfairuz/desk-widgets/actions/workflows/ci.yml/badge.svg)](https://github.com/achfairuz/desk-widgets/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![Platforms](https://img.shields.io/badge/platforms-Windows%20%7C%20Linux%20%7C%20macOS-lightgrey)

[Download](#download) · [Installation](#installation) · [Quick start](#quick-start) ·
[Claude Code](#connecting-to-claude-code) · [Agents waiting](#agents-waiting-for-you) · [PR conflicts](#pr-conflicts) ·
[MCP hub](#mcp-hub) ·
[Configuration](#configuration) ·
[FAQ](#troubleshooting--faq)

</div>

![DeskWidgets dashboard (dark)](docs/screenshots/desktop.png)

<table>
  <tr>
    <td><img src="docs/screenshots/dashboard.png" alt="Dashboard (light)"></td>
    <td><img src="docs/screenshots/pm-dialog.png" alt="Ask PM widget"></td>
  </tr>
  <tr>
    <td align="center">Dashboard (light)</td>
    <td align="center">Ask PM widget</td>
  </tr>
</table>

## Why

When you run a Claude Code session as a project manager that hands work to other agents, the state of that work
lives in a terminal you are not always looking at. DeskWidgets puts it on your desktop:

- **You see what the PM is doing** without switching windows: tasks, status, open PRs, time spent.
- **The PM keeps the board up to date itself.** It calls `deskctl` (a small CLI) through a Claude Code skill; you
  never maintain the list by hand.
- **You talk back from the desktop.** Type an instruction or paste a screenshot into the Prompt widget and it lands
  in the PM's terminal.
- **You never miss a question.** When the PM asks for permission or waits for an answer, a popup appears. Buttons
  only forward *your* click; nothing is answered automatically.
- **Everything stays on your machine.** Plain JSON files in a local folder, a server bound to `127.0.0.1`, no
  account, no telemetry.

## Features

| Widget | What it does |
|---|---|
| **Tasks** (`audit`) | Task list with status *belum → berjalan → menunggu-pr → review → revisi → selesai / dibatalkan* (plus *hold* to pause a task), priorities, estimates, PR chips (`app #12`) that open GitHub, a **Conflict** badge when a PR [conflicts with its base branch](#pr-conflicts). Updated by `deskctl audit …`. |
| **Schedule** (`schedule`) | Today's time blocks created by `deskctl` (on macOS also written to Calendar). |
| **Calendar** (`calendar`) | Month view; days with task activity get a dot (native macOS app). |
| **Timer** (`timer`) | Countdown, started by `deskctl audit start` / `deskctl timer`. |
| **Notes** (`notes`) | One note file per day, with history. Status changes and PM news are logged there automatically (`notes.autoLog`). |
| **Prompt** (`prompt`) | Send instructions and pasted/dropped images to the PM session, quick-action chips, reply history, numbered-choice buttons. |
| **Messages** (`messages`) | What the PM sent back (`deskctl reply` / `deskctl notify`). |
| **PM dialog** (`pmdialog`) | Popup when the PM session asks for permission or asks a question. |
| **Agents waiting** (`agents`) | Popup when *another* agent (Claude Code in a herdr pane) waits for you: folder trust, a permission prompt, or a question. [More](#agents-waiting-for-you) |
| **herdr** (`herdr`) | Opens/focuses herdr in Terminal (native macOS app, herdr backend only). |
| **Emulator** (`emulator`) | Live mirror of an Android emulator via `adb` (native macOS app, off by default). |
| **Quick links** (`links`) | *Tautan Cepat*: sites, documents and apps opened with one click; add and remove them in the widget or with `deskctl links` (native macOS app, Marketing profile). |
| **Targets / KPI** (`kpi`) | A few numbers, target vs. achieved, with progress bars; edited in the widget or with `deskctl kpi` (native macOS app, Marketing profile). |
| **Colour palettes** (`palette`) | *Palet Warna*: several palettes; click a swatch to copy its hex, add colours from a hex or the system colour picker, or with `deskctl palette` (native macOS app, Design profile). |
| **Moodboard** (`moodboard`) | Grid of the images in a folder you choose; click to open one (native macOS app, Design profile). |
| **Idea plan** (`ideas`) | *Rencana Ide*: ideas for later (not tasks in progress), grouped by rough target (this month, next month, this quarter, a month, later), with priority and status *ide → direncanakan → dikerjakan → selesai / dibuang*. Type + ↩ to add, click the status chip to move it on, bin clicked twice to delete, **Jadikan tugas** turns an idea into a task of the active profile. Also `deskctl ide`. On by default in every profile (native macOS app; off via `widgets.disabled`). |
| **Dynamic Island** (`island`) | Black pill at the top centre of the screen, merged with the notch when there is one: running task, timer and live alerts, morphing when something happens. On by default in every profile (native macOS app). [More](#dynamic-island-native-macos-app) |

### Profiles (native macOS app)

Not everyone runs a PM/AI session. A **profile** picks the widget set, the default layout and whether the app talks
to a PM session at all. Switch from the menu bar (**Profil**) or with `deskctl config set profile.name marketing`;
the app follows within a few seconds, no restart.

| Profile | Widgets by default | Connected to the PM/AI session |
|---|---|---|
| `developer` (default) | Tasks, Calendar, Schedule, Timer, Notes, Prompt, PM dialog, herdr, Idea plan | Yes: exactly as before |
| `marketing` | Tasks (manual), Calendar, Schedule, Notes, Timer, Quick links, Targets/KPI, Idea plan | No |
| `design` | Tasks (manual), Notes, Timer, Colour palettes, Moodboard, Idea plan | No |

- Outside `developer` there is no Prompt, herdr, emulator, PM/agent popup or PR conflict check, and their watchers
  stop (nothing polls herdr, `gh` or `pm-messages.json`).
- **Tasks in manual mode** (widget title "Tugas"): type a task and press ↩, click the status chip to go
  *belum → berjalan → selesai*, delete with the bin (click twice). PR and PM columns/buttons are hidden. It is the
  same `audit.json`, so `deskctl audit …` keeps working; unlike `deskctl audit start`, a click does not start the
  timer or create a calendar block.
- Each profile has its own enabled list (`widgets.byProfile.<name>`, changed by the Widget menu or
  `deskctl config enable-widget`/`disable-widget` while that profile is active) and its own saved positions per
  theme. `developer` keeps using `widgets.enabled`, so an existing config behaves exactly as before.
- Data of the new widgets are plain JSON files in the data folder, written atomically and reloaded when they change:
  `links.json`, `kpi.json`, `palette.json`, `ideas.json`; the moodboard folder is `moodboard.dir` in `config.json`.
- The web UI and the desktop app do not have profiles yet; they ignore these keys.

```bash
deskctl config set profile.name marketing          # developer | marketing | design
deskctl links add "Meta Ads" business.facebook.com # also: mailto:…, /Applications/Figma.app, ~/Documents/brief.pdf
deskctl kpi add "Leads" 1000 640 leads             # label, target, achieved, unit
deskctl kpi set Leads +25                          # or an absolute number; `kpi target Leads 1200`
deskctl palette new "Brand" "#FF8FB8" 5B4A6B       # then: palette add Brand "#FFE38A"
deskctl ide add "Dark mode" bulan-depan Tinggi     # ideas.json; target bulan-ini | bulan-depan | kuartal-ini | nanti | 2027-01
deskctl ide status 1 direncanakan                  # ide | direncanakan | dikerjakan | selesai | dibuang
deskctl ide task 1                                 # idea -> task in the active profile's task list (area "Ide")
deskctl ide apply 1 [--repo stack]                 # send the idea to the PM session of its repo ("Terapkan")
deskctl config set moodboard.dir ~/Pictures/moodboard
deskctl tools                                      # profile tool widget (devtools / channels / designtools), Figma, content plan
deskctl tools figma add figma.com/design/abc/Landing  # design-tools.json; figma.com links only
deskctl content add besok "Reels promo" Instagram  # content-plan.json; status ide | draft | terjadwal | tayang
deskctl config disable-widget kanal                # tool widgets are on by default; off via widgets.disabled
```

`DeskWidgets --selftest profiles` checks the profile rules headlessly, and
`DeskWidgets --render-screenshots <folder> --profile <developer|marketing|design|all>` renders each profile
(`macos-<profile>-<theme>.png`).

### Dynamic Island (native macOS app)

An iPhone-style pill at the top centre of the main screen. On a Mac with a notch it hangs from the notch and shows
its content left and right of it; without a notch it sits just below the menu bar. It never takes focus, follows
you to every Space, stays out of Mission Control and ⌘Tab, and moves when the screen setup changes.

| State | When | Shows |
|---|---|---|
| Compact | idle | left: running task (`#id`, `+n` when several); right: time left on the timer, or the clock when the timer is off. Nothing to show = only a small pill (on a notch Mac: just the notch) |
| Expanded | something new happens, for 4 seconds | timer finished, task status changed, PM news (`deskctl notify` / `deskctl reply`), PM question or permission, an agent waiting in herdr, a new PR conflict. A PM question and a waiting agent keep it expanded until they are handled |
| Large | hover or click | date and today's progress (ring + `done/total`) beside the notch, the running task (title on up to two lines), a large timer with round start/pause and reset buttons, the last PM message, and the alerts (PM, agents, conflicts). Click an alert to open the popup that already exists: PM dialog, **Buka pane** of the agent, the PR on GitHub, the task detail. Moving the mouse away goes back to compact |

- It follows the profile: `developer` gets everything above; `marketing` and `design` get the timer, manual tasks
  and a reminder 10 minutes before the next calendar event of the day, without PM, agents or PRs.
- It is pure black with no outline or coloured shadow in every theme, so it reads as one object with the notch:
  the top edge is flat against the screen edge, the bottom corners are continuous curves, and the top corners curve
  inwards ("shoulders") like the MacBook notch. Without a notch it is a floating black capsule. The theme only
  changes the accent on icons, progress and buttons (and the Comic fonts).
- Motion: one spring morphs width, height and corner radii together with a little overshoot; content comes in with
  blur + scale + fade, the parts of the large card one after another, and leaves faster than it came. A new event
  makes the pill bounce slightly as it expands. Hover opens after ~120 ms and closes after a ~300 ms grace period, so
  brushing past the menu bar does not flicker it. The panel never cuts the pill off mid-morph. macOS **Reduce
  motion** turns all of this off. Nothing animates while idle: the seconds only tick while the timer runs, the clock
  once a minute.
- It reads the same stores as the widgets (timer, tasks, PM messages, PM dialog, agent and conflict watchers), so it
  adds no polling. The system notifications for the same events stay.
- Turn it off from the menu bar (**Dynamic Island**) or with `deskctl config disable-widget island`; this writes
  `widgets.disabled` and applies to every profile. The web UI and the desktop app ignore it.
- `DeskWidgets --selftest island` checks the rules headlessly (which events expand, when it collapses, content per
  profile, position and width with and without a notch); `--render-screenshots` also writes
  `macos-<theme>-island.png` (all three states, with and without a notch).

### Platform support

There are two apps that read and write the same data folder:

- **Desktop app** (Windows, Linux, macOS): a [Tauri](https://tauri.app) shell around the web UI served by
  `deskctl serve`. One small frameless window per widget that sits on your desktop, or one Dashboard window.
- **Native macOS app**: the original SwiftUI app with Calendar integration, theme wallpapers and the emulator mirror.

| Feature | Native macOS app | Desktop app on Windows | Desktop app on Linux | Desktop app on macOS |
|---|:-:|:-:|:-:|:-:|
| Tasks, Timer, Notes, Prompt, Messages | ✅ | ✅ | ✅ | ✅ |
| Schedule | ✅ macOS Calendar | ✅ local `schedule.json` | ✅ local `schedule.json` | ✅ local `schedule.json` |
| PM permission / question popup | ✅ | ✅ | ✅ | ✅ |
| "Agent needs you" popup (herdr agents) | ✅ | – (herdr does not run on Windows) | ✅ | ✅ |
| Native notifications | ✅ | ✅ | ✅ (`notify-send`) | ✅ |
| One window per widget on the desktop | ✅ | ✅ | ✅ (depends on the window manager) | ✅ |
| Dashboard window | – | ✅ | ✅ | ✅ |
| Lock positions, start at login (tray) | menu bar | ✅ | ✅ | ✅ |
| [Themes](#themes): Pastel, Anime, Comic | ✅ (+ theme wallpapers) | ✅ (+ Light/Dark) | ✅ (+ Light/Dark) | ✅ (+ Light/Dark) |
| Emulator mirror, herdr window | ✅ | – | – | – |
| Terminal backends | herdr, tmux, Terminal/iTerm2 | tmux in WSL, clipboard | herdr, tmux, clipboard | herdr, tmux, Terminal/iTerm2, clipboard |
| Requires | macOS 14+ | Windows 10/11, Python 3.9+ | WebKitGTK 4.1, Python 3.9+ | macOS 11+, Python 3.9+ |

The native macOS app's labels are in Indonesian; the web UI is in English with Indonesian available.

## Themes

Five looks for the web UI and the desktop app: **Light** and **Dark** (or **Auto**, following the system), plus
**Pastel**, **Anime** and **Comic**, ported from the native macOS app.

<table>
  <tr>
    <td><img src="docs/screenshots/theme-pastel.png" alt="Pastel theme"></td>
    <td><img src="docs/screenshots/theme-anime.png" alt="Anime theme"></td>
  </tr>
  <tr>
    <td align="center">Pastel</td>
    <td align="center">Anime</td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/theme-comic.png" alt="Comic theme"></td>
    <td><img src="docs/screenshots/theme-dark.png" alt="Dark theme"></td>
  </tr>
  <tr>
    <td align="center">Comic</td>
    <td align="center">Dark</td>
  </tr>
</table>

The native macOS app (rendered offscreen with `DeskWidgets --render-screenshots <folder>`):
[Pastel](docs/screenshots/macos-pastel.png) · [Anime](docs/screenshots/macos-anime.png) ·
[Comic](docs/screenshots/macos-comic.png).

Changing the theme:

- **Web UI / desktop app:** pick it in the theme menu in the dashboard header. The choice is saved to
  `config.json` (`theme.name`), so every widget window, browser and the native app follow it.
- **From the shell:** `deskctl config set theme.name comic` (`auto`, `light`, `dark`, `pastel`, `anime`, `comic`).
- **Native macOS app:** menu bar icon → **Tema** (Pastel, Anime, Komik). It also writes `theme.name`; `auto`,
  `light` and `dark` are web-only and the native app ignores them. Only the native app can also switch the desktop
  wallpaper per theme, using your own images from `theme.wallpaperDir` (none are shipped).

## Download

Get the files from the **[latest release](https://github.com/achfairuz/desk-widgets/releases/latest)**.

| OS | File | Notes |
|---|---|---|
| Windows 10/11 (x64) | `DeskWidgets_<version>_x64_en-US.msi` | Installer (recommended) |
| | `DeskWidgets_<version>_x64-setup.exe` | Per-user installer, no admin rights needed |
| Linux (x86_64) | `DeskWidgets_<version>_amd64.AppImage` | Runs on most distributions |
| | `DeskWidgets_<version>_amd64.deb` | Debian, Ubuntu and derivatives |
| macOS 11+ (Intel and Apple silicon) | `DeskWidgets_<version>_universal.dmg` | Desktop app, same UI as Windows/Linux |
| macOS 14+ (Intel and Apple silicon) | `DeskWidgets-macOS.zip` | Native SwiftUI app |

The desktop app needs **Python 3.9 or newer** on every OS: it runs the bundled `deskctl serve` in the background.
The builds are not code-signed yet, so Windows and macOS show a warning the first time (see below).

This README describes the `main` branch. Features listed under **Unreleased** in [CHANGELOG.md](CHANGELOG.md) are
not in the latest release yet; build from source (below) if you need them.

## Installation

### Windows

1. Install **Python 3.9+** from [python.org](https://www.python.org/downloads/windows/) and tick
   **"Add python.exe to PATH"**, or run `winget install Python.Python.3.12`.
2. Download `DeskWidgets_<version>_x64_en-US.msi` (or the `-setup.exe`) and run it.
3. Windows SmartScreen says *"Windows protected your PC"* because the installer is not signed yet:
   click **More info → Run anyway**.
4. Start **DeskWidgets** from the Start menu. A tray icon appears; the widgets open on your desktop.
5. Install the CLI and the Claude Code skill (see [Quick start](#quick-start)):
   ```powershell
   git clone https://github.com/achfairuz/desk-widgets.git
   cd desk-widgets
   powershell -ExecutionPolicy Bypass -File .\install.ps1
   ```

WebView2 is part of Windows 10/11; the installer downloads it if it is missing.

### Linux

1. Make sure Python 3.9+ is installed (`python3 --version`).
2. Pick one:
   - **AppImage**
     ```bash
     chmod +x DeskWidgets_*_amd64.AppImage
     ./DeskWidgets_*_amd64.AppImage
     ```
     If it does not start or shows no tray icon, install WebKitGTK 4.1 and an AppIndicator library from your
     distribution, e.g. on Ubuntu/Debian `sudo apt install libwebkit2gtk-4.1-0 libayatana-appindicator3-1`.
   - **.deb** (Ubuntu 22.04+, Debian 12+): dependencies are installed for you
     ```bash
     sudo apt install ./DeskWidgets_*_amd64.deb      # or: sudo dpkg -i … && sudo apt -f install
     ```
3. Install the CLI and the Claude Code skill:
   ```bash
   git clone https://github.com/achfairuz/desk-widgets.git
   cd desk-widgets
   ./install.sh          # deskctl -> ~/.local/bin, skill -> ~/.claude/skills, optional hooks
   ```

The tray icon needs a desktop with AppIndicator / StatusNotifier support (on GNOME install the
*AppIndicator and KStatusNotifierItem Support* extension). Widgets that "stay on the desktop" depend on your window
manager; on Wayland compositors that do not allow this, use the Dashboard window.

### macOS

**Native app (recommended, macOS 14+)**

1. Download `DeskWidgets-macOS.zip`, unzip it and move **DeskWidgets.app** to **Applications**.
2. The app is not notarized yet. The first time, **right-click → Open → Open** (on macOS 15: try to open it once,
   then **System Settings → Privacy & Security → Open Anyway**). Or remove the quarantine flag:
   ```bash
   xattr -dr com.apple.quarantine /Applications/DeskWidgets.app
   ```
3. Allow Calendar and Notifications when macOS asks. The app lives in the menu bar (cloud icon).
4. Install the CLI and the skill: clone the repository and run `./install.sh --cli-only` (or plain `./install.sh`
   to build the app from source instead of using the zip).

**Desktop app (`.dmg`, macOS 11+)**: open the dmg, drag DeskWidgets to Applications, then follow steps 2 and 4.
Use it if you prefer the same windows as on Windows/Linux or are on macOS older than 14.

**From source**: `git clone https://github.com/achfairuz/desk-widgets.git && cd desk-widgets && ./install.sh`
builds the native app with the Xcode Command Line Tools (`xcode-select --install`) and installs everything.

## Quick start

About five minutes from download to the first prompt.

1. **Install** the app for your OS (above) and start it once.
2. **Install the CLI, skill and hooks** from a clone of this repository:
   ```bash
   git clone https://github.com/achfairuz/desk-widgets.git && cd desk-widgets
   ./install.sh --cli-only --hooks                        # macOS with the app from the zip/dmg, and Linux
   ```
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\install.ps1 -Hooks    # Windows
   ```
   The installer puts `deskctl` on your PATH, copies the Claude Code skill to `~/.claude/skills/deskwidgets`,
   creates `config.json`, and merges the PM hooks into `~/.claude/settings.json` (a backup is made first).
   On macOS, plain `./install.sh --hooks` (without `--cli-only`) also builds the native app from source and
   installs it to `/Applications`; it asks before replacing an app that is already there.
3. **Tell DeskWidgets where your PM session runs**, for example a tmux pane:
   ```bash
   tmux new -s pm                                         # start the PM session here: claude
   deskctl config set-backend tmux pm:0.0
   deskctl config set pm.cwd '["~/work/pm"]'              # folder of the PM session (popup filter)
   ```
   No tmux? `deskctl config set-backend clipboard` copies each prompt to the clipboard for you to paste.
4. **Add the snippet** from [`examples/CLAUDE.md.snippet`](examples/CLAUDE.md.snippet) to the `CLAUDE.md` of your PM
   project, then start Claude Code there (optionally with `DESKWIDGETS_ROLE=pm` in its environment).
5. **Send your first prompt**: type *"Status?"* in the Prompt widget and press Enter. Ask the PM to do something;
   it adds the task with `deskctl audit add …` and the Tasks widget updates within a second.

### Task lists per profile

The developer profile uses `audit.json` (written by `deskctl audit`). Marketing and design have their own lists,
`tasks-marketing.json` and `tasks-design.json` (same format, start empty): `deskctl task …` works on the active
profile's list, and `--profile <developer|marketing|design>` picks one explicitly.

### Task statuses

| Status | Meaning | Set with |
|---|---|---|
| `belum` | To do | `deskctl audit add` |
| `berjalan` | In progress (timer + calendar block) | `deskctl audit start <id>` |
| `menunggu-pr` | Awaiting PR: code finished, PR **not opened yet** | `deskctl audit waitpr <id> [note]` |
| `review` | PR open, waiting for review/merge | `deskctl audit review <id> "<repo>#<PR>"` |
| `revisi` | Changes requested | `deskctl audit revise <id> "<note>" [minutes]` |
| `hold` | On hold: paused for now, not cancelled | `deskctl audit hold <id> [reason]` |
| `selesai` | Done | `deskctl audit done <id> [pr]` |
| `dibatalkan` | Cancelled | `deskctl audit cancel <id> "<reason>"` |

`hold` remembers the previous status and the reason, pauses the task's timer and ends today's calendar block;
`deskctl audit resume <id>` returns to the previous status (default `berjalan`), continues the timer from what was
left and opens a new block. On hold and awaiting-PR tasks carry over to the next day like any unfinished task; the
board lists in-progress, awaiting-PR and review first, then on-hold and to-do, then done and cancelled.

Each status change and each `deskctl notify` also adds a line to today's notes, for example
`14:05 #42 → Review · app#817 — Fix the sign-up button` (task titles are cut at 60 characters, an identical line in a
row is skipped). Turn it off with `deskctl config set notes.autoLog false`.

## Connecting to Claude Code

DeskWidgets talks to Claude Code in three ways. The installers set up all three; this is what they do.

**1. The skill** (`skills/deskwidgets/SKILL.md`) teaches the PM session how to use `deskctl`: add every new task,
move it through the statuses, mark review only with an open PR number, use repo prefixes, send `notify` for
important news, and answer widget prompts. Manual install:

```bash
mkdir -p ~/.claude/skills/deskwidgets && cp skills/deskwidgets/SKILL.md ~/.claude/skills/deskwidgets/
```

**2. Hooks** raise the PM popup on every backend. Merge
[`examples/claude-settings.hooks.json`](examples/claude-settings.hooks.json) into `~/.claude/settings.json`:

- `Notification` → `deskctl hook` records a permission prompt; the popup appears. `idle_prompt` and other
  notifications are only logged.
- `Stop`, `UserPromptSubmit`, `PostToolUse` → `deskctl hook --clear` closes it when the session moves on.
- The hook records the session's pane: answers go back to it, and `UserPromptSubmit` / a permission request make
  it the active PM session ([Several PM sessions](#several-pm-sessions)).

Only PM sessions may raise popups. A herdr pane counts when its workspace is one of `pm.workspaces` (default
`["pm"]`, `[]` = any), or when it is the PM tab of a repo workspace: a tab labelled as in `pm.tabs` (default
`["pm"]`) or a pane labelled `<workspace>/pm` (`stack/pm`, `app/pm`). Other panes of those workspaces (`prog-1`,
`github`) never count. When the workspace is unknown (tmux, `[]`), the
session needs `DESKWIDGETS_ROLE=pm`, a working directory that is **exactly** one of `pm.cwd` (not a folder below it),
or `pm.acceptAllSessions`.
Rejected events are logged to `hook.log` in the data folder. The hook prints nothing and always exits 0, so it cannot
disturb Claude Code. On Windows the installer writes the hook as `py -3 "C:/…/deskctl" hook`.

**3. CLAUDE.md**: add [`examples/CLAUDE.md.snippet`](examples/CLAUDE.md.snippet) to the PM project's `CLAUDE.md` so
the PM uses the board from the first message:

```markdown
## DeskWidgets (task widget on my desktop)
- I track work on the DeskWidgets desktop widget. Use the `deskwidgets` skill and the `deskctl` CLI.
- Add every new task I give you: `deskctl audit add "<area>" "<task>" <Tinggi|Sedang|Rendah> <minutes>`.
- …
```

## Configuration

Everything lives in `config.json` in the data folder (see [Privacy & security](#privacy--security)). Edit it with
`deskctl config …`, from the Dashboard, or by hand; the apps reload it within a few seconds. Full example:
[`examples/config.example.json`](examples/config.example.json).

```json
{
  "terminal": { "backend": "tmux", "target": "pm:0.0" },
  "widgets": { "enabled": ["audit", "schedule", "timer", "notes", "prompt", "pmDialog"] },
  "prompt": {
    "prefix": "[Widget Audit #{item}]",
    "templates": [{ "label": "Deploy", "text": "please deploy to staging" }]
  },
  "org": "my-org",
  "default": "my-app",
  "repos": [{ "owner": "my-org", "name": "my-app", "label": "app" }],
  "pm": { "cwd": ["~/work/pm"] }
}
```

```bash
deskctl config show
deskctl config set-backend tmux pm:0.0                 # or: herdr w1:p2 | terminal "" --app iTerm2 | clipboard
deskctl config add-repo my-org/my-app app              # PR chip "app #12" -> github.com/my-org/my-app/pull/12
deskctl config add-repo website web --owner another-org   # repos can live in different orgs
deskctl config default-repo my-app                     # a bare "#12" means my-app#12
deskctl config disable-widget emulator                 # hidden and no polling
deskctl config enable-widget emulator
deskctl config disable-widget island                   # Dynamic Island off (every profile); enable-widget island = on
deskctl config add-template "Deploy" "please deploy to staging"
deskctl config remove-template "Buka PR"
deskctl config set prompt.prefix "[Widget #{item}]"
deskctl config set calendar.name "Work"
deskctl config set profile.name design                 # developer | marketing | design (native macOS app)
deskctl config set theme.name comic                    # auto | light | dark | pastel | anime | comic
deskctl config set notes.autoLog false                 # stop logging status changes to today's notes
deskctl config set pm.cwd '["~/work/pm"]'
```

| Key | Default | Meaning |
|---|---|---|
| `terminal.backend` | detected: herdr → tmux → terminal (macOS) / clipboard | How the widgets reach the PM session |
| `terminal.target` | empty | herdr pane/agent, tmux `session:window.pane`, or Terminal `""` / `"<window>:<tab>"` / `"/dev/ttys003"`. Fallback only: prompts go to the [active PM session](#several-pm-sessions) once one is recorded |
| `terminal.follow` | `active` | `active`: the Prompt widget sends to the PM session you used last; `fixed`: always `terminal.target`. Answers to a popup or PM message go back to the pane that asked either way |
| `terminal.app` | `Terminal` | `Terminal` or `iTerm2` (terminal backend) |
| `terminal.herdrPath`, `terminal.herdrSocket`, `terminal.tmuxPath` | auto | Binary/socket overrides |
| `widgets.enabled` | all except `emulator` | Active widgets; the desktop app opens one window for each |
| `profile.name` | `developer` | `developer`, `marketing` or `design`: widget set and layout of the native macOS app ([Profiles](#profiles-native-macos-app)) |
| `widgets.byProfile.<name>` | per profile | Active widgets of the `marketing` / `design` profile (`audit calendar schedule timer notes links kpi palette moodboard`) |
| `widgets.disabled` | `[]` | Widgets that are on by default and switched off: `island` ([Dynamic Island](#dynamic-island-native-macos-app)), `ideas` (Rencana Ide) and the profile tool widgets (native macOS app, every profile). `widgets.enabled` does not turn them off |
| `moodboard.dir` | none | Folder with the images of the Moodboard widget |
| `prompt.prefix` | `[Widget Audit #{item}]` | `{item}` = task id; without a task the ` #{item}` part is dropped |
| `prompt.templates` | a few defaults | Quick-action chips `{label, text}` |
| `repos`, `default`, `org` | none | PR chips; each repo `{owner, name, label}` |
| `pm.workspaces`, `pm.cwd`, `pm.acceptAllSessions`, `pm.hookPopups` | `["pm"]`, `[]`, `false`, `auto` | Which sessions are PM sessions and may raise popups via hooks |
| `pm.tabs` | `["pm"]` | herdr tab label (or pane label `<ws>/<tab>`) of the PM session of a repo workspace; `[]` = off |
| `repos[].pm`, `repos[].path`, `repos[].workspace` | -, -, label | Where the PM of that repo runs (pane/target, local folder, herdr workspace): used when a task's owner is gone |
| `agents.enabled`, `agents.interval`, `agents.kinds`, `agents.notify` | `true`, `5`, `["trust", "permission"]`, `true` | ["Agent needs you"](#agents-waiting-for-you): on/off, seconds between checks, dialog kinds (`trust`, `permission`, `choice`, `other`), system notification |
| `conflicts.enabled`, `conflicts.interval`, `conflicts.notify`, `conflicts.ghPath` | `true`, `300`, `true`, auto | [PR conflict badge](#pr-conflicts): on/off, seconds between checks (minimum 60), system notification for a new conflict, path to `gh` |
| `calendar.name` | `Audit UI` | macOS Calendar used for task blocks |
| `emulator.adbPath`, `emulator.device`, `emulator.avd` | auto | Emulator widget (native macOS app) |
| `theme.name` | none (Auto) | `auto`, `light`, `dark`, `pastel`, `anime` or `comic`; shared by all windows and apps |
| `theme.wallpaperDir` | none | Folder with your own theme wallpapers (native macOS app) |

Desktop app settings (tray menu): **Show/Hide widgets**, **Open dashboard**, **Lock widget positions**,
**Start at login**, **Open data folder**, **Restart server**, **Quit**. Drag a widget by its header; positions and
sizes are remembered.

## Terminal backends

| Backend | OS | Send prompt | Read the PM screen | Answer popups |
|---|---|---|---|---|
| `herdr` | macOS, Linux | `herdr agent prompt` | yes | yes |
| `tmux` | macOS, Linux | `load-buffer` + `paste-buffer -p` (bracketed paste) + Enter | yes (`capture-pane`) | yes (`send-keys`) |
| `tmux` (WSL) | Windows | the same commands through `wsl tmux …`, PM session in tmux inside WSL | yes | yes |
| `terminal` | macOS | AppleScript to Terminal.app / iTerm2 | no: use `deskctl reply` + hooks | iTerm2 yes, Terminal.app shows instructions |
| `clipboard` | all | copies the prompt (`pbcopy`, `wl-copy`, `xclip`/`xsel`, `clip.exe`) and tells you to paste it | no: use `deskctl reply` + hooks | no |

Text is never put through a shell: tmux gets it on stdin, AppleScript as an `argv` item, herdr as a process
argument. Multiline prompts are sent as a bracketed paste so newlines do not submit early. Images are sent as
`[gambar] /path/to/file.png` lines; Claude Code reads the file. When the backend cannot read the screen, the PM sends
its answer with `deskctl reply "<text>" --item <id>` (the skill tells it to).

### Several PM sessions

You can run several PM sessions (Claude Code) at once, each in its own herdr or tmux pane. Every `deskctl` call made
from such a session knows its pane from the environment (`HERDR_PANE_ID`, or `TMUX_PANE`), and DeskWidgets uses it
so an answer always goes back to the session that asked:

- `deskctl hook`, `notify`, `reply` and the `audit` commands record that **origin pane** (and the herdr tab name) in
  what they write (`pm-hook-event.json`, `pm-messages.json`, the task history).
- **A prompt about a task goes to the session that owns the task**: the pane that last ran `deskctl audit …` for
  it (`owner` in `audit.json`; older tasks use the newest history entry with a pane). This covers the Prompt widget
  with a task selected, replies in popups and PM messages about a task, and the web UI, and wins over
  `terminal.follow`. The widgets show the destination tab (`→ bug`) before you send. If that pane no longer holds a
  Claude session, the text goes to the **PM of the task's repo** (note: "dikirim ke PM stack (stack/pm)"); without
  one, the rules below apply. Picking another session in the widget's menu overrides the owner for one send.
- **The task's repo** comes from its `repo` field, else the PR references in `pr` and in the task text
  (`stack#760`; a bare `#760` means the `default` repo). Its PM is, in this order: `repos[].pm` (a pane of the
  configured herdr/tmux backend, e.g. `"pm": "pm:0.1"` for tmux), a recorded PM session whose working directory is
  inside `repos[].path`, a PM session in the PM tab of the repo's herdr workspace, a live herdr pane `<ws>/pm` running
  Claude. The workspace is `repos[].workspace`, default the repo label. Example:
  `{"name": "tickethub-stack", "label": "stack", "path": "~/src/tickethub-stack", "pm": "pm:0.1"}`.
- **A dead `terminal.target` is never used.** When it is a herdr/tmux pane that no longer exists, text goes to a live
  PM session (even with `follow fixed`), else the PM of the task's repo or of the default repo; with none, the send
  fails with "tidak ada sesi PM yang hidup untuk repo …" and is not marked sent. Backends that cannot check a pane
  (Terminal/iTerm, clipboard) keep sending to `terminal.target`, with a note when the owner was gone.
- Answering a PM popup, a choice button or a PM message sends the text to the origin pane, not to
  `terminal.target`. If that pane has been closed, text goes to the active session instead and the widget says so;
  key presses (Enter, arrows, Esc) are never redirected to another session.
- The **active session** is the pane that last sent a `UserPromptSubmit` or permission hook or a `deskctl
  notify`, i.e. the session you used last. `pm-sessions.json` lists the sessions (newest first, closed panes dropped);
  `deskctl sessions` prints them and where a new prompt goes, `deskctl sessions prune` drops closed panes.
- The Prompt widget sends to the active session and shows its tab name (`→ widget`); click it to pick another
  session or go back to "follow the active session". A reply inside a conversation goes to the pane of its first
  prompt. `terminal.target` is used only until a session is recorded, or always with
  `deskctl config set terminal.follow fixed`.
- Popups of different sessions never mix: one popup per pane, the newest is shown with its tab name, the others
  wait. With a backend that reads the screen (herdr, tmux), the active session's screen is read and the hooks of
  the other sessions raise their popups.

## Agents waiting for you

When the PM hands work to other agents in their own terminal panes, those agents sometimes stop and wait for *you*:
Claude Code asks *"Is this a project you trust? … Yes, I trust this folder"* in a new folder, asks *"Do you want to
proceed?"* before a command, or shows another menu. The PM must not answer these for you, so DeskWidgets tells you
instead: a notification and an **"Agent needs you"** popup with the agent's name, its workspace/tab, the kind of
dialog and one or two lines from the screen.

- **Open pane** focuses that pane (`herdr agent focus <pane>`; the macOS app also brings the herdr Terminal window
  forward). If that fails, the command is copied so you can run it yourself.
- **Dismiss** hides the popup until the same pane shows a different kind of dialog.
- The popup disappears by itself as soon as the agent is no longer blocked, wherever you answered.
- One popup and one notification per (pane, dialog kind): no repeats while the same dialog waits.

Dialog kinds: `trust` (folder trust), `permission` (tool/command permission), `choice` (any other menu or question,
for example *"Background work is running"* when a session exits), `other` (blocked, but the screen shows no known
dialog). By default only `trust` and `permission` raise a popup; turn the others on with
`deskctl config set agents.kinds '["trust","permission","choice","other"]'`.

It is **read-only**: DeskWidgets only lists panes and reads their visible screen (`herdr pane list`, `agent list`,
`workspace list`, `tab list`, `pane read --source visible`). It never types or sends keys to an agent's pane.

Where it runs: `deskctl serve` (web UI and desktop app) and the native macOS app check every few seconds by
themselves. Without either, run the watcher in a terminal:

```bash
deskctl agents --once                  # check once and list waiting agents (add --json for scripts)
deskctl agents                         # the saved list, without checking
deskctl agents dismiss <id|pane>       # hide one popup
deskctl agents open <id|pane>          # focus its pane in herdr
deskctl watch-agents                   # keep checking (every agents.interval seconds) and notify; Ctrl+C stops
```

```bash
deskctl config set agents.enabled false                   # turn it off everywhere
deskctl config set agents.interval 10                     # seconds between checks (minimum 2)
deskctl config set agents.kinds '["trust","permission","choice"]'  # also other menus/questions (default: trust, permission)
deskctl config set agents.notify false                    # popup only, no system notification
```

Backends: only **herdr** can tell which agent is blocked, so detection needs herdr (it is used whenever herdr is
installed, even if the PM itself runs in tmux). tmux, Terminal.app/iTerm2 and clipboard report *"not supported"*;
`deskwidgets/agents.py` has a small source interface (`scan()`, `open_command()`) for adding more. The state is
shared by all apps in `agent-attention.json` in the data folder.

## PR conflicts

A task in `review` (or in `menunggu-pr` once it names a PR) whose pull request **conflicts with its base branch**
gets a **Conflict** badge (*Konflik* in the native app) in the task list and in the task details, so you see at a
glance which PR has to be rebased first. The badge goes away by itself once the PR is clean again, merged or closed,
or when the task moves on (done, cancelled, on hold).

DeskWidgets asks GitHub through the [GitHub CLI](https://cli.github.com), read-only:

```bash
gh api repos/<owner>/<repo>/pulls/<n> --jq '{mergeable,mergeable_state,state,merged}'
```

`mergeable: false` or `mergeable_state: "dirty"` means a conflict. `mergeable: null` means GitHub is still computing
it: the previous result is kept and the PR is asked again on the next round. The owner comes from the repo in
`config.json` (`repos`, then `org` for a bare repo name), the same as the PR chips.

When a PR *becomes* conflicting you get one system notification and a line in today's notes
(`10:42 #40 PR my-app#821 konflik`, with `notes.autoLog`); nothing repeats while it stays conflicting, and a PR that
was fixed and conflicts again is reported again.

Where it runs: `deskctl serve` (web UI and desktop app) and the native macOS app check every `conflicts.interval`
seconds (default 5 minutes), and right away when a task gets a new PR. They share the result in `pr-conflicts.json`
in the data folder, so when one of them has just checked, the other does not ask GitHub again. By hand:

```bash
deskctl audit conflicts --once         # check now, save, print one line per PR (add --json for scripts)
deskctl audit conflicts                # the saved result, without checking
deskctl config set conflicts.interval 600                 # seconds between checks (minimum 60)
deskctl config set conflicts.notify false                 # badge only, no system notification
deskctl config set conflicts.enabled false                # turn it off everywhere (badges disappear)
```

Without `gh`, or when `gh` is not logged in, no badge is shown and `deskctl audit conflicts --once` says why
(*install gh … then gh auth login*, or *run gh auth login*) and exits with status 1. Point to another binary with
`deskctl config set conflicts.ghPath /path/to/gh`.

## MCP hub

Add an MCP server once and every AI tool on this computer can use it. DeskWidgets keeps one list (`mcp.json` in the
data folder) and copies it to the tools it finds:

| Tool | Where | Server types |
|---|---|---|
| Claude Code | user scope, through `claude mcp add-json` / `remove` (`~/.claude.json` is only read) | stdio, http, sse |
| Codex | `[mcp_servers.<name>]` in `~/.codex/config.toml` | stdio, http |
| Claude Desktop | `claude_desktop_config.json` | stdio |
| Cursor | `~/.cursor/mcp.json` | stdio, http, sse |
| Gemini CLI | `~/.gemini/settings.json` | stdio, http, sse |

```bash
deskctl mcp add files -- npx -y @modelcontextprotocol/server-filesystem ~/Documents
deskctl mcp add docs --url https://mcp.example.com/mcp --secret Authorization     # asks for the value
deskctl mcp sync --dry-run      # what would change
deskctl mcp sync                # write it
deskctl mcp status              # per tool: in sync / differs / conflict / not installed
deskctl mcp import claude       # pull servers a tool already has into the list
```

`add`, `remove`, `enable`, `disable` and `import` only change the list; add `--sync` to copy right away. In the macOS
app the same actions are under the cloud menu → **MCP** (toggling or adding there syncs immediately). Tools that are
already running must be restarted (Claude Code: `/mcp` or a new session) to load a change.

- **Your own servers are never touched.** Only names DeskWidgets wrote are updated or removed. If a tool already has
  a different server with the same name, it is reported as a conflict. `import <tool> --manage` hands an existing
  entry over to DeskWidgets.
- **Secrets.** Values given with `--secret`, and env vars or headers whose name looks like a credential, are stored in
  `mcp-secrets.json` (mode 600) and shown as `****`. They are written in clear text into each tool's own config,
  which is how those tools read them. Prefer `--secret NAME` (prompted) over `NAME=value`, which stays in your shell
  history. While syncing Claude Code the definition is a command argument, visible in the process list for a moment.
- **Backups.** Each config file is copied to `mcp-backups/<tool>/` before a change (the last 5, mode 600).
- `mcp sync` adds programs your AI tools will run. Do not put `deskctl mcp` on an agent's auto-allow list.

## Multiple repositories

PR chips work across repositories and organizations. Give each repo a short label and refer to PRs as
`<label>#<number>`:

```bash
deskctl config add-repo my-org/mobile app
deskctl config add-repo my-org/backend api
deskctl config add-repo docs web --owner another-org
deskctl config default-repo mobile                     # "#12" -> my-org/mobile#12
deskctl audit review 7 "api#341"                       # chip "api #341" opens github.com/my-org/backend/pull/341
```

The skill tells the PM to use a prefix for every repo except the default one.

## Privacy & security

- **Local only.** DeskWidgets has no account, no telemetry and no cloud component. Its only network code is
  `deskctl serve`, which listens on `127.0.0.1`, needs a random per-run token (sent as `X-DeskWidgets-Token`), checks
  the `Host` header and refuses foreign browser origins. The desktop app passes the token to its own windows once.
- **Your data stays in one folder**, never in the repository:

  | OS | Data folder |
  |---|---|
  | macOS | `~/Library/Application Support/DeskWidgets` |
  | Linux | `$XDG_DATA_HOME/deskwidgets` (default `~/.local/share/deskwidgets`) |
  | Windows | `%APPDATA%\DeskWidgets` |
  | any | `$DESKWIDGETS_HOME` if set |

  Files: `audit.json`, `notes/`, `schedule.json`, `pm-messages.json`, `prompt-history.json`, `agent-attention.json`, `pr-conflicts.json`, `prompt-images/`
  (pasted images are deleted after 7 days), `config.json`, `hook.log`, and the server token.
- **It only talks to tools you configure**: your terminal backend, macOS Calendar (native app), `adb` if the emulator
  widget is on, `gh` (read-only `gh api` GET requests for the PRs of tasks in review, see [PR conflicts](#pr-conflicts)),
  and your browser when you click a PR chip.
- **Popups never answer for you.** A button sends exactly your click to the PM's terminal. The "Agent needs you"
  popup does not even do that: it only reads other agents' panes and can focus them.

Found a security problem? Please open a private
[security advisory](https://github.com/achfairuz/desk-widgets/security/advisories/new) instead of an issue.

## Build from source

```bash
git clone https://github.com/achfairuz/desk-widgets.git
cd desk-widgets
```

**Native macOS app** (Xcode Command Line Tools, no Xcode project):

```bash
./build.sh                                  # -> build/DeskWidgets.app
./build.sh --install                        # build and copy to /Applications
DESKWIDGETS_HOME=$(mktemp -d) build/DeskWidgets.app/Contents/MacOS/DeskWidgets --selftest config   # headless checks
DESKWIDGETS_HOME=$(mktemp -d) build/DeskWidgets.app/Contents/MacOS/DeskWidgets --selftest drag     # widget dragging
```

Moving widgets (native macOS app): drag a card by its header (Comic theme: the caption box) or by an empty part of
the card. While you drag, the card lifts slightly and snaps to the screen edges and to the edges of nearby widgets
(within 8 pt; hold ⌘ to move freely). Positions are saved per theme. Menu bar → **Kunci posisi** locks all widgets
in place; **Reset posisi** still works while locked. Animations are short and one-shot (nothing runs while idle) and
are turned off by System Settings → Accessibility → Display → **Reduce motion**.

The bundle id defaults to `io.github.deskwidgets.DeskWidgets` (override with `DESKWIDGETS_BUNDLE_ID`); an existing
install keeps its id so permissions and window positions survive upgrades.

**Desktop app** (Rust stable, Node 18+, Python 3.9+; on Linux also
`libwebkit2gtk-4.1-dev libappindicator3-dev librsvg2-dev patchelf`):

```bash
cd desktop
npm install
npm run dev                                 # run against ../deskctl from the checkout
npm run build                               # installers in desktop/src-tauri/target/release/bundle/
```

See [`desktop/README.md`](desktop/README.md) for how the shell works.

**Web UI only** (any OS with Python 3.9+, no build step):

```bash
./deskctl serve --open                      # Windows: python deskctl serve --open
python3 -m unittest discover -s tests       # tests for deskctl and the server
```

Releases are built by GitHub Actions ([`.github/workflows/release.yml`](.github/workflows/release.yml)) when a
`v*` tag is pushed; the files land in a draft release.

## Phone app (DeskWidgets Mobile)

`deskctl serve --mobile` also serves the phone app on the same Wi-Fi (and over
[Tailscale](https://tailscale.com) if you already use it), never the public internet: besides `127.0.0.1` it listens
on this Mac's LAN address and answers `/api/mobile/*` over HTTPS with a certificate the app pins. The phone needs
only the app. The contract is in [`docs/mobile-api.md`](docs/mobile-api.md).

```bash
deskctl serve --mobile            # prints DESKWIDGETS_MOBILE https://192.168.x.y:47823  (--no-lan, --host <ip>)
deskctl mobile pair               # QR + 6-digit code (5 minutes, single use); also menu bar › "Sambungkan HP…"
deskctl mobile status             # server, phones, relay
deskctl mobile devices            # paired phones;  deskctl mobile revoke <id|name>
deskctl mobile voice              # voice mode, voice call status, minutes used (STT total, RTC this month)
```

**Away from home (optional relay).** The Mac app can pass the phone's requests through Agora Signaling, end-to-end
encrypted (AES-256-GCM, one key per phone), without opening any port:

1. In [Agora Console](https://console.agora.io): *Create project*, a **new one only for the relay**, and choose the
   authentication mechanism **App ID** (testing mode, *not* "App ID + Token"), so it has no App Certificate. Copy its
   App ID. Leave Signaling enabled.
2. `deskctl config set relay.appId <App ID>`
3. `./fetch-agora-sdk.sh && ./build.sh --install` (downloads Agora's Signaling SDK; it is not part of this repository
   and is used under Agora's Terms of Service). Without it the app works as before, minus the relay.
4. Keep the app and `deskctl serve --mobile` running; open the phone app once on the same Wi-Fi so it learns the
   relay settings. Check with `deskctl mobile status`.

Anyone who learns that App ID could use up the project's free quota (the messages stay unreadable to them), so keep
it to yourself and use a project that has nothing else in it.

Voice works without any setup (the phone's own speech recognition). For Agora Real-Time STT set
`deskctl config set agora.appId <app id>` and put `{"appCertificate": "…", "customerId": "…", "customerSecret": "…"}`
in `agora-secrets.json` in the data folder with `chmod 600`. Real-Time STT is billed per minute by Agora and only 300
minutes are free, **once per company, not per month**, so the usage in `voice-usage.json` is a running total (older
monthly logs are added up). The defaults are `agora.freeMinutes` 300 and `agora.switchAtRemaining` 30: with less than
30 minutes left the phone goes back to its own speech recognition. RTC audio minutes (10,000 free per month) are
logged per month, for information.

**Talking with the PM (optional, "Ngobrol").** With the Agora credentials above, the phone and the Mac can have a
spoken conversation: you talk, the PM answers with `deskctl reply`, and the Mac says the answer out loud on the phone
(macOS `say`, Indonesian voice Damayanti) over the same Agora RTC channel. Nothing is played on the Mac, its
microphone is not used, and no port is opened.

1. `./fetch-agora-sdk.sh && ./build.sh --install` (also downloads Agora's RTC SDK, about 80 MB).
2. Install the updated skill (`skills/deskwidgets/SKILL.md`, e.g. with `./install.sh`) so the PM answers aloud, and
   restart the app and `deskctl serve --mobile`.
3. Check with `deskctl mobile voice`.

Settings: `voice.tts.voice` (any `say -v '?'` name), `voice.tts.rate` (words per minute), `voice.call.maxMinutes`
(15), `voice.call.filler` (true). A call ends by itself at the limit or after 60 seconds without the phone. A call
uses one STT minute and two RTC minutes (phone and Mac) per minute.

## Troubleshooting / FAQ

**The desktop app says "Python not found".** Install Python 3.9+ and make sure `python3` (macOS/Linux) or `py` /
`python` (Windows) works in a new terminal. To use a specific interpreter, set `DESKWIDGETS_PYTHON` to its path.

**The widgets do not appear.** Use the tray icon → *Show widgets*, or *Open dashboard*. If the tray menu says the
server stopped, choose *Restart server*. Start `deskctl serve` in a terminal to see its error output.

**The Prompt widget does nothing.** Check the backend with `deskctl config show`. For tmux, `tmux list-panes -a`
shows valid targets (`session:window.pane`). On Windows, tmux must run inside WSL.

**No popup when the PM asks for permission.** Check that the hooks are in `~/.claude/settings.json`, that the PM
session is in a `pm.workspaces` herdr workspace (or, outside herdr, runs exactly in `pm.cwd` or has
`DESKWIDGETS_ROLE=pm`), and look at `hook.log` in the data folder.

**Windows blocks the installer / macOS says the app is damaged.** The builds are not signed yet: use *More info → Run
anyway* on Windows, and right-click → Open or `xattr -dr com.apple.quarantine` on macOS.

**Linux: no tray icon.** Install an AppIndicator library (`libayatana-appindicator3-1`) and, on GNOME, the
AppIndicator extension.

**Can I use the native macOS app and the desktop app together?** Yes, they share the data folder, but running both
shows every widget twice. Pick one.

**No "Agent needs you" popup.** Run `deskctl agents --once`: it prints the problem (for example *herdr not found* or
*not supported for the tmux backend*) or the waiting agents it sees. Check `agents.enabled` with
`deskctl config show`, and that herdr marks the pane as blocked (`herdr pane list`).

**Where is my data and how do I reset it?** Tray → *Open data folder*. Delete the folder to start over;
`./uninstall.sh --purge` (macOS/Linux) does this for you.

**How do I uninstall?** Remove the app like any other app. Then `./uninstall.sh` (macOS/Linux) or
`.\install.ps1 -Uninstall` (Windows) removes `deskctl`, the skill and the hooks; your data is kept unless you add
`--purge`.

## Contributing

Issues and pull requests are welcome.

1. Fork and create a branch.
2. Keep `deskctl` on the Python standard library (3.9+), and keep the native app buildable with `./build.sh`.
3. Run the checks that CI runs: `python3 -m unittest discover -s tests`, `./build.sh` on macOS, and
   `cargo check --manifest-path desktop/src-tauri/Cargo.toml` for the desktop app.
4. Never commit personal data: `.gitignore` excludes the data files; use `DESKWIDGETS_HOME=$(mktemp -d)` for tests.
5. Describe the change and how you tested it in the pull request. User-facing changes go into
   [CHANGELOG.md](CHANGELOG.md).

## License

[MIT](LICENSE) © DeskWidgets contributors
