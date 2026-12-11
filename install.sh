#!/bin/bash
# DeskWidgets installer for macOS and Linux.
#   macOS: build the native SwiftUI app and install it, link `deskctl`, install the Claude Code skill,
#          optionally merge the PM hooks into ~/.claude/settings.json, and create a first config.json.
#   Linux: the same without the app (use the AppImage / .deb from the Releases page for the desktop
#          widgets): `deskctl` -> ~/.local/bin, skill -> ~/.claude/skills, optional hooks, config.json.
#   Windows: use install.ps1.
#
#   ./install.sh                 interactive
#   ./install.sh --yes           non-interactive, defaults (no hooks unless --hooks); replaces an existing app
#   ./install.sh --cli-only --hooks   macOS with the app from the zip/dmg already installed, or Linux
# Options:
#   --app-dir <dir>      macOS: where to put DeskWidgets.app (default /Applications, or ~/Applications)
#   --bin-dir <dir>      where to link deskctl (default ~/.local/bin)
#   --hooks / --no-hooks install (or skip) the Claude Code hooks for PM permission popups
#   --backend <name> --target <t> --app <Terminal|iTerm2>   terminal backend (see README)
#   --repo <owner/name:label>   (repeatable)   --pm-cwd <dir>   PM project folder for hook filtering
#   --no-build           macOS: reuse build/DeskWidgets.app     --no-launch   do not open the app at the end
#   --cli-only           skip the app even on macOS (CLI, skill, config and hooks only)
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(pwd)"

YES=0; HOOKS=""; APP_DIR=""; BIN_DIR="$HOME/.local/bin"; BUILD=1; LAUNCH=1
BACKEND=""; TARGET=""; TERM_APP=""; PM_CWD=""; REPOS=(); CLI_ONLY=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --yes|-y) YES=1 ;;
    --hooks) HOOKS=yes ;;
    --no-hooks) HOOKS=no ;;
    --app-dir) APP_DIR="$2"; shift ;;
    --bin-dir) BIN_DIR="$2"; shift ;;
    --backend) BACKEND="$2"; shift ;;
    --target) TARGET="$2"; shift ;;
    --app) TERM_APP="$2"; shift ;;
    --repo) REPOS+=("$2"); shift ;;
    --pm-cwd) PM_CWD="$2"; shift ;;
    --no-build) BUILD=0 ;;
    --no-launch) LAUNCH=0 ;;
    --cli-only) CLI_ONLY=1 ;;
    -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done
# No terminal (piped, CI, an agent): take the defaults, but never open the app or replace an installed one
# unless --yes was given explicitly.
EXPLICIT_YES=$YES
if [[ ! -t 0 && $YES == 0 ]]; then
  YES=1; LAUNCH=0
  echo "note: no terminal on stdin; using defaults (pass --yes to also replace an installed app and open it)"
fi

say() { printf '\033[1m==>\033[0m %s\n' "$*"; }
ask() { # ask "<question>" "<default>" -> REPLY
  local q="$1" d="${2:-}"
  if [[ $YES == 1 ]]; then REPLY="$d"; return; fi
  read -r -p "$q${d:+ [$d]}: " REPLY || true
  REPLY="${REPLY:-$d}"
}
yesno() { # yesno "<question>" <y|n>
  local d="$2"
  if [[ $YES == 1 ]]; then [[ "$d" == y ]]; return; fi
  read -r -p "$1 [$( [[ $d == y ]] && echo Y/n || echo y/N )]: " REPLY || true
  REPLY="${REPLY:-$d}"; [[ "$REPLY" =~ ^[Yy] ]]
}

# OS: macOS installs the native app; Linux installs the CLI parts only.
# DESKWIDGETS_INSTALL_OS=linux|macos overrides the detection (used by tests).
OS="${DESKWIDGETS_INSTALL_OS:-}"
if [[ -z "$OS" ]]; then
  case "$(uname -s)" in
    Darwin) OS=macos ;;
    Linux) OS=linux ;;
    *) echo "Unsupported system $(uname -s). On Windows run install.ps1 in PowerShell." >&2; exit 1 ;;
  esac
fi
[[ "$OS" == linux ]] && CLI_ONLY=1

# 1. Requirements
say "Checking requirements ($OS)"
command -v python3 >/dev/null || {
  if [[ "$OS" == macos ]]; then echo "python3 is required (comes with the Xcode Command Line Tools: xcode-select --install)" >&2
  else echo "python3 (3.9 or newer) is required, e.g. sudo apt install python3" >&2; fi
  exit 1
}
if ! python3 -c pass >/dev/null 2>&1; then
  # On macOS /usr/bin/python3 is only a stub until the Command Line Tools are installed.
  if [[ "$OS" == macos ]]; then echo "python3 does not run yet: install the Xcode Command Line Tools with  xcode-select --install  and run this installer again" >&2
  else echo "python3 is installed but does not run: $(python3 -V 2>&1 | head -1)" >&2; fi
  exit 1
fi
python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)' || { echo "Python 3.9 or newer is required (found $(python3 -V 2>&1))" >&2; exit 1; }
if [[ $CLI_ONLY == 0 ]]; then
  ver="$(sw_vers -productVersion 2>/dev/null || echo 0)"
  [[ "${ver%%.*}" -ge 14 ]] || { echo "macOS 14 (Sonoma) or newer is required for the native app (found $ver); use --cli-only or the desktop app from the Releases page" >&2; exit 1; }
  xcrun --find swiftc >/dev/null 2>&1 || { echo "Swift compiler not found. Install Xcode Command Line Tools: xcode-select --install" >&2; exit 1; }
fi

# 2. Build + install the app (macOS only)
if [[ $CLI_ONLY == 0 ]]; then
  if [[ -z "$APP_DIR" ]]; then
    if [[ -w /Applications ]]; then APP_DIR=/Applications; else APP_DIR="$HOME/Applications"; fi
  fi
  # Never replace an installed (maybe running) app without saying so.
  if [[ -d "$APP_DIR/DeskWidgets.app" ]]; then
    running=""
    for pid in $(pgrep -x DeskWidgets 2>/dev/null || true); do
      exe="$(ps -o comm= -p "$pid" 2>/dev/null || true)"
      [[ "$exe" == "$APP_DIR/DeskWidgets.app/"* ]] && running=" (running now; it will be quit)"
    done
    echo "    $APP_DIR/DeskWidgets.app already exists$running."
    if [[ ! -t 0 && $EXPLICIT_YES == 0 ]]; then
      echo "    Keeping it (no terminal). Use --yes to replace it, or --cli-only to skip the app." >&2
      CLI_ONLY=1
    elif [[ $EXPLICIT_YES == 1 ]]; then
      echo "    Replacing it with a build of this checkout (--yes)."
    elif ! yesno "    Replace it with a build of this checkout?" n; then
      echo "    Keeping the installed app; installing the CLI parts only."
      CLI_ONLY=1
    fi
  fi
fi
if [[ $CLI_ONLY == 0 ]]; then
  if [[ $BUILD == 1 ]]; then
    say "Building DeskWidgets.app"
    DESKWIDGETS_APP_DIR="$APP_DIR" ./build.sh
  fi
  [[ -d build/DeskWidgets.app ]] || { echo "build/DeskWidgets.app missing; run without --no-build" >&2; exit 1; }
  say "Installing to $APP_DIR/DeskWidgets.app"
  mkdir -p "$APP_DIR"
  # Quit only the copy we are about to replace.
  for pid in $(pgrep -x DeskWidgets 2>/dev/null || true); do
    exe="$(ps -o comm= -p "$pid" 2>/dev/null || true)"
    if [[ "$exe" == "$APP_DIR/DeskWidgets.app/"* ]]; then kill "$pid" 2>/dev/null || true; sleep 1; fi
  done
  rm -rf "$APP_DIR/DeskWidgets.app"
  cp -R build/DeskWidgets.app "$APP_DIR/DeskWidgets.app"
fi

# 3. deskctl on PATH
say "Linking deskctl -> $BIN_DIR/deskctl"
mkdir -p "$BIN_DIR"
ln -sf "$ROOT/deskctl" "$BIN_DIR/deskctl"
case ":$PATH:" in *":$BIN_DIR:"*) ;; *) echo "    note: $BIN_DIR is not on your PATH; add it to your shell profile." ;; esac
DESKCTL="$BIN_DIR/deskctl"

# 4. Claude Code skill
SKILL_DIR="$HOME/.claude/skills/deskwidgets"
say "Installing Claude Code skill -> $SKILL_DIR"
mkdir -p "$SKILL_DIR"
cp skills/deskwidgets/SKILL.md "$SKILL_DIR/SKILL.md"

# 5. First config
# Data folder: $DESKWIDGETS_HOME, else ~/Library/Application Support/DeskWidgets (macOS) or
# $XDG_DATA_HOME/deskwidgets, default ~/.local/share/deskwidgets (Linux). Check before running deskctl: it writes a default config.
if [[ "$OS" == macos ]]; then DATA="${DESKWIDGETS_HOME:-$HOME/Library/Application Support/DeskWidgets}"
else DATA="${DESKWIDGETS_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/deskwidgets}"; fi
FRESH=0; [[ -f "$DATA/config.json" ]] || FRESH=1
CONFIG="$("$DESKCTL" config path 2>/dev/null || true)"
[[ -n "$CONFIG" ]] || CONFIG="$DATA/config.json"
DATA="$(dirname "$CONFIG")"
if [[ $FRESH == 1 ]]; then
  say "Creating $CONFIG"
  mkdir -p "$DATA"
  "$DESKCTL" config show >/dev/null       # writes a neutral default
  if [[ -z "$BACKEND" ]]; then
    def=tmux
    [[ "$OS" == macos ]] && def=terminal
    if command -v herdr >/dev/null || [[ -x "$HOME/.local/bin/herdr" ]]; then def=herdr; elif command -v tmux >/dev/null; then def=tmux; fi
    echo "    How should the widget reach your PM (Claude Code) session?"
    echo "      herdr    - herdr pane or agent name (reads the screen: replies + permission dialogs)"
    echo "      tmux     - tmux target session:window.pane (reads the screen)"
    if [[ "$OS" == macos ]]; then
      echo "      terminal - Terminal.app / iTerm2 via AppleScript (no screen reading; replies via 'deskctl reply')"
    fi
    echo "      (other backends: see 'deskctl config set-backend' in the README)"
    ask "    Backend" "$def"; BACKEND="$REPLY"
  fi
  if [[ "$BACKEND" == terminal && "$OS" != macos ]]; then echo "the terminal backend (AppleScript) is macOS only" >&2; exit 2; fi
  if [[ -z "$TARGET" ]]; then
    case "$BACKEND" in
      herdr) ask "    herdr pane id or agent name of the PM session (e.g. w1:p2)" "" ;;
      tmux) ask "    tmux target of the PM session (e.g. pm:0.0)" "" ;;
      terminal) ask "    Terminal tab: empty = front tab, '<window>:<tab>' or a tty like /dev/ttys003" "" ;;
    esac
    TARGET="$REPLY"
  fi
  if [[ "$BACKEND" == terminal && -z "$TERM_APP" ]]; then ask "    Terminal app (Terminal or iTerm2)" "Terminal"; TERM_APP="$REPLY"; fi
  args=(config set-backend "$BACKEND" "$TARGET"); [[ -n "$TERM_APP" ]] && args+=(--app "$TERM_APP")
  "$DESKCTL" "${args[@]}" >/dev/null
  if [[ ${#REPOS[@]} -eq 0 && $YES == 0 ]]; then
    echo "    GitHub repos for PR chips, one per line as owner/name:label (empty line to finish)"
    while true; do read -r -p "    repo: " r || break; [[ -z "$r" ]] && break; REPOS+=("$r"); done
  fi
  for r in "${REPOS[@]+"${REPOS[@]}"}"; do
    "$DESKCTL" config add-repo "${r%%:*}" "$( [[ "$r" == *:* ]] && echo "${r#*:}" || echo "${r##*/}" )" >/dev/null
  done
  if [[ -z "$PM_CWD" ]]; then ask "    Folder where your PM Claude Code session runs (for the permission popup filter; empty = use DESKWIDGETS_ROLE=pm)" ""; PM_CWD="$REPLY"; fi
  if [[ -n "$PM_CWD" ]]; then
    "$DESKCTL" config set pm.cwd "$(python3 -c 'import json,sys,os; print(json.dumps([os.path.abspath(os.path.expanduser(sys.argv[1]))]))' "$PM_CWD")" >/dev/null
  fi
  if yesno "    Enable the Android emulator mirror widget (needs adb)?" n; then "$DESKCTL" config enable-widget emulator >/dev/null; fi
else
  say "Keeping existing $CONFIG"
  "$DESKCTL" config show | head -3 | sed 's/^/    /'
fi

# 6. Hooks
if [[ -z "$HOOKS" ]]; then
  if yesno "Install Claude Code hooks for PM permission/question popups into ~/.claude/settings.json?" n; then HOOKS=yes; else HOOKS=no; fi
fi
if [[ "$HOOKS" == yes ]]; then
  SETTINGS="$HOME/.claude/settings.json"
  say "Merging hooks into $SETTINGS"
  python3 - "$SETTINGS" "$DESKCTL" <<'PY'
import json, os, shutil, sys, time
path, deskctl = sys.argv[1], sys.argv[2]
os.makedirs(os.path.dirname(path), exist_ok=True)
data = {}
if os.path.exists(path):
    with open(path, encoding="utf-8") as f:
        data = json.load(f)            # invalid JSON -> stop, never overwrite
    bak = path + ".bak-" + time.strftime("%Y%m%d-%H%M%S")
    shutil.copy2(path, bak); print("    backup:", bak)
hooks = data.setdefault("hooks", {})
want = {
    "Notification": (None, deskctl + " hook"),
    "Stop": (None, deskctl + " hook --clear"),
    "UserPromptSubmit": (None, deskctl + " hook --clear"),
    "PostToolUse": ("*", deskctl + " hook --clear"),
}
for event, (matcher, cmd) in want.items():
    groups = hooks.setdefault(event, [])
    if any("deskctl hook" in h.get("command", "") for g in groups for h in g.get("hooks", [])):
        print("    %s: already present" % event); continue
    g = {"hooks": [{"type": "command", "command": cmd}]}
    if matcher: g["matcher"] = matcher
    groups.append(g); print("    %s: added" % event)
tmp = path + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2, ensure_ascii=False); f.write("\n")
os.replace(tmp, path)
PY
fi

say "Done"
if [[ $CLI_ONLY == 0 ]]; then
  cat <<EOF
    App     : $APP_DIR/DeskWidgets.app   (menu bar cloud icon -> Widget / Pengaturan)
    CLI     : $DESKCTL   (try: deskctl config show)
    Skill   : $SKILL_DIR/SKILL.md
    Next    : - allow Calendar + Notifications when macOS asks
              - add examples/CLAUDE.md.snippet to the CLAUDE.md of your PM project
              - start your PM session with DESKWIDGETS_ROLE=pm (or set pm.cwd) so only PM pops up dialogs
EOF
  if [[ $LAUNCH == 1 ]] && yesno "Open DeskWidgets now?" y; then open "$APP_DIR/DeskWidgets.app"; fi
else
  cat <<EOF
    CLI     : $DESKCTL   (try: deskctl config show)
    Data    : $DATA
    Skill   : $SKILL_DIR/SKILL.md
    Next    : - get the app from https://github.com/achfairuz/desk-widgets/releases/latest
                (macOS: DeskWidgets-macOS.zip or the .dmg; Linux: AppImage or .deb), unless it is installed
              - add examples/CLAUDE.md.snippet to the CLAUDE.md of your PM project
              - start your PM session with DESKWIDGETS_ROLE=pm (or set pm.cwd) so only PM pops up dialogs
EOF
fi
