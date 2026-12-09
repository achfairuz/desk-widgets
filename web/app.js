// DeskWidgets web UI: boot, header, layout (dashboard or single widget), PM dialog modal and settings.
import { h, replace, clear, debounce } from "./dom.js";
import { t, getLang, setLang, LANGS } from "./i18n.js";
import { api, captureToken, getToken, setToken, setAuthHandler, connectEvents } from "./api.js";
import { button, field, modal, toast, empty, toastHost } from "./ui.js";
import { createAudit } from "./w-audit.js";
import { createSchedule, createTimer, createNotes, createMessages, createPmDialog, dialogContent, dialogKindText } from "./w-misc.js";
import { createPrompt, draft } from "./w-prompt.js";
import { createAgents, syncAgentPopup } from "./w-agents.js";

const FACTORIES = {
  audit: createAudit,
  schedule: createSchedule,
  timer: createTimer,
  notes: createNotes,
  prompt: createPrompt,
  messages: createMessages,
  pmdialog: createPmDialog,
  agents: createAgents,
};
const DASHBOARD_ORDER = ["pmdialog", "audit", "prompt", "timer", "schedule", "notes", "messages"];
const CONFIG_WIDGETS = ["audit", "calendar", "schedule", "timer", "notes", "prompt", "pmDialog", "herdr", "emulator"];
const MAC_ONLY = ["herdr", "emulator"];
const BACKENDS = ["herdr", "tmux", "terminal", "clipboard"];

const params = new URLSearchParams(location.search);
const single = (params.get("widget") || "").toLowerCase();
const root = document.getElementById("app");

let state = null;
let stateAt = 0;
let mounted = [];
let conn = "connecting";
let events = null;
let authFailed = false;

// -- theme ----------------------------------------------------------------------------------------------

const THEME_KEY = "deskwidgets.theme";
// auto/light/dark follow the system or force a mode; pastel/anime/comic port the native app's themes.
const THEMES = ["auto", "light", "dark", "pastel", "anime", "comic"];
function getTheme() {
  try {
    const v = localStorage.getItem(THEME_KEY);
    return THEMES.includes(v) ? v : "auto";
  } catch {
    return "auto";
  }
}
function applyTheme(v) {
  if (v === "auto") delete document.documentElement.dataset.theme;
  else document.documentElement.dataset.theme = v;
  const sel = document.getElementById("theme-sel");
  if (sel) sel.value = v;
}
function setTheme(v) {
  try {
    localStorage.setItem(THEME_KEY, v);
  } catch {
    /* ignore */
  }
  applyTheme(v);
}
applyTheme(getTheme());

// config.json `theme.name` is shared by every window (desktop app, browsers, `deskctl config set theme.name comic`).
// localStorage only gives the first paint; a changed config value wins.
let configTheme = null;
function syncThemeFromConfig(cfg) {
  const name = cfg && typeof cfg.theme === "string" ? cfg.theme : "";
  if (!THEMES.includes(name) || name === configTheme) return;
  configTheme = name;
  if (name !== getTheme()) setTheme(name);
}
async function chooseTheme(v) {
  setTheme(v);
  configTheme = v;
  try {
    await api("POST", "/config", { key: "theme.name", value: v });
  } catch {
    /* older server or offline: the choice still applies to this browser */
  }
}

if (params.get("transparent") === "1") document.documentElement.classList.add("transparent");
// Desktop shell (Tauri): ?shell=desktop or a dw-desktop class set by the shell → transparent window background.
if (params.get("shell") === "desktop") document.documentElement.classList.add("dw-desktop");
if (single) document.documentElement.classList.add("single");

// -- context passed to widgets --------------------------------------------------------------------------

const ctx = {
  state: () => state,
  stateAt: () => stateAt,
  lang: () => getLang(),
  toast,
  refresh: () => refreshNow(),
  askPm(itemId) {
    const p = mounted.find((w) => w.id === "prompt");
    if (p) p.selectItem(itemId);
    else {
      draft.item = itemId;
      toast(t("act.askPm"), "#" + itemId, "info", 3000);
    }
  },
};

// -- state loading --------------------------------------------------------------------------------------

let inflight = null;
let again = false;
async function loadState(topics = null) {
  if (inflight) {
    again = true;
    return inflight;
  }
  inflight = (async () => {
    try {
      const s = await api("GET", "/state");
      state = s;
      stateAt = Date.now();
      syncThemeFromConfig(s.config);
      authFailed = false;
      render(topics);
    } catch (e) {
      if (e.status !== 401 && !state) showFatal(e.message);
    } finally {
      inflight = null;
      if (again) {
        again = false;
        loadState(null);
      }
    }
  })();
  return inflight;
}
function refreshNow() {
  return loadState(null);
}
let pendingTopics = new Set();
const refreshSoon = debounce(() => {
  const topics = [...pendingTopics];
  pendingTopics = new Set();
  loadState(topics.length ? topics : null);
}, 120);

// -- notifications --------------------------------------------------------------------------------------

function onNotify(n) {
  const title = String((n && n.title) || "DeskWidgets");
  const body = String((n && n.body) || "");
  toast(title, body, "info", 8000);
  try {
    if ("Notification" in window && Notification.permission === "granted" && document.hidden) new Notification(title, { body, tag: "deskwidgets" });
  } catch {
    /* ignore */
  }
}

// -- header ---------------------------------------------------------------------------------------------

function connDot() {
  const label = t("conn." + conn);
  return h(`span.conn.conn-${conn}`, { role: "img", "aria-label": label, title: label });
}

function header() {
  const theme = getTheme();
  const be = (state && state.backend) || {};
  const langSel = h(
    "select.lang",
    { "aria-label": t("lang.label"), onchange: (ev) => {
      setLang(ev.target.value);
      remount();
    } },
    LANGS.map((l) => h("option", { value: l.id, selected: l.id === getLang() }, l.id.toUpperCase()))
  );
  langSel.value = getLang();
  const themeSel = h(
    "select.theme-sel#theme-sel",
    { "aria-label": t("theme.label"), title: t("theme.label"), onchange: (ev) => chooseTheme(ev.target.value) },
    THEMES.map((v) => h("option", { value: v, selected: v === theme }, t("theme." + v)))
  );
  themeSel.value = theme;
  const tools = [themeSel, langSel];
  if ("Notification" in window && Notification.permission === "default") {
    const nb = button("🔔", async () => {
      try {
        const p = await Notification.requestPermission();
        toast(p === "granted" ? t("notif.enabled") : t("notif.denied"), "", "info", 3000);
        if (p !== "default") nb.remove();
      } catch {
        /* ignore */
      }
    }, "icon-btn", { "aria-label": t("notif.enable"), title: t("notif.enable") });
    tools.push(nb);
  }
  tools.push(button("⚙", openSettings, "icon-btn", { "aria-label": t("settings.title"), title: t("settings.title") }));
  return h(
    "header.topbar",
    h("h1.brand", h("img", { src: "favicon.svg", alt: "", width: 24, height: 24 }), t("app.title")),
    h("div.status", h("span#conn-slot", connDot()), be.label ? h(`span.backend${be.problem ? ".warn" : ""}`, { title: be.problem || "" }, be.label + (be.dryRun ? ` · ${t("dryRun")}` : "")) : null),
    h("div.top-tools", tools)
  );
}

function setConn(s) {
  conn = s;
  const slot = document.getElementById("conn-slot");
  if (slot) replace(slot, connDot());
}

// -- layout ---------------------------------------------------------------------------------------------

function visibleIds() {
  const vis = new Set((state.widgets || []).filter((w) => w.visible).map((w) => w.id));
  return vis;
}

function unmountAll() {
  for (const w of mounted) if (w.destroy) w.destroy();
  mounted = [];
}

let layoutKey = "";
function render(topics) {
  if (!state) return;
  const vis = visibleIds();
  let ids;
  if (single) ids = FACTORIES[single] && vis.has(single) ? [single] : [];
  else ids = DASHBOARD_ORDER.filter((id) => vis.has(id));
  const key = `${getLang()}|${ids.join(",")}|${single}`;
  if (key !== layoutKey) {
    layoutKey = key;
    build(ids, vis);
    topics = null;
  }
  for (const w of mounted) {
    try {
      w.update(state, topics);
    } catch (e) {
      console.error("widget update failed", w.id, e); // eslint-disable-line no-console
    }
  }
  syncDialog(vis);
  // The dashboard shows waiting agents as a corner popup; the desktop app opens ?widget=agents as its own popup window.
  syncAgentPopup(state, ctx, !single && vis.has("agents"));
}

function build(ids, vis) {
  unmountAll();
  clear(root);
  if (!single) {
    root.appendChild(header());
    const grid = h("main.grid", { id: "main" });
    for (const id of ids) {
      const w = FACTORIES[id](ctx);
      mounted.push(w);
      grid.appendChild(w.el);
    }
    if (!ids.length) grid.appendChild(h("div.card", empty(t("widget.off"), h("p.muted", t("widget.offHint")))));
    root.appendChild(grid);
  } else {
    const main = h("main.single-wrap", { id: "main" });
    if (ids.length) {
      const w = FACTORIES[ids[0]](ctx);
      mounted.push(w);
      main.appendChild(w.el);
      w.el.appendChild(h("div.single-conn", { id: "conn-slot" }, connDot()));
    } else {
      const known = !!FACTORIES[single] || (state.widgets || []).some((w) => w.id === single);
      const info = (state.widgets || []).find((w) => w.id === single);
      const hint = info && !info.supported ? t("set.webOnlyNote") : t("widget.offHint");
      main.appendChild(h("section.card.off-card", empty(known ? t("widget.off") : t("widget.unknown"), known ? h("p.muted", hint) : null)));
      main.appendChild(h("div.single-conn", { id: "conn-slot" }, connDot()));
    }
    root.appendChild(main);
  }
  if (!vis.has("pmdialog")) closeDialogModal();
}

function remount() {
  layoutKey = "";
  const reopen = dialogModal && dialogModal.isOpen();
  closeDialogModal();
  if (reopen) dialogHiddenFor = null;
  render(null);
}

// -- PM dialog modal ------------------------------------------------------------------------------------

let dialogModal = null;
let dialogShownId = null;
let dialogHiddenFor = null;

function closeDialogModal() {
  if (dialogModal) {
    const m = dialogModal;
    dialogModal = null;
    m.close();
  }
  dialogShownId = null;
}

function syncDialog(vis) {
  const d = state.dialog;
  const allowed = vis.has("pmdialog") && single !== "pmdialog";
  if (!d || !allowed) {
    closeDialogModal();
    if (!d) dialogHiddenFor = null;
    return;
  }
  // key: the event id plus what is asked, so the next question of the same dialog pops up again.
  const dk = d.key || d.id;
  if (dialogHiddenFor === dk) return;
  if (dialogModal && dialogShownId === dk) return;
  closeDialogModal();
  dialogShownId = dk;
  const m = modal({
    title: dialogKindText(d),
    cls: "modal-pm",
    onClose: () => {
      if (dialogModal === m) {
        dialogModal = null;
        dialogHiddenFor = dk; // closed without answering: keep it in the pmdialog card only
      }
    },
    onCancel: (ev) => {
      // Esc is the "Cancel (Esc)" button of a permission prompt; anywhere else it only hides the popup.
      if (d.kind === "permission" && d.canCancel && !d.answerInTerminal) {
        ev.preventDefault();
        const b = m.body.querySelector(".pm-cancel");
        if (b) b.click();
      }
    },
  });
  dialogModal = m;
  m.body.append(
    h("div.pm-box", dialogContent(d, ctx, () => {
      dialogHiddenFor = dk;
      closeDialogModal();
    })),
    h("div.row-actions.pm-hide", button(t("pm.hide"), () => m.close(), "link-btn"))
  );
  // Never focus an option: Enter must not answer a question the user has not read.
  const focus = m.body.querySelector("textarea, .pm-hide button");
  if (focus) focus.focus();
}

// -- settings -------------------------------------------------------------------------------------------

function openSettings() {
  if (!state) return;
  const cfg = state.config || {};
  const m = modal({ title: t("settings.title"), cls: "modal-settings" });

  async function save(key, value, msgEl) {
    msgEl.textContent = "";
    msgEl.className = "feedback";
    try {
      await api("POST", "/config", { key, value });
      msgEl.textContent = t("set.saved");
      msgEl.classList.add("ok");
      refreshNow();
    } catch (e) {
      msgEl.textContent = e.message;
      msgEl.classList.add("error");
    }
  }
  const fb = () => h("p.feedback", { role: "status", "aria-live": "polite" });

  // widgets
  const on = new Set(cfg.widgets || []);
  const wFb = fb();
  const boxes = CONFIG_WIDGETS.map((id) => h("input", { type: "checkbox", value: id, checked: on.has(id) }));
  const wSec = h(
    "fieldset.set-sec",
    h("legend", t("set.widgets")),
    h("div.check-grid", boxes.map((b) => h("label.check", b, t("cw." + b.value), MAC_ONLY.includes(b.value) ? h("span.muted", " *") : null))),
    h("p.muted.small-text", "* " + t("set.webOnlyNote")),
    h("div.row-actions", wFb, button(t("common.save"), () => save("widgets.enabled", boxes.filter((b) => b.checked).map((b) => b.value), wFb), "btn primary"))
  );

  // backend
  const beSel = h("select", { value: cfg.backend }, BACKENDS.map((b) => h("option", { value: b }, b)));
  const target = h("input", { value: cfg.target || "", autocomplete: "off" });
  const bFb = fb();
  const bSec = h(
    "fieldset.set-sec",
    h("legend", t("set.backend")),
    h("div.grid-2", field(t("set.backend"), beSel), field(t("set.target"), target, t("set.targetHint"))),
    h("div.row-actions", bFb, button(t("common.save"), async () => {
      await save("terminal.backend", beSel.value, bFb);
      if (bFb.classList.contains("ok") && target.value !== (cfg.target || "")) await save("terminal.target", target.value.trim(), bFb);
    }, "btn primary"))
  );

  // list editors
  function listEditor(legend, rows, cols, key, toValue) {
    const body = h("div.list-edit");
    const lfb = fb();
    const addRow = (r = {}) => {
      const inputs = cols.map((col) => {
        const inp = h(col.multiline ? "textarea" : "input", { value: r[col.name] || "", "aria-label": col.label, placeholder: col.label, rows: col.multiline ? 1 : undefined, dataset: { col: col.name } });
        return inp;
      });
      const rowEl = h("div.list-row", inputs, button("×", () => rowEl.remove(), "icon-btn", { "aria-label": t("common.remove") }));
      body.appendChild(rowEl);
    };
    rows.forEach(addRow);
    return h(
      "fieldset.set-sec",
      h("legend", legend),
      body,
      h("div.row-actions", button("+ " + t("common.add"), () => addRow(), "btn ghost small"), h("span.spacer"), lfb, button(t("common.save"), () => {
        const value = [...body.querySelectorAll(".list-row")].map((r) => {
          const o = {};
          r.querySelectorAll("[data-col]").forEach((i) => (o[i.dataset.col] = i.value.trim()));
          return o;
        }).filter((o) => Object.values(o).some(Boolean));
        save(key, toValue(value), lfb);
      }, "btn primary"))
    );
  }
  const tSec = listEditor(t("set.templates"), cfg.templates || [], [{ name: "label", label: t("set.label") }, { name: "text", label: t("set.text"), multiline: true }], "prompt.templates", (v) => v);
  const rSec = listEditor(t("set.repos"), cfg.repos || [], [{ name: "owner", label: t("set.owner") }, { name: "name", label: t("set.name") }, { name: "label", label: t("set.label") }], "repos", (v) => v);

  m.body.append(wSec, bSec, tSec, rSec, cfg.path ? h("p.muted.small-text", t("set.configPath", { path: cfg.path })) : null);
}

// -- token screen / errors ------------------------------------------------------------------------------

function showTokenScreen(wrong) {
  unmountAll();
  layoutKey = "";
  closeDialogModal();
  if (events) {
    events.close();
    events = null;
  }
  const input = h("input", { type: "password", autocomplete: "off", spellcheck: "false", required: true });
  const form = h(
    "form.token-card.card",
    {
      onsubmit: (ev) => {
        ev.preventDefault();
        setToken(input.value);
        start();
      },
    },
    h("h1.brand", h("img", { src: "favicon.svg", alt: "", width: 28, height: 28 }), t("token.title")),
    h("p.muted", t("token.hint")),
    wrong ? h("p.form-error", { role: "alert" }, t("token.wrong")) : null,
    field(t("token.label"), input),
    h("div.row-actions", h("select.lang", { "aria-label": t("lang.label"), onchange: (ev) => {
      setLang(ev.target.value);
      showTokenScreen(wrong);
    } }, LANGS.map((l) => h("option", { value: l.id, selected: l.id === getLang() }, l.id.toUpperCase()))), h("span.spacer"), h("button.btn.primary", { type: "submit" }, t("token.connect")))
  );
  replace(root, h("main.token-wrap", form));
  input.focus();
}

function showFatal(msg) {
  replace(root, h("main.token-wrap", h("div.card.token-card", h("h1.brand", t("common.error")), h("p.pre", msg), h("div.row-actions", button(t("common.retry"), () => start(), "btn primary")))));
}

setAuthHandler(() => {
  if (authFailed) return;
  authFailed = true;
  showTokenScreen(true);
});

// -- boot -----------------------------------------------------------------------------------------------

function start() {
  if (!getToken()) {
    showTokenScreen(false);
    return;
  }
  authFailed = false;
  state = null;
  replace(root, h("p.loading", t("common.loading")));
  loadState(null).then(() => {
    if (!state || events) return;
    events = connectEvents({
      onStatus: (s) => {
        setConn(s);
        if (s === "offline") refreshSoon(); // surfaces a 401 (new server token) as the token screen
      },
      onOpen: () => refreshSoon(),
      onChange: (topics) => {
        topics.forEach((x) => pendingTopics.add(x));
        refreshSoon();
      },
      onNotify,
    });
  });
}

captureToken();
toastHost();
document.addEventListener("visibilitychange", () => {
  if (!document.hidden && state) refreshNow();
});
start();
