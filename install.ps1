<#
.SYNOPSIS
  DeskWidgets CLI installer for Windows (deskctl, Claude Code skill, optional hooks, first config).

.DESCRIPTION
  The desktop widgets themselves come from the .msi / .exe on the Releases page. This script sets up
  the command-line side, the same way install.sh does on macOS and Linux:

    1. checks for Python 3.9+ (py -3, python or python3),
    2. copies deskctl (with its deskwidgets package and web UI) to %LOCALAPPDATA%\DeskWidgets\bin and
       writes deskctl.cmd next to it,
    3. adds that folder to your user PATH,
    4. copies the Claude Code skill to %USERPROFILE%\.claude\skills\deskwidgets,
    5. creates config.json in %APPDATA%\DeskWidgets (or $env:DESKWIDGETS_HOME) if there is none,
    6. optionally merges the PM hooks into %USERPROFILE%\.claude\settings.json (a backup is made first,
       other hooks are left alone; invalid JSON stops the script instead of being overwritten).

  Run it from a clone of the repository:
    powershell -ExecutionPolicy Bypass -File .\install.ps1
    powershell -ExecutionPolicy Bypass -File .\install.ps1 -Yes -Backend tmux -Target pm:0.0 -Hooks
    powershell -ExecutionPolicy Bypass -File .\install.ps1 -Uninstall

.PARAMETER Yes
  Non-interactive: use defaults, no hooks unless -Hooks.
.PARAMETER Hooks
  Install the Claude Code hooks for PM permission/question popups.
.PARAMETER NoHooks
  Skip the hooks question.
.PARAMETER Backend
  Terminal backend to store in config.json (see README, e.g. tmux for tmux inside WSL).
.PARAMETER Target
  Backend target, e.g. a tmux pane "pm:0.0".
.PARAMETER Repo
  GitHub repos for PR chips as owner/name:label (repeatable: -Repo a/b:app,c/d:web).
.PARAMETER PmCwd
  Folder where your PM Claude Code session runs (permission popup filter).
.PARAMETER BinDir
  Where to put deskctl (default %LOCALAPPDATA%\DeskWidgets\bin).
.PARAMETER Uninstall
  Remove deskctl, the PATH entry, the skill and the hooks. Your data folder is kept.
#>
[CmdletBinding()]
param(
  [switch]$Yes,
  [switch]$Hooks,
  [switch]$NoHooks,
  [string]$Backend = "",
  [string]$Target = "",
  [string[]]$Repo = @(),
  [string]$PmCwd = "",
  [string]$BinDir = "",
  [switch]$Uninstall
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version 2.0

$Root = $PSScriptRoot
if (-not $BinDir) { $BinDir = Join-Path $env:LOCALAPPDATA "DeskWidgets\bin" }
$SkillDir = Join-Path $env:USERPROFILE ".claude\skills\deskwidgets"
$Settings = Join-Path $env:USERPROFILE ".claude\settings.json"
if ($env:DESKWIDGETS_HOME) { $DataDir = $env:DESKWIDGETS_HOME } else { $DataDir = Join-Path $env:APPDATA "DeskWidgets" }
$Interactive = (-not $Yes) -and [Environment]::UserInteractive -and -not [Console]::IsInputRedirected

function Say([string]$Message) { Write-Host "==> $Message" -ForegroundColor Cyan }

function Ask([string]$Question, [string]$Default = "") {
  if (-not $Interactive) { return $Default }
  $suffix = ""
  if ($Default) { $suffix = " [$Default]" }
  $answer = Read-Host "$Question$suffix"
  if ([string]::IsNullOrWhiteSpace($answer)) { return $Default }
  return $answer.Trim()
}

function YesNo([string]$Question, [bool]$Default) {
  if (-not $Interactive) { return $Default }
  $hint = "y/N"
  if ($Default) { $hint = "Y/n" }
  $answer = Read-Host "$Question [$hint]"
  if ([string]::IsNullOrWhiteSpace($answer)) { return $Default }
  return $answer.Trim().ToLower().StartsWith("y")
}

# Returns @(program, args...) of a Python 3.9+ interpreter, or $null.
function Find-Python {
  $candidates = @(@("py", "-3"), @("python"), @("python3"))
  foreach ($c in $candidates) {
    $exe = $c[0]
    $rest = @($c | Select-Object -Skip 1)
    if (-not (Get-Command $exe -ErrorAction SilentlyContinue)) { continue }
    try {
      & $exe @rest -c "import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)" 2>$null | Out-Null
      if ($LASTEXITCODE -eq 0) { return ,$c }
    } catch { }
  }
  return $null
}

# Runs a small Python program (from a temp file) with arguments. Returns its exit code.
function Invoke-PythonScript([string[]]$Py, [string]$Code, [string[]]$Arguments) {
  $tmp = [System.IO.Path]::GetTempFileName() + ".py"
  [System.IO.File]::WriteAllText($tmp, $Code, (New-Object System.Text.UTF8Encoding($false)))
  try {
    $rest = @($Py | Select-Object -Skip 1)
    & $Py[0] @rest $tmp @Arguments | Out-Host
    return $LASTEXITCODE
  } finally {
    Remove-Item -Force $tmp -ErrorAction SilentlyContinue
  }
}

function Get-UserPath { return [Environment]::GetEnvironmentVariable("Path", "User") }

function Remove-FromUserPath([string]$Dir) {
  $current = Get-UserPath
  if (-not $current) { return }
  $parts = $current.Split(";") | Where-Object { $_ -and ($_.TrimEnd("\") -ne $Dir.TrimEnd("\")) }
  [Environment]::SetEnvironmentVariable("Path", ($parts -join ";"), "User")
}

# Hook merge / removal, shared with install.sh (same JSON layout). Never overwrites invalid JSON.
$HookMerge = @'
import json, os, shutil, sys, time
# argv: mode (add|remove), settings.json, deskctl script, python program + args
# (no quoted arguments: Windows PowerShell 5.1 mangles embedded quotes for native commands)
mode, path, script, py = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
q = lambda a: '"%s"' % a if (" " in a or "\\" in a) else a
cmd = " ".join(q(a) for a in py) + ' "' + script.replace("\\", "/") + '"'
os.makedirs(os.path.dirname(path), exist_ok=True)
data = {}
if os.path.exists(path):
    with open(path, encoding="utf-8") as f:
        data = json.load(f)            # invalid JSON -> stop, never overwrite
    bak = path + ".bak-" + time.strftime("%Y%m%d-%H%M%S")
    shutil.copy2(path, bak); print("    backup:", bak)
hooks = data.setdefault("hooks", {})
if mode == "add":
    want = {
        "Notification": (None, cmd + " hook"),
        "Stop": (None, cmd + " hook --clear"),
        "UserPromptSubmit": (None, cmd + " hook --clear"),
        "PostToolUse": ("*", cmd + " hook --clear"),
    }
    for event, (matcher, c) in want.items():
        groups = hooks.setdefault(event, [])
        if any("deskctl" in h.get("command", "") and " hook" in h.get("command", "") for g in groups for h in g.get("hooks", [])):
            print("    %s: already present" % event); continue
        g = {"hooks": [{"type": "command", "command": c}]}
        if matcher: g["matcher"] = matcher
        groups.append(g); print("    %s: added" % event)
else:
    for event in list(hooks):
        groups = []
        for g in hooks[event]:
            hs = [h for h in g.get("hooks", []) if not ("deskctl" in h.get("command", "") and " hook" in h.get("command", ""))]
            if hs: groups.append(dict(g, hooks=hs))
        if groups: hooks[event] = groups
        else: del hooks[event]
    if not hooks: data.pop("hooks", None)
    print("    removed DeskWidgets hooks")
tmp = path + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2, ensure_ascii=False); f.write("\n")
os.replace(tmp, path)
'@

$Py = Find-Python

# --- Uninstall -------------------------------------------------------------------------------
if ($Uninstall) {
  Say "Removing DeskWidgets CLI"
  foreach ($f in @("deskctl", "deskctl.cmd")) {
    $p = Join-Path $BinDir $f
    if (Test-Path $p) { Remove-Item -Force $p; Write-Host "    removed $p" }
  }
  foreach ($dir in @("deskwidgets", "web")) {
    $p = Join-Path $BinDir $dir
    if (Test-Path $p) { Remove-Item -Recurse -Force $p }
  }
  Remove-FromUserPath $BinDir
  if (Test-Path $SkillDir) { Remove-Item -Recurse -Force $SkillDir; Write-Host "    removed $SkillDir" }
  if ((Test-Path $Settings) -and (Select-String -Path $Settings -Pattern "deskctl" -Quiet)) {
    if ($Py) { [void](Invoke-PythonScript $Py $HookMerge (@("remove", $Settings, "-") + $Py)) }
    else { Write-Warning "Python not found; remove the deskctl hooks from $Settings by hand." }
  }
  Write-Host "    kept data: $DataDir"
  exit 0
}

# --- 1. Requirements -------------------------------------------------------------------------
Say "Checking requirements"
if (-not $Py) {
  Write-Host "Python 3.9 or newer is required." -ForegroundColor Red
  Write-Host "Install it from https://www.python.org/downloads/ and tick 'Add python.exe to PATH'," -ForegroundColor Red
  Write-Host "or run: winget install Python.Python.3.12   - then open a new PowerShell and run this script again." -ForegroundColor Red
  exit 1
}
$PyDisplay = ($Py -join " ")
Write-Host "    python: $PyDisplay"
$Deskctl = Join-Path $Root "deskctl"
if (-not (Test-Path $Deskctl)) { throw "deskctl not found next to install.ps1 ($Deskctl). Run the script from a clone of the repository." }

# --- 2. deskctl + deskctl.cmd ----------------------------------------------------------------
Say "Installing deskctl -> $BinDir"
New-Item -ItemType Directory -Force -Path $BinDir | Out-Null
Copy-Item -Force $Deskctl (Join-Path $BinDir "deskctl")
# deskctl imports the deskwidgets package next to it; `deskctl serve` serves web/ from there too.
foreach ($dir in @("deskwidgets", "web")) {
  $src = Join-Path $Root $dir
  $dst = Join-Path $BinDir $dir
  if (Test-Path $dst) { Remove-Item -Recurse -Force $dst }
  if (Test-Path $src) {
    Copy-Item -Recurse -Force $src $dst
    Get-ChildItem -Path $dst -Recurse -Directory -Filter "__pycache__" | Remove-Item -Recurse -Force
  }
}
# deskctl.cmd calls the interpreter found above; %~dp0 is the folder of the .cmd file.
$pyCmd = ($Py | ForEach-Object { if ($_ -match "\s") { '"' + $_ + '"' } else { $_ } }) -join " "
$cmdText = "@echo off`r`nset PYTHONUTF8=1`r`n$pyCmd `"%~dp0deskctl`" %*`r`n"
[System.IO.File]::WriteAllText((Join-Path $BinDir "deskctl.cmd"), $cmdText, (New-Object System.Text.ASCIIEncoding))

# --- 3. PATH ---------------------------------------------------------------------------------
$userPath = Get-UserPath
$onPath = $false
if ($userPath) {
  foreach ($p in $userPath.Split(";")) { if ($p.TrimEnd("\") -eq $BinDir.TrimEnd("\")) { $onPath = $true } }
}
if (-not $onPath) {
  if ($userPath) { $newPath = "$userPath;$BinDir" } else { $newPath = $BinDir }
  [Environment]::SetEnvironmentVariable("Path", $newPath, "User")
  Write-Host "    added $BinDir to your user PATH (open a new terminal to use 'deskctl')"
}
$env:Path = "$env:Path;$BinDir"
$DeskctlCmd = Join-Path $BinDir "deskctl.cmd"

# --- 4. Claude Code skill --------------------------------------------------------------------
Say "Installing Claude Code skill -> $SkillDir"
New-Item -ItemType Directory -Force -Path $SkillDir | Out-Null
Copy-Item -Force (Join-Path $Root "skills\deskwidgets\SKILL.md") (Join-Path $SkillDir "SKILL.md")

# --- 5. First config -------------------------------------------------------------------------
$Config = Join-Path $DataDir "config.json"
if (-not (Test-Path $Config)) {
  Say "Creating $Config"
  New-Item -ItemType Directory -Force -Path $DataDir | Out-Null
  & $DeskctlCmd config show | Out-Null
  if (-not $Backend) {
    Write-Host "    How should the widget reach your PM (Claude Code) session? See 'Terminal backends' in the README."
    Write-Host "    Leave empty to keep the default (deskctl picks one); change it later with: deskctl config set-backend ..."
    $Backend = Ask "    Backend" ""
  }
  if ($Backend) {
    if (-not $Target) { $Target = Ask "    Target for $Backend (e.g. a tmux pane pm:0.0; empty = default)" "" }
    & $DeskctlCmd config set-backend $Backend $Target | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "deskctl config set-backend $Backend failed" }
  }
  if ($Repo.Count -eq 0 -and $Interactive) {
    Write-Host "    GitHub repos for PR chips, one per line as owner/name:label (empty line to finish)"
    while ($true) {
      $r = Read-Host "    repo"
      if ([string]::IsNullOrWhiteSpace($r)) { break }
      $Repo += $r.Trim()
    }
  }
  foreach ($r in $Repo) {
    if ($r -match ":") { $name = $r.Split(":")[0]; $label = $r.Substring($r.IndexOf(":") + 1) }
    else { $name = $r; $label = $r.Split("/")[-1] }
    & $DeskctlCmd config add-repo $name $label | Out-Null
  }
  if (-not $PmCwd) { $PmCwd = Ask "    Folder where your PM Claude Code session runs (popup filter; empty = use DESKWIDGETS_ROLE=pm)" "" }
  if ($PmCwd) {
    # Build the JSON list in Python: quoted arguments do not survive Windows PowerShell 5.1.
    # Resolve ~ and relative paths against the PowerShell location ([IO.Path]::GetFullPath uses the process
    # directory and does not know ~); the folder does not have to exist yet.
    $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($PmCwd)
    $setCwd = "import json, subprocess, sys`nsys.exit(subprocess.call([sys.executable, sys.argv[1], 'config', 'set', 'pm.cwd', json.dumps([sys.argv[2]])], stdout=subprocess.DEVNULL))"
    [void](Invoke-PythonScript $Py $setCwd @((Join-Path $BinDir "deskctl"), $full))
  }
} else {
  Say "Keeping existing $Config"
}

# --- 6. Hooks --------------------------------------------------------------------------------
$doHooks = $false
if ($Hooks) { $doHooks = $true }
elseif (-not $NoHooks) { $doHooks = YesNo "Install Claude Code hooks for PM permission/question popups into $Settings?" $false }
if ($doHooks) {
  Say "Merging hooks into $Settings"
  # Claude Code runs hook commands through a shell; call Python directly with forward slashes so
  # the command works from Git Bash as well as cmd.
  $rc = Invoke-PythonScript $Py $HookMerge (@("add", $Settings, (Join-Path $BinDir "deskctl")) + $Py)
  if ($rc -ne 0) { throw "Could not update $Settings (left unchanged)." }
}

Say "Done"
Write-Host "    CLI   : $DeskctlCmd   (new terminal: deskctl config show)"
Write-Host "    Data  : $DataDir"
Write-Host "    Skill : $SkillDir\SKILL.md"
Write-Host "    Next  : - install the desktop app (.msi or -setup.exe) from"
Write-Host "              https://github.com/achfairuz/desk-widgets/releases/latest"
Write-Host "            - add examples\CLAUDE.md.snippet to the CLAUDE.md of your PM project"
Write-Host "            - start your PM session with DESKWIDGETS_ROLE=pm (or set pm.cwd) so only PM pops up dialogs"
