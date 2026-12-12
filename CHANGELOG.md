# Changelog

## Unreleased

### New widget: Rencana Ide (idea plan)

- Native macOS app, every profile, on by default (`widgets.disabled` / Widget menu / `deskctl config disable-widget ide`
  turns it off; old configs get it without a migration). Ideas for later, grouped by rough target (bulan ini, bulan
  depan, kuartal ini, a month `YYYY-MM`, nanti), nearest first; priority; status ide → direncanakan → dikerjakan →
  selesai / dibuang. Type + ↩ to add, click the status chip to move on (right-click: any status, target, priority),
  bin clicked twice to delete, "Jadikan tugas" creates a task in the active profile's task list and links it (the
  list is created when missing, `audit.json` too, like `deskctl audit add`).
- Data in `ideas.json` (atomic writes, reloaded on change). CLI: `deskctl ide list | add | set | status | task | rm`
  (alias `idea`). Mobile `/home` gains `ideas[]` (open ideas). `DeskWidgets --selftest ideas`.
- Default layouts: Marketing/Design (Pastel, Anime) shorten Jadwal / Catatan to make room; Comic splits Catatan /
  Palet. Developer layouts are unchanged; the idea card sits over the lower part of Jadwal (Pastel/Anime) or Catatan
  (Comic) until moved.
- Redesign: one themed input line with a small menu (target · priority · repo) and a compact + button; each idea is
  a tidy row (title up to 2 lines, small meta line: priority · repo · → tugas #N / → dikirim ke PM stack · note, small
  status chip on the right); actions (Terapkan, Jadikan tugas, delete) appear on hover; done / dropped ideas collapse
  into "Selesai (n)"; friendlier empty state. Right-click an idea: Salin (title + note), status, target, priority, repo.
- **Terapkan**: sends the idea to the PM session of its repo so the PM starts on it ("[Widget Ide #N] Terapkan ide:
  …"). Repo: the idea's `repo` field, else a repo label / name named in the title or note ("stack", "tickethub-app",
  "app#12"), else `repos[].keywords`; when unclear it never guesses and asks (repo list with live PMs). Uses the
  repo-PM routing (herdr "<ws>/pm", `repos[].pm`, PM session cwd in `repos[].path`), so tmux works too; no live PM =
  a clear message and the idea is unchanged. A short confirm before sending. CLI: `deskctl ide apply <id> [--repo
  <label>]`, `deskctl ide set <id> repo <label|->`.

### Fixed: copy-paste in widget text fields

- The app has no main menu, so ⌘X ⌘C ⌘V ⌘A ⌘Z ⇧⌘Z never reached text fields. Every widget window and panel (task
  detail, PM popup, replies) now handles them (`EditKeys`); the Prompt editor keeps its own ⌘V (images) and ⌘↩.
  `DeskWidgets --selftest editkeys`.

### Fixed: first steps on a fresh install

- `deskctl audit add` creates `audit.json` when there is none (before: "audit.json belum ada", so a new user's
  first task failed); `deskctl audit list` shows an empty board instead of an error.
- `install.sh` on macOS no longer replaces an installed `DeskWidgets.app` silently: it asks first, keeps it when
  there is no terminal on stdin, and says so with `--yes`. Without a terminal it never opens the app unless `--yes`
  is given. A clear message when `python3` is only the stub of the missing Command Line Tools.
- README Quick start: `./install.sh --cli-only --hooks` when the app comes from the zip/dmg.
- `deskctl config set-backend tmux` warns when tmux is not installed; `deskctl note --help` prints the usage
  instead of saving "--help" as a note; `install.ps1 -PmCwd ~/work/pm` resolves `~`.

### Mobile: what each PM session is working on

- `GET /api/mobile/pm/sessions` items gain `title` (the session's job, from the herdr terminal title without the
  status icon; `""` when unknown) and `since` (ISO time the current `working` / `blocked` status started, `null`
  when idle), so the app can show "PM yang lagi jalan" on Beranda. Existing fields are unchanged.

### Fixed: a PM question from another pane popped up as "PM minta izin"

- Claude Code sends the `permission_prompt` notification for a multiple-choice question (AskUserQuestion) too. A
  popup from a hook event now reads the screen of the pane it came from (herdr/tmux, in the background) and shows
  what is really there: the question with its own options (multi-select, "Type something"), or the permission
  prompt with its options, answered with keys in that pane. A screen without a dialog means it was answered: no
  popup. When the pane cannot be read the popup is neutral ("PM butuh tanggapan", only "Buka terminal"); the old
  "Ya, izinkan" button that pressed Enter blindly (silently picking option 1) is gone.
- Same in the web UI, `/api/dialog/answer` (new action `choose` with `option`) and mobile `pmQuestion` actions
  (`opt-<n>` options). `DeskWidgets --render-screenshots <dir> --pm-dialogs` renders the popups.

### Mobile: PM sessions for the phone

- `GET /api/mobile/pm/sessions`: the PM sessions (tab name, `working` / `blocked` / `idle`, which one gets the next
  message), so the app can show one chat per session.
- `GET /api/mobile/pm/messages?pane=` returns one session's messages.
- `pmQuestion` actions (home and the event stream) carry the `pane` that asked.

### Ngobrol: a spoken conversation with the PM from the phone

- `POST /api/mobile/voice/call` (+ `heartbeat`, `interrupt`, `end`): the phone and the Mac app join one Agora RTC
  channel; the app joins as the "PM voice" bot (uid 90) and publishes only audio made with `say`. Speech to text is
  the existing Agora Real-Time STT. See "Ngobrol" in `docs/mobile-api.md`.
- A `via: "voice"` message during a call reaches the PM tagged `[HP · suara]`; every new `deskctl reply` (or related
  `notify`) is cleaned of markdown, code and URLs and said once. `pmSpeaking` start/end goes to the phone on the RTC
  data stream (and the event stream).
- Calls end at `voice.call.maxMinutes` (15) or after 60 s without a heartbeat. New settings `voice.tts.voice`
  (Damayanti), `voice.tts.rate`, `voice.call.filler`.
- `./fetch-agora-sdk.sh` also downloads the Agora RTC SDK 4.6.4; without it the build works and calls are
  unavailable (`noSDK`). `--selftest voice`.
- **Changed:** Real-Time STT's 300 free minutes are one-time, not monthly. `voice-usage.json` now keeps a running
  total (old months are added up), RTC minutes per month; `usage.resetAt` is `null`.

### MCP hub: one list of MCP servers for every AI tool

- `deskctl mcp list|add|remove|enable|disable|sync|status|import|path`: servers are kept in `mcp.json` (secret values
  in `mcp-secrets.json`, mode 600) and copied to Claude Code (user scope, through the `claude` CLI), Codex, Claude
  Desktop, Cursor and Gemini CLI, whichever are installed.
- Only servers DeskWidgets added are changed or removed. A server of yours with the same name is reported as a
  conflict, never overwritten. Config files are backed up before writing (5 per tool).
- macOS app: cloud menu → **MCP** (enable/disable, add, import, sync, status, open `mcp.json`).

### DeskWidgets Mobile: the Mac side (`deskctl serve --mobile`)

- New `deskctl serve --mobile`: besides `127.0.0.1` the server listens on this Mac's LAN (Wi-Fi) address and, if
  there is one, its Tailscale address, and serves `/api/mobile/*` for the phone app, as written in
  `docs/mobile-api.md`. Nothing is installed on the phone besides the app and nothing is opened to the public
  internet. Other computers only get `/api/mobile/*` and `/api/health`; the web UI and its API stay on localhost.
- Network listeners are HTTPS only, with a self-signed certificate made once by the system's `openssl`
  (`mobile-tls.crt` / `mobile-tls.key`, key mode 600). Its SHA-256 is in the QR code (`fp=`) and the pair answer so
  the app can pin it. The server is announced as `_deskwidgets._tcp` (`dns-sd`) and follows a changed LAN address.
  `--no-lan` leaves the LAN out, `--host <ip>` listens on one address; public addresses are refused.
- Relay for when the phone is away from the Wi-Fi: with `relay.appId` (an Agora project of its own, without App
  Certificate) the Mac app logs in to Agora Signaling and passes requests to `127.0.0.1`, encrypted with AES-256-GCM
  and one key per phone (given at pairing, removed by `deskctl mobile revoke`). Replays, other paths than
  `/api/mobile/*`, pairing and the key itself are refused. Needs the SDK (`./fetch-agora-sdk.sh`, then
  `./build.sh`); without it the build is unchanged. `deskctl mobile status`, and a line in "Sambungkan HP".
- `POST /api/mobile/pm/send` takes `item`, so a question about a task reaches the PM tab that owns it.
- Pairing: `deskctl mobile pair` (QR in the terminal + 6-digit code) or the menu bar › "Sambungkan HP…" in the
  macOS app. A code lasts 5 minutes and works once; 5 wrong codes lock pairing for 5 minutes. Device tokens are
  stored as SHA-256 only (`mobile-devices.json`); `deskctl mobile devices`, `deskctl mobile revoke <id|name>`.
- Endpoints: home, tasks (+ change status), PM chat (sent like the Prompt widget, with sent/received/working/replied),
  actions (PM popups and agent permission prompts), agents (+ read a pane), profile, open a tool, timer, and an
  event stream. A key is sent into an agent pane only when its permission prompt is on screen at that moment and
  "Yes" is the highlighted option.
- Voice: `GET /api/mobile/voice/config` picks `agora` or `device`. With `agora.appId` in config.json and
  `agora-secrets.json` (mode 600: `appCertificate`, `customerId`, `customerSecret`) the Mac issues a short-lived RTC
  token (AccessToken2, stdlib) and starts an Agora Real-Time STT agent over REST; usage is logged in
  `voice-usage.json`. Not configured, low quota (`agora.freeMinutes` 300, `agora.switchAtRemaining` 30) or an Agora
  error → `device` (the phone's own speech recognition). `deskctl mobile voice` shows the current mode.

### A question about a task goes to the tab that works on it

- Fix: a prompt about a task (`[Widget Audit #id] …`) ignored who was working on it and went to the active / picked
  session, or to `terminal.target` with `terminal.follow fixed`, so the question reached a tab with no context.
- Every `deskctl audit` change records the task's `owner` (pane, tab, workspace). Prompts, popup replies and the web
  UI send task text to that pane while it holds a Claude session; otherwise the usual rules, with a note. Tasks
  written earlier use the newest history entry with a pane.
- The destination tab (`→ bug`) is shown next to the send controls; `GET /api/route?item=<id>` for the web UI.

### Only PM sessions count; one task list per profile

- A herdr pane is a PM session only in a `pm.workspaces` workspace (default `["pm"]`). Outside herdr, `pm.cwd` must
  match exactly: worktrees below the home folder no longer count.
- Only permission requests raise a popup; `idle_prompt` and other notifications are logged.
- Marketing and design tasks live in `tasks-marketing.json` / `tasks-design.json`; `deskctl task …` and
  `--profile`.

### Replies go back to the PM session that asked

- Fix: with several PM sessions (Claude Code in different herdr/tmux panes), every reply from the widgets went to the
  single `terminal.target`, so an answer to a question from one tab could land in another tab.
- `deskctl hook`, `notify`, `reply` and the `audit` commands record the origin pane (`HERDR_PANE_ID`, or
  `TMUX_PANE`) and the herdr tab name in what they write. Answers to a PM popup, choice buttons and replies to a PM
  message go to that pane. A closed origin pane: text falls back to the active session with a note in the widget;
  key presses are never redirected.
- New `pm-sessions.json`: the PM sessions that sent a `UserPromptSubmit` / `Notification` hook or a `notify`, newest
  (= active) first, closed panes dropped. `deskctl sessions [--json]`, `deskctl sessions prune`.
- Prompt widget (macOS app): sends to the active session by default and shows its tab (`→ widget`), with a small
  picker for another session. Replies in a conversation go to the pane of its first prompt (`pane`/`tab` in
  `prompt-history.json`).
- New config key `terminal.follow` = `active` (default) | `fixed`; `terminal.target` is now the fallback until a
  session is recorded, or the pinned target with `fixed`.
- PM popup: one per pane (`pm-hook-event.json` keeps the newest event at the top level for older readers, plus
  `events`), shows the tab name and how many other sessions wait. With a screen-reading backend the active session's
  screen is read and other sessions' hooks raise their popups.
- Web UI server: `POST /api/prompt` routes the same way (optional `pane`), `/api/dialog/answer` answers the origin
  pane, `/api/state` has `sessions`; web UI actions never take the server's own pane as their origin.
- `DeskWidgets --selftest routing`; Python tests in `tests/test_routing.py`.

### Dynamic Island (native macOS app)

- Redesign so it looks like part of the hardware: pure black, no outline in any theme (the Comic yellow outline and
  the Anime accent outline are gone), no coloured shadow. With a notch the top edge sits flat on the screen edge,
  the top corners curve inwards like the MacBook notch and the bottom corners are continuous; without a notch it is
  a floating black capsule.
- Motion: one spring (response 0.46, damping 0.76) for width, height and corner radii; content enters with blur +
  scale + fade (the large card's parts staggered) and exits faster; a new event makes the pill bounce before it
  expands; hover in after 120 ms, out after a 300 ms grace. The panel is resized before it grows and after the
  spring settles, and its content view is pinned to the top centre, so the pill is never clipped and does not jump a
  frame. Reduce motion turns it all off; nothing animates while idle.
- Layout: compact = status icon + task number left of the notch, timer (or clock) right of it. Large card: no more
  header row repeating the compact content; date and today's progress sit beside the notch, the task title wraps to
  two lines instead of being cut, a large SF Rounded timer with round buttons, the last PM message (two lines) and
  the alerts. SF Pro / SF Rounded hierarchy with soft grey secondary text; the theme accent only on icons, progress
  and buttons.
- New: an iPhone-style black pill at the top centre of the main screen. On a Mac with a notch it hangs from the notch
  (width from `NSScreen.auxiliaryTopLeftArea` / `auxiliaryTopRightArea`, height from `safeAreaInsets`) with its
  content left and right of it; without a notch it sits just below the menu bar. Non-activating panel above the menu
  bar, on every Space, not in Mission Control / ⌘Tab; it follows screen changes.
- Three states that morph with a spring (width, height, corner radius; content blurs and fades in):
  - **compact** (idle): running task on the left, time left on the timer (rolling digits) or the clock on the right;
    nothing to show = a small pill.
  - **expanded** for 4 seconds on a new event: timer finished, task status changed, PM news (`deskctl notify` /
    `reply`), new PR conflict. A PM question / permission and an agent waiting in herdr keep it expanded until they
    are handled (or ignored from the large card).
  - **large** on hover or click: running task + today's progress, timer with start / pause / reset, last PM message,
    and the alerts, each opening the existing action (PM dialog popup, **Buka pane**, the PR, the task detail).
- Follows the profile (`marketing` / `design`: timer, manual tasks and a reminder 10 minutes before the next calendar
  event; no PM, agents or PRs) and the theme (accent on icons, progress and buttons; fonts; the pill stays black with no outline).
  Honours **Reduce motion**; nothing animates while idle.
- Uses the existing stores and watchers (no new polling); system notifications for the same events stay.
- On by default for old and new configs, in every profile. Menu bar item **Dynamic Island**, or
  `deskctl config disable-widget island` / `enable-widget island`, stored in the new key `widgets.disabled` (so the
  web UI, which rewrites `widgets.enabled`, cannot switch it off by accident). `deskctl config show` prints it; the web
  UI and the desktop app ignore it.
- `DeskWidgets --selftest island` (added to CI), `--selftest island-live [folder]` (shows the real panel for a few
  seconds and checks its position, level and focus), and `--render-screenshots` writes `macos-<theme>-island.png` /
  `macos-<profile>-<theme>-island.png` with all three states, with and without a notch.

### Profiles: Developer, Marketing, Design (native macOS app)

- New config key `profile.name` = `developer` (default) | `marketing` | `design`, switched from the menu bar
  (**Profil**) or with `deskctl config set profile.name <name>`; the app follows without a restart. A config without
  the key behaves exactly as before.
- Each profile has its own default widgets and layout; positions are saved per profile and per theme. `developer`
  keeps `widgets.enabled`; the others use `widgets.byProfile.<name>` (Widget menu, `deskctl config
  enable-widget`/`disable-widget`).
  - `marketing`: Tasks (manual), Calendar, Schedule, Notes, Timer, **Tautan Cepat** (quick links), **Target/KPI**.
  - `design`: Tasks (manual), Notes, Timer, **Palet Warna** (colour palettes), **Moodboard**.
- Outside `developer` there is no Prompt, herdr, emulator, PM/agent popup or PR conflict check; the agent detector,
  the conflict checker and the PM message watcher are stopped.
- Tasks in manual mode (title "Tugas"): add a task, click the status chip (belum → berjalan → selesai) and delete,
  right in the widget and in the detail popup; PR/PM columns and buttons are hidden. Same `audit.json` (fields and
  `history` as written by `deskctl`), so `deskctl audit …` keeps working. A reopened task gets a history entry
  `belum`. Clicking does not start the timer or create calendar blocks.
- New widgets, in Pastel, Anime and Comic: quick links (`links.json`; web address, other URL scheme, or a file/app
  path), targets with progress bars (`kpi.json`; numbers typed the Indonesian way are accepted, e.g. `1.000`,
  `1,5`, `12rb`), colour palettes (`palette.json`; click = copy hex, right click = remove, add from a hex or the
  system colour picker), moodboard (images of the folder in `moodboard.dir`, newest first, at most 60). Files are
  written atomically under the same lock as `deskctl` and reloaded when changed from outside.
- `deskctl links`, `deskctl kpi`, `deskctl palette` (list / add / remove …); `deskctl config show` prints the
  profile; `config set profile.name` rejects unknown names.
- `DeskWidgets --selftest profiles`, and `--render-screenshots <folder> --profile <name|all>`.
- The new widgets and manual Tasks use the same drag handles as the other cards (header / caption box and the empty
  parts of the card), lift and snap while dragged, follow **Kunci posisi**, and fade in / out when a profile switch
  adds or removes them. `--selftest drag` covers them too: hit-testing in all three themes, and synthetic mouse
  events (header drag moves the window, lock holds it, the add button and text fields still take their clicks).
- Web UI and desktop app: unchanged, they ignore the new keys (profiles there come later).

### Native macOS app: widgets can be dragged again, with drag polish and animations

- Fix: in the Pastel and Anime themes a widget could no longer be moved. The drag handle was an AppKit view placed
  *behind* the card header (`.background` under a `.contentShape`), and SwiftUI's hosting view took the click before
  it reached that view, so the drag never started. The handle is now an overlay on the header, and the empty parts of
  a card (Comic: panel / speech bubble) are draggable too. Buttons, text fields, scrolling and the emulator mirror
  keep their clicks.
- Dragging is now done by the app itself instead of `performDrag`: the card lifts slightly (scale + larger shadow),
  snaps to the screen edges and to the edges of nearby widgets within 8 pt (hold ⌘ to move freely, haptic tick on
  trackpads), and the handle shows an open / closed hand. Positions are still saved per theme.
- New menu bar item **Kunci posisi** (off by default, remembered): widgets cannot be moved by accident. "Reset
  posisi" still works while locked.
- Animations, all one-shot so nothing runs while the desktop is idle: widgets fade + scale in when enabled, shown or
  after a theme change and fade out when hidden or disabled; hover feedback on cards, pill / sticker buttons and
  audit rows; timer digits roll (`numericText`); the audit status chip pops when a task changes status. All of them
  are off when macOS "Reduce motion" is on.
- `DeskWidgets --selftest drag`: snap rules, hit-testing of the drag handle in all three themes, and synthetic mouse
  events through `NSWindow.sendEvent` on off-screen windows (drag moves the window, lock holds it, a button on the
  card still clicks).

### "Conflict" badge for PRs that conflict with their base branch

- New: tasks in `review` (and `menunggu-pr` with a PR) whose pull request conflicts with its base branch show a
  **Conflict** / **Konflik** badge, so you know which PR to rebase first. Checked read-only with
  `gh api repos/<owner>/<repo>/pulls/<n> --jq '{mergeable,mergeable_state,state,merged}'`: `mergeable: false` or
  `mergeable_state: "dirty"` is a conflict; `mergeable: null` (GitHub still computing) keeps the previous result and
  asks again next time; merged, closed and clean PRs show no badge. The owner comes from `repos` / `org` in config.
- `deskctl audit conflicts [--once] [--json] [--no-notify]`: the saved result, or a check now. State in
  `pr-conflicts.json` (data folder), shared by every app; a PR that becomes conflicting is notified once and logged to
  today's notes as `#<id> PR <repo#n> konflik` (`notes.autoLog`). Without `gh` or without `gh auth login`: no badges,
  a clear message, exit status 1.
- `deskctl serve` checks in its own thread every `conflicts.interval` seconds (default 300, minimum 60) and right away
  when the set of watched PRs changes; audit items get `conflict` / `conflictPrs` (PR chips `conflict: true`),
  `GET /api/conflicts`. Web UI and desktop app: badge in the task row and the detail (with a "rebase first" hint),
  conflicting PR chip marked, in every theme.
- Native macOS app: runs the same check itself (skipped when another process checked within the interval), badge
  under the status chip in the table and next to it in the detail popup (Pastel, Anime, Comic), warning line under
  the PR buttons, notification when a conflict appears in `pr-conflicts.json`. `DeskWidgets --selftest conflicts
  [check]` tests the rules (and with `check` asks GitHub for real).
- Config: `conflicts.enabled` (default `true`), `conflicts.interval`, `conflicts.notify` (default `true`),
  `conflicts.ghPath` (default: `gh` on PATH, Homebrew or /usr/local).

### "Agent needs you" popup

- New: coding agents (Claude Code) in other **herdr** panes that wait for you raise a popup. Detected: the folder
  trust dialog ("Is this a project you trust? … Yes, I trust this folder"), permission prompts ("Do you want to
  proceed?", edits, connections), and any other menu or question. Read-only: herdr is asked for `pane list`,
  `agent list`, `workspace list`, `tab list` and `pane read --source visible`; nothing is ever typed into a pane.
- `deskctl agents [--once] [--json]`, `deskctl agents dismiss|open <id|pane>` and `deskctl watch-agents [--interval N]
  [--no-notify]`. State in `agent-attention.json` (data folder): one alert per (pane, dialog kind), notified once,
  hidden with "Dismiss" until the kind changes, removed when the pane is no longer blocked.
- `deskctl serve` runs the detector (web UI: corner popup on the dashboard, `GET /api/agents`,
  `POST /api/agents/<id>/open|dismiss`, SSE `agents`); the desktop app opens an always-on-top "agents" popup window;
  the native macOS app runs the same detector itself (floating panel + notification). "Open pane" runs
  `herdr agent focus <pane>` (macOS app: also brings the herdr Terminal window forward); when that fails the command
  is copied. Pastel, Anime and Comic styles.
- Config: `agents.enabled` (default `true`), `agents.interval` (seconds, default 5, minimum 2), `agents.kinds`
  (`trust`, `permission`, `choice`, `other`; default `trust` and `permission` only), `agents.notify`, `agents.source` (`auto`; other backends than herdr report
  "not supported" for now).

### Task statuses "Menunggu PR" and "Hold"

- New status `menunggu-pr` (code finished, PR not opened yet; `review` still means the PR is open):
  `deskctl audit waitpr <id> [note]` resets the timer and ends the open calendar block. `audit review` works from it.
- New status `hold` (paused, not cancelled): `deskctl audit hold <id> [reason]` keeps the previous status and the
  reason (`holdFrom`, `holdReason`, `heldAt`, history `hold`), pauses the task's timer (remaining time saved) and ends
  today's calendar block without creating a new one. `deskctl audit resume <id>` goes back to the previous status
  (default `berjalan`); for berjalan/revisi the timer continues from the remaining time and a new calendar block opens
  (`calKey`), which later status changes end. History entry `lanjut` with `to`.
- `done`/`review`/`cancel` after hold or awaiting PR no longer reset a timer that now belongs to another task, and
  `done` no longer ends a calendar block that already ended. `audit resync` also ends blocks at the first
  `menunggu-pr`/`hold`.
- Web UI and macOS app: badges in all themes (indigo "Menunggu PR" / "Awaiting PR", pale amber "Hold" / "On hold" with
  a pause icon), filter chips with counts (shown when there are such tasks), on-hold rows dimmed with their reason,
  list sorted by status (in progress, awaiting PR, review, on hold, to do, done, cancelled). Detail popup shows the
  hold reason and actions: Resume, Mark awaiting PR, Open PR (web: runs the command; macOS: fills the Prompt box for
  the PM, nothing is sent). Both stay unfinished, so they carry over to the next day; past days derive them from
  history. Server API: `POST /api/audit/<id>/waitpr|hold|resume`.
- `DeskWidgets --render-screenshots <folder> --detail <id>` also renders the detail popup of that task.

### Automatic notes log

- Every task status change made through `deskctl` or the web UI (add, start, waitpr, review with PR, revise with note,
  hold with reason, resume, done with PR, cancel with reason) and every `deskctl notify` (title) adds a line to today's
  notes, e.g. `14:05 #42 → Review · app#817 — <task, max 60 chars>`. An identical line in a row is skipped. Written
  append-only under the same lock as `deskctl note`, so open editors in the app/web keep it (baseline merge).
  Turn off with `deskctl config set notes.autoLog false` (default on).

### Themes in the web UI and desktop app

- Pastel, Anime and Comic themes in the web UI and the desktop app (Windows, Linux, macOS), ported from the native
  app's palettes: Pastel and Anime use the same colours, Comic draws ink outlines, hard offset shadows, halftone
  dots, caption-box titles and speech-bubble badges in plain CSS. Light, Dark and Auto stay available.
- Theme picker in the dashboard header. The choice is stored in `config.json` as `theme.name` (new key allowed in the
  web UI's config API), so every widget window and browser follow it; `deskctl config set theme.name comic` works
  too, and `deskctl config show` prints it. Widget windows (`?widget=`, `?shell=desktop`) keep a transparent page.
- The native macOS app reads `theme.name` at launch, follows changes made elsewhere (without touching the
  wallpaper), writes it when you pick a theme from the menu, and ignores the web-only `auto`/`light`/`dark`.
- `DeskWidgets --render-screenshots <folder>` renders the native widgets per theme to PNG without opening a window.
- README: new Themes section with screenshots made from neutral sample data; `tests/web/theme-check.cjs` checks
  every theme in headless Chromium.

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


### Web UI and cross-platform CLI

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
