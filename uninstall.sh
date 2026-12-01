#!/bin/bash
# Remove DeskWidgets (macOS / Linux): app, deskctl link, Claude Code skill and hooks. Data is kept unless --purge.
# Windows: install.ps1 -Uninstall. The desktop app (msi/exe/deb/AppImage/dmg) is removed like any other app.
#   ./uninstall.sh [--yes] [--purge] [--app-dir <dir>] [--bin-dir <dir>]
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(pwd)"
YES=0; PURGE=0; APP_DIRS=(/Applications "$HOME/Applications"); BIN_DIR="$HOME/.local/bin"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --yes|-y) YES=1 ;;
    --purge) PURGE=1 ;;
    --app-dir) APP_DIRS=("$2"); shift ;;
    --bin-dir) BIN_DIR="$2"; shift ;;
    -h|--help) sed -n '2,4p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done
[[ -t 0 ]] || YES=1
confirm() { [[ $YES == 1 ]] && return 0; read -r -p "$1 [y/N]: " r || true; [[ "$r" =~ ^[Yy] ]]; }

for d in "${APP_DIRS[@]}"; do
  app="$d/DeskWidgets.app"
  [[ -d "$app" ]] || continue
  for pid in $(pgrep -x DeskWidgets 2>/dev/null || true); do
    exe="$(ps -o comm= -p "$pid" 2>/dev/null || true)"
    [[ "$exe" == "$app/"* ]] && kill "$pid" 2>/dev/null || true
  done
  rm -rf "$app" && echo "removed $app"
done

link="$BIN_DIR/deskctl"
if [[ -L "$link" && "$(readlink "$link")" == "$ROOT/deskctl" ]]; then rm -f "$link" && echo "removed $link"; fi

skill="$HOME/.claude/skills/deskwidgets"
[[ -d "$skill" ]] && rm -rf "$skill" && echo "removed $skill"

SETTINGS="$HOME/.claude/settings.json"
if [[ -f "$SETTINGS" ]] && grep -q "deskctl hook" "$SETTINGS"; then
  python3 - "$SETTINGS" <<'PY'
import json, shutil, sys, time
path = sys.argv[1]
data = json.load(open(path, encoding="utf-8"))
bak = path + ".bak-" + time.strftime("%Y%m%d-%H%M%S"); shutil.copy2(path, bak); print("backup:", bak)
hooks = data.get("hooks", {})
for event in list(hooks):
    groups = []
    for g in hooks[event]:
        hs = [h for h in g.get("hooks", []) if "deskctl hook" not in h.get("command", "")]
        if hs: groups.append(dict(g, hooks=hs))
    if groups: hooks[event] = groups
    else: del hooks[event]
if not hooks: data.pop("hooks", None)
json.dump(data, open(path + ".tmp", "w", encoding="utf-8"), indent=2, ensure_ascii=False)
import os; os.replace(path + ".tmp", path)
print("removed DeskWidgets hooks from", path)
PY
fi

if [[ "$(uname -s)" == Darwin ]]; then DATA="${DESKWIDGETS_HOME:-$HOME/Library/Application Support/DeskWidgets}"
else DATA="${DESKWIDGETS_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/deskwidgets}"; fi
if [[ $PURGE == 1 && -d "$DATA" ]] && confirm "Delete all DeskWidgets data in $DATA (tasks, notes, history)?"; then
  rm -rf "$DATA" && echo "removed $DATA"
else
  echo "kept data: $DATA"
fi
