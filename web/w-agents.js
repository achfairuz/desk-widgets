// "Agent needs you": coding agents in other terminal panes (herdr) that wait for the user (folder trust, permission,
// a question). Detected by `deskctl serve` / `deskctl watch-agents` (deskwidgets/agents.py), read-only: the buttons
// only focus the pane or hide the popup, nothing is ever typed into the agent's terminal.
import { h, replace } from "./dom.js";
import { t, fmtTime } from "./i18n.js";
import { api } from "./api.js";
import { card, empty, button } from "./ui.js";

const KIND_ICON = { trust: "📁", permission: "🔐", choice: "❓", other: "⏳" };

function alertsOf(state) {
  const a = state && state.agents;
  return a && Array.isArray(a.alerts) ? a.alerts : [];
}

async function copy(text, ctx) {
  try {
    await navigator.clipboard.writeText(text);
    ctx.toast(t("ag.copied"), text, "ok", 2500);
  } catch {
    ctx.toast(t("ag.copy"), text, "info", 8000); // clipboard blocked: show it to copy by hand
  }
}

/** One alert: kind, agent, where, snippet, and the Open pane / Dismiss buttons. */
export function agentRow(a, ctx) {
  const err = h("p.form-error", { role: "alert" });
  const where = [a.workspace, a.tab].filter(Boolean).join(" / ");
  const actions = h("div.row-actions.agent-actions");
  const open = async () => {
    err.textContent = "";
    try {
      await api("POST", `/agents/${encodeURIComponent(a.id)}/open`, {});
      ctx.toast(t("ag.opened"), a.agent || a.pane, "ok", 2500);
    } catch (e) {
      err.textContent = e.message;
      if (a.openCommand && !actions.querySelector(".agent-copy")) {
        actions.insertBefore(button(t("ag.copy"), () => copy(a.openCommand, ctx), "btn ghost small agent-copy"), actions.firstChild);
      }
    }
  };
  const dismiss = async () => {
    err.textContent = "";
    try {
      await api("POST", `/agents/${encodeURIComponent(a.id)}/dismiss`, {});
      ctx.refresh();
    } catch (e) {
      err.textContent = e.message;
    }
  };
  if (!a.dismissed) actions.appendChild(button(t("ag.dismiss"), dismiss, "btn ghost small agent-dismiss"));
  if (a.openCommand) actions.appendChild(button(t("ag.open"), open, "btn primary small agent-open"));
  else actions.appendChild(h("code.agent-cmd", a.pane));
  return h(
    `article.agent-row.agent-${a.kind}${a.dismissed ? ".is-dismissed" : ""}`,
    { dataset: { id: a.id } },
    h(
      "div.agent-head",
      h("span.agent-kind", { "aria-hidden": "true" }, KIND_ICON[a.kind] || "•"),
      h("strong.agent-name", a.agent || a.pane),
      h(`span.badge.agent-badge.kind-${a.kind}`, t("ag.kind." + a.kind)),
      a.dismissed ? h("span.muted.small-text", t("ag.dismissed")) : null
    ),
    h("p.muted.small-text.agent-where", [where, a.pane, a.since ? t("ag.since", { time: fmtTime(a.since) }) : ""].filter(Boolean).join(" · ")),
    (a.snippet || []).filter(Boolean).length ? h("div.agent-snippet", (a.snippet || []).filter(Boolean).map((l) => h("p", l))) : null,
    err,
    actions
  );
}

/** Widget card (dashboard, or the desktop app's "agents" popup window): every alert, dismissed ones dimmed. */
export function createAgents(ctx) {
  const c = card("agents", t("w.agents"));
  let last = "";
  function update(state) {
    const list = alertsOf(state);
    const problem = (state.agents && state.agents.problem) || "";
    const key = JSON.stringify([list.map((a) => [a.id, a.dismissed, a.snippet]), problem]);
    c.el.classList.toggle("has-request", list.some((a) => !a.dismissed));
    if (key === last && c.body.firstChild) return;
    last = key;
    replace(
      c.body,
      list.length ? h("div.agent-list", list.map((a) => agentRow(a, ctx)), h("p.muted.small-text", t("ag.hint"))) : empty(t("ag.none"), problem ? h("p.muted.small-text", problem) : null)
    );
  }
  return { id: "agents", el: c.el, update };
}

// -- floating popup (dashboard) -------------------------------------------------------------------------

let popEl = null;
let popKey = "";

/** Keep a small popup stack in the corner for the alerts that are not dismissed; gone when none are left. */
export function syncAgentPopup(state, ctx, allowed) {
  const open = allowed ? alertsOf(state).filter((a) => !a.dismissed) : [];
  const key = JSON.stringify(open.map((a) => [a.id, a.snippet]));
  if (key === popKey && (popEl || !open.length)) return;
  popKey = key;
  if (!open.length) {
    if (popEl) popEl.remove();
    popEl = null;
    return;
  }
  if (!popEl) {
    popEl = h("aside.agent-pop", { role: "alertdialog", "aria-live": "assertive" });
    document.body.appendChild(popEl);
  }
  replace(
    popEl,
    h("header.agent-pop-head", h("span.agent-pop-dot", { "aria-hidden": "true" }), h("strong", open.length > 1 ? t("ag.titleN", { n: open.length }) : t("ag.title"))),
    open.map((a) => agentRow(a, ctx))
  );
}
