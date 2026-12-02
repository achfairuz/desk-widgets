"""PR conflict check: which tasks have a pull request that conflicts with its base branch.

    deskctl audit conflicts [--once] [--json] [--no-notify]

Tasks in `review` (and `menunggu-pr` when they already name a PR) are checked with the GitHub CLI:

    gh api repos/<owner>/<repo>/pulls/<n> --jq '{mergeable,mergeable_state,state,merged}'

- mergeable false or mergeable_state "dirty"  → conflict ("Konflik" badge)
- mergeable null (GitHub is still computing)  → unknown: the previous result stays, checked again next time
- merged / closed / clean                     → no badge

READ-ONLY on GitHub: only `gh api` GET requests. Without gh or without `gh auth login` no badge is shown and
the reason is saved as `problem`.

State lives in <data>/pr-conflicts.json (shared with `deskctl serve` and the macOS app, which runs the same check):

    {"version": 1, "updatedAt": "...", "checkedAt": "...", "problem": null,
     "prs": [{"item": "40", "pr": "my-app#821", "state": "conflict", "mergeableState": "dirty",
              "since": "...", "checkedAt": "...", "error": "..."}]}

`since` is when the PR became conflicting: a PR is notified (and logged to today's notes as
"#<id> PR <repo#n> konflik") once, when it turns into a conflict; it is notified again only after it was clean.
"""

import datetime
import json
import os
import shutil

from . import backends, core

DEFAULT_INTERVAL = 300
MIN_INTERVAL = 60
# Statuses whose PR is watched. selesai/dibatalkan/hold/… drop their entries (badge disappears).
WATCHED = ("review", "menunggu-pr")
STATES = ("conflict", "clean", "unknown", "merged", "closed", "error")
GH_PATHS = ("/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh")


# ---------------------------------------------------------------------------------------------------------
# Config


def settings(c=None):
    """Effective `conflicts` settings: enabled, interval (s), notify, ghPath."""
    if c is None:
        try:
            c = core.load_config()
        except core.DeskError:
            c = {}
    a = c.get("conflicts") if isinstance(c.get("conflicts"), dict) else {}
    try:
        iv = float(a.get("interval", DEFAULT_INTERVAL))
    except (TypeError, ValueError):
        iv = DEFAULT_INTERVAL
    return {"enabled": a.get("enabled", True) is not False, "interval": max(MIN_INTERVAL, iv),
            "notify": a.get("notify", True) is not False, "ghPath": str(a.get("ghPath") or "")}


def gh_path(c=None):
    p = settings(c)["ghPath"]
    if p:
        return p if os.access(p, os.X_OK) else None
    return shutil.which("gh") or next((x for x in GH_PATHS if os.access(x, os.X_OK)), None)


# ---------------------------------------------------------------------------------------------------------
# Which PRs


def repo_of(c, repo):
    """(owner, name) for the repo part of a PR key ("my-app", "app", "org/repo"), else None."""
    if not repo:
        repo = core.eff(c)["default"]
    if not repo:
        return None
    r = core.find_repo(c, repo)
    if r and r["owner"]:
        return r["owner"], r["name"]
    if "/" in repo:
        owner, name = repo.split("/", 1)
        return owner, name
    if c.get("org"):
        return str(c["org"]), repo
    return None


def targets(c, items):
    """[{"item", "pr", "owner", "repo", "number"}] for every PR of a task in review / menunggu-pr."""
    out, seen = [], set()
    for it in items or []:
        if not isinstance(it, dict) or it.get("status") not in WATCHED or not it.get("pr"):
            continue
        iid = str(it.get("id"))
        for key in core.pr_keys(str(it["pr"]), c):
            repo, n = key.rsplit("#", 1)
            r = repo_of(c, repo)
            if not r or (iid, key) in seen:
                continue
            seen.add((iid, key))
            out.append({"item": iid, "pr": key, "owner": r[0], "repo": r[1], "number": n})
    return out


def item_keys(c, it):
    """PR keys of one task while it is watched (else [])."""
    if not isinstance(it, dict) or it.get("status") not in WATCHED or not it.get("pr"):
        return []
    return core.pr_keys(str(it["pr"]), c)


# ---------------------------------------------------------------------------------------------------------
# GitHub answer → state


def classify(obj):
    """{"state", "mergeableState"} for the JSON of `gh api …/pulls/<n> --jq '{mergeable,…}'`."""
    if not isinstance(obj, dict):
        return {"state": "unknown", "mergeableState": ""}
    ms = str(obj.get("mergeable_state") or "")
    if obj.get("merged") is True:
        st = "merged"
    elif str(obj.get("state") or "open").lower() != "open":
        st = "closed"
    elif obj.get("mergeable") is False or ms == "dirty":
        st = "conflict"
    elif obj.get("mergeable") is None:
        st = "unknown"   # GitHub computes mergeability in the background: ask again later
    else:
        st = "clean"
    return {"state": st, "mergeableState": ms}


def auth_problem(status, out, err):
    text = (err or "") + "\n" + (out or "")
    low = text.lower()
    if status == 4 or "gh auth login" in low or "not logged" in low or "authentication required" in low \
            or "bad credentials" in low or "http 401" in low:
        return "gh belum login ke GitHub (jalankan: gh auth login)"
    return None


class Gh(object):
    """Asks GitHub through the gh CLI (one GET per PR)."""

    def __init__(self, exe, runner=None):
        self.exe = exe
        self.runner = runner or backends.run

    def pull(self, owner, repo, number):
        """(obj, error, problem): problem = gh cannot be used at all (no auth) → stop the whole pass."""
        cmd = backends.Cmd(self.exe, ["api", "repos/%s/%s/pulls/%s" % (owner, repo, number), "--jq",
                                      "{mergeable,mergeable_state,state,merged}"])
        st, out, err = self.runner(cmd, 20)
        if st != 0:
            p = auth_problem(st, out, err)
            msg = " ".join((err or out or "").split())[:200] or "gh gagal (exit %s)" % st
            return None, msg, p
        try:
            return json.loads(out), None, None
        except ValueError:
            return None, "gh: keluaran tidak dikenal", None


# ---------------------------------------------------------------------------------------------------------
# State (pr-conflicts.json)


def state_path():
    return core.path("pr-conflicts.json")


def read_state():
    d = core.load_or(state_path(), {})
    if not isinstance(d, dict):
        d = {}
    prs = d.get("prs") if isinstance(d.get("prs"), list) else []
    d["prs"] = [e for e in prs if isinstance(e, dict) and e.get("item") is not None and e.get("pr")]
    return d


def merge(prev, wanted, results, now=None):
    """(entries, fresh) from the previous entries, the PRs to watch now and the answers per PR key.

    results: {pr key: {"state", "mergeableState"} | {"error": msg}}; a key missing from results was not asked.
    - unknown (mergeable null), error or not asked → previous state kept (badge does not flicker)
    - conflict → `since` kept while it stays conflicting; a new conflict is listed in `fresh` (notify once)
    - PRs no longer watched (task done, cancelled, PR changed) → dropped
    """
    now = now or core.now_iso()
    old = {(str(e.get("item")), e.get("pr")): e for e in prev or []}
    entries, fresh = [], []
    for t in wanted:
        k = (t["item"], t["pr"])
        o = old.get(k) or {}
        r = results.get(t["pr"])
        e = {"item": t["item"], "pr": t["pr"]}
        if r and not r.get("error") and r.get("state") != "unknown":
            e["state"] = r["state"]
            e["mergeableState"] = r.get("mergeableState", "")
            e["checkedAt"] = now
        else:
            e["state"] = o.get("state") or "unknown"
            if o.get("mergeableState"):
                e["mergeableState"] = o["mergeableState"]
            if o.get("checkedAt"):
                e["checkedAt"] = o["checkedAt"]
            if r and r.get("error"):
                e["error"] = r["error"]
        if e["state"] == "conflict":
            if o.get("state") == "conflict":
                e["since"] = o.get("since") or now
            else:
                e["since"] = now
                fresh.append(e)
        entries.append(e)
    return entries, fresh


def _write_state(entries, problem, checked):
    prev = core.load_or(state_path(), None)
    st = {"version": 1, "updatedAt": core.now_iso(), "problem": problem, "prs": entries,
          "checkedAt": checked or (prev.get("checkedAt") if isinstance(prev, dict) else None)}
    # Rewrite only when something besides the timestamps changed (watchers compare mtimes), or a check ran.
    def strip(d):
        if not isinstance(d, dict):
            return None
        return {"problem": d.get("problem"), "prs": [{k: v for k, v in e.items() if k != "checkedAt"}
                                                     for e in d.get("prs") or [] if isinstance(e, dict)]}
    if strip(prev) != strip(st) or checked:
        core.write_atomic(state_path(), st)
    return st


def notification(e):
    return "PR konflik", "#%s PR %s konflik dengan base branch: rebase dulu" % (e["item"], e["pr"])


def is_due(st, interval, now=None):
    """True when the last check (by any process: serve, the macOS app, the CLI) is older than `interval`."""
    t = core.parse_iso(st.get("checkedAt")) if isinstance(st, dict) and st.get("checkedAt") else None
    if t is None:
        return True
    now = now or datetime.datetime.now(datetime.timezone.utc)
    return (now - t).total_seconds() >= interval * 0.95


def check_once(c=None, runner=None, notify=True, os_level=None, items=None):
    """One pass over every watched PR: update pr-conflicts.json, notify + log new conflicts.

    Returns {"state", "fresh", "asked"}. os_level None: a system notification unless the macOS app runs (it notifies
    from the state file itself).
    """
    if c is None:
        c = core.load_config()
    s = settings(c)
    if not s["enabled"]:
        with core.locked():
            st = _write_state([], "cek konflik PR dimatikan (conflicts.enabled = false)", None)
        return {"state": st, "fresh": [], "asked": 0}
    if items is None:
        items = core.audit_read()["items"]
    wanted = targets(c, items)
    if runner is None and backends.dry_run():
        # DESKWIDGETS_DRY_RUN: gh is not called and the saved state stays as it is (UI tests seed it).
        st = read_state()
        st["problem"] = "dry run: gh tidak dipanggil"
        return {"state": st, "fresh": [], "asked": 0}
    exe = gh_path(c) if runner is None else (gh_path(c) or "gh")
    problem = None
    results = {}
    if not exe:
        problem = ("gh (GitHub CLI) tidak ditemukan: pasang dari https://cli.github.com lalu gh auth login, "
                   "atau atur conflicts.ghPath")
    else:
        gh = Gh(exe, runner)
        for t in wanted:
            if t["pr"] in results:
                continue
            obj, err, prob = gh.pull(t["owner"], t["repo"], t["number"])
            if prob:
                problem = prob
                break
            results[t["pr"]] = {"error": err} if err else classify(obj)
    with core.locked():
        prev = read_state()
        if problem:
            # No gh / no login: show no badge at all (the reason is in `problem`).
            entries, fresh = [], []
        else:
            entries, fresh = merge(prev["prs"], wanted, results)
        st = _write_state(entries, problem, None if problem else core.now_iso())
    for e in fresh:
        core.note_autolog("#%s PR %s konflik" % (e["item"], e["pr"]))
    if notify and s["notify"]:
        if os_level is None:
            os_level = not core._app_running()
        for e in fresh[:3]:
            t, b = notification(e)
            backends.notify_os(t, b, os_level=os_level)
    return {"state": st, "fresh": fresh, "asked": len(results)}


# ---------------------------------------------------------------------------------------------------------
# For the UIs


def conflicts_by_item(st, c, items):
    """{item id: [pr keys]} of tasks that still name a conflicting PR and are still watched."""
    bad = {}
    for e in (st or {}).get("prs") or []:
        if e.get("state") == "conflict":
            bad.setdefault(str(e["item"]), set()).add(e["pr"])
    out = {}
    for it in items or []:
        iid = str(it.get("id")) if isinstance(it, dict) else None
        if iid not in bad:
            continue
        keys = [k for k in item_keys(c, it) if k in bad[iid]]
        if keys:
            out[iid] = keys
    return out


def public(st):
    return {"problem": st.get("problem"), "updatedAt": st.get("updatedAt"), "checkedAt": st.get("checkedAt"),
            "prs": st.get("prs") or [], "settings": settings()}


LABELS = {"conflict": "KONFLIK", "clean": "bersih", "unknown": "belum tahu", "merged": "merged",
          "closed": "ditutup", "error": "gagal"}


def describe(e):
    since = ""
    if e.get("state") == "conflict" and e.get("since"):
        t = core.parse_iso(e["since"])
        since = "  (sejak %s)" % t.astimezone().strftime("%d/%m %H:%M") if t else ""
    err = ("  ! " + e["error"]) if e.get("error") else ""
    return "#%-5s %-28s %s%s%s" % (e["item"], e["pr"], LABELS.get(e.get("state"), e.get("state")), since, err)
