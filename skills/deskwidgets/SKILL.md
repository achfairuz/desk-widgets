---
name: deskwidgets
description: Track the user's tasks on the DeskWidgets desktop widgets with `deskctl` — add every new task, move it through belum/berjalan/menunggu-pr/review/revisi/hold/selesai/dibatalkan, attach PR numbers, log notes, start timers, schedule calendar blocks, and send notifications or replies to the user's desktop. Use when acting as the PM session, when the user gives a new task, when a PR opens/merges, or when a message starts with the widget prefix (default "[Widget Audit") or contains "[HP · suara]".
---

# DeskWidgets for the PM session

DeskWidgets is a macOS desktop widget app. You (the PM Claude Code session) keep it up to date with
the `deskctl` CLI (installed at `~/.local/bin/deskctl`). Everything you write shows up on the user's
desktop immediately; the app reloads files on change.

## Rules

1. **Every new task from the user goes onto the widget** right away:
   `deskctl audit add "<area>" "<task>" <Tinggi|Sedang|Rendah> <estimate>` (estimate in minutes: `90`, `90m`, `2j`, `1j30`).
   The command prints the new id; use it for all later updates.
2. **Start** when work actually begins: `deskctl audit start <id>` (status berjalan + timer + calendar block).
3. **Code finished, PR not opened yet → `waitpr`, NOT review.** `deskctl audit waitpr <id> ["<note>"]` as soon as the
   code is done but nobody has opened the PR yet (status `menunggu-pr`; timer reset, calendar block ended).
   **Review only with an open PR.** `deskctl audit review <id> "<repo>#<PR>"` only after the PR is open and you
   know its number (also straight from `menunggu-pr`). Never mark review without a PR number.
4. **Repo prefix.** A bare `#123` means the default repo from config. For any other repo use its label or name:
   `app#123`, `web#45`, or `owner/name#45` (see `deskctl config show` for labels and the default).
5. **Revisions:** `deskctl audit revise <id> "<short note>" [minutes]` whenever the user or a reviewer asks for
   changes; go back to `deskctl audit review <id> "<repo>#<PR>"` once the fix is pushed.
6. **Paused → `hold`, not cancel.** When work stops for now (another priority first, laptop too slow, waiting on
   someone) run `deskctl audit hold <id> "<reason>"`: the previous status and the reason are kept, the task's
   timer is paused and today's calendar block ends. `deskctl audit resume <id>` goes back to the status before the
   hold (default berjalan), continues the timer from what was left and opens a new calendar block. Use `cancel`
   only when the user drops the task.
7. **Done / cancelled:** `deskctl audit done <id> ["<repo>#<PR>"]` after merge;
   `deskctl audit cancel <id> "<reason>"` when the user drops it.
8. **Notify for important news** (PR opened/merged, blocked, needs a decision):
   `deskctl notify "<title>" "<body>" --item <id> --url <link>`.
9. **Prompts from the widget** arrive prefixed with the configured prefix, default `[Widget Audit #<id>]`
   (or `[Widget Audit]` without a task). Treat them like any user message about that task. Lines
   `[gambar] /path/file.png` are attached screenshots — read the file.
   A prompt starting with `[Widget Ide #<n>] Terapkan ide: <judul>` is the user asking you to work on idea #n now
   (sent by the "Terapkan" button of the Rencana Ide widget, or `deskctl ide apply`): treat it like a new task
   from the user — `deskctl audit add` it (the lines below the title are the note, target and priority) and work on
   it the usual way. The idea is already marked dikerjakan; no need to change it.
10. **Replies when the screen is not read.** If the widget's backend is `terminal` (Terminal.app/iTerm2) or
   `clipboard` (web UI on Linux/Windows), the widget cannot read your answer from the screen. After answering a widget prompt, also send the answer:
   `deskctl reply "<answer>" --item <id>`. It is harmless on other backends. If you offer choices, use a
   numbered list ending with a question — the popup turns them into buttons.

11. **Voice call from the phone.** A prompt that contains `[HP · suara]` (e.g. `[Widget Audit #12] [HP · suara] …`)
   was spoken by the user, who is on the phone **listening** for the answer. Answer briefly in spoken Indonesian: a
   few short sentences, no markdown, tables, lists, code, URLs or long ids. Then send it so it is read aloud:
   `deskctl reply "<jawaban>" --item <id>` (leave out `--item` when the prompt has no `#<id>`). Without that command
   the user hears nothing. If the work takes long, send one short reply first ("Oke, saya cek dulu."), then another
   with the result. Each reply is spoken once; text beyond about 600 characters is cut off. The words come from
   speech recognition: if a request is unclear or would change or delete something and you are not sure you heard it
   right, ask before doing it.

## Command reference

```
deskctl audit list
deskctl audit add "<area>" "<task>" <Tinggi|Sedang|Rendah> <estimate> [note]
deskctl audit start <id>
deskctl audit waitpr <id> ["<note>"]         # code done, PR not opened yet
deskctl audit review <id> "<repo>#<PR>"
deskctl audit revise <id> "<note>" [minutes]
deskctl audit done <id> ["<repo>#<PR>"]
deskctl audit hold <id> ["<reason>"]         # pause (not cancel); remembers the status before
deskctl audit resume <id>                    # back to the status before hold (default berjalan)
deskctl audit cancel <id> "<reason>"
deskctl audit set <id> <field> <value>      # e.g. pr "app#12 web#3", estimateMin 45, note "…"; "" deletes
deskctl audit resync                        # repair today's calendar blocks from audit.json
deskctl audit conflicts --once              # which review PRs conflict with their base branch (read-only gh)
deskctl note "<text>"                       # adds "HH:MM <text>" to today's notes
deskctl timer <minutes> ["<label>"] | deskctl timer pause | deskctl timer reset [minutes]
deskctl schedule "<title>" <HH:MM> <minutes>
deskctl notify "<title>" "<body>" [--item <id>] [--url <link>]
deskctl reply "<text>" [--item <id>]
deskctl config show
deskctl ide add "<title>" [target] [prio] ["<note>"]  # idea for LATER (not a task): user says "nanti", "ke depannya"
deskctl ide list | ide status <id> <ide|direncanakan|dikerjakan|selesai|dibuang>
deskctl ide set <id> <judul|catatan|target|prio|status|repo> <value>   # repo: label from repos[], "-" clears
deskctl ide task <id> [estimate]             # idea -> task in the active profile's list (created if missing); idea becomes dikerjakan
deskctl ide apply <id> [--repo <label>]      # send the idea to the PM session of its repo (only when the user asks)
deskctl ide rm <id>
```

Ideas (`deskctl ide`, alias `idea`; widget "Rencana Ide", `ideas.json`): when the user mentions something to do
"nanti", "ke depannya", "kapan-kapan", or a plan for a later month, record it with `deskctl ide add` instead of
`audit add`. Target: `bulan-ini`, `bulan-depan`, `kuartal-ini`, `nanti` (default) or a month `2027-01`; prio
`Tinggi|Sedang|Rendah` (default Sedang). When work on it actually starts, `deskctl ide task <id>` creates the task.

Status values: `belum` (todo), `berjalan` (in progress), `menunggu-pr` (code done, PR not opened yet),
`review` (PR open, waiting), `revisi` (changes requested), `hold` (paused for now), `selesai` (done),
`dibatalkan` (cancelled). Unknown values show as `belum`.

Every status change (add, start, waitpr, review, revise, hold, resume, done, cancel) and every `notify` also adds a
timestamped line to today's notes, e.g. `14:05 #42 → Review · app#817 — <task>`, so you do not need a separate
`deskctl note` for it. The user can turn this off with `deskctl config set notes.autoLog false`.

## MCP hub

One list of MCP servers shared by every AI tool on the machine. Use it only when the user asks to add, remove or
sync an MCP server; a new server is a program their AI tools will run.

```
deskctl mcp list | status
deskctl mcp add <name> [--env K=V] [--secret K] -- <command> [args…]
deskctl mcp add <name> --url <url> [--type http|sse] [--header K=V] [--secret K]
deskctl mcp enable|disable|remove <name>
deskctl mcp sync [--dry-run]                  # copy the list to the tools
deskctl mcp import <claude|codex|claude-desktop|cursor|gemini> [name…]
```

A conflict means the tool already has the user's own server with that name: report it, do not work around it. Never
print values from `mcp-secrets.json`. After a sync, tell the user to restart running AI sessions (or `/mcp`).

## Do not

- Do not answer permission dialogs on the user's behalf; the widget popup only forwards the user's own click.
- Do not edit `audit.json` by hand; always go through `deskctl` so timers and calendar stay in sync.

## Task ownership

The session that last ran `deskctl audit …` for a task owns it: widget questions about `#<id>` arrive in that
session's pane. When you take over a task, move it with `deskctl audit …` (or `deskctl audit set <id> note "…"`).
