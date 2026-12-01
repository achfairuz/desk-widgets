// Audit widget: task list with filters, add form and a detail modal with status actions.
import { h, replace } from "./dom.js";
import { t, tv, fmtDateTime } from "./i18n.js";
import { api } from "./api.js";
import { card, empty, statusBadge, prioBadge, prChips, field, button, modal, promptForm } from "./ui.js";

const FILTERS = [
  { id: "all", match: () => true },
  { id: "active", match: (it) => ["berjalan", "review", "revisi"].includes(it.status) },
  { id: "todo", match: (it) => (it.status || "belum") === "belum" },
  { id: "done", match: (it) => it.status === "selesai" },
  { id: "cancelled", match: (it) => it.status === "dibatalkan" },
];

const FILTER_KEY = "deskwidgets.auditFilter";

function loadFilter() {
  try {
    const f = localStorage.getItem(FILTER_KEY);
    if (FILTERS.some((x) => x.id === f)) return f;
  } catch {
    /* ignore */
  }
  return "all";
}

function minutes(n) {
  const v = Number(n);
  if (!Number.isFinite(v) || v <= 0) return "";
  return t("audit.minutes", { n: Math.round(v) });
}

function revisions(it) {
  const n = Number(it.revisions || 0);
  if (n > 1 || (n === 1 && it.status !== "revisi")) return h("span.rev", t("audit.revisions", { n }));
  return null;
}

export function createAudit(ctx) {
  let filter = loadFilter();
  const c = card("audit", t("w.audit"));
  const progress = h("span.card-meta");
  c.tools.appendChild(progress);

  const filterBar = h("div.segmented", { role: "group", "aria-label": t("filter.label") });
  const list = h("ul.task-list");
  const addArea = h("div");
  c.body.append(filterBar, list, addArea);

  let detail = null; // { id, m, render }

  function renderFilters(items) {
    replace(
      filterBar,
      FILTERS.map((f) => {
        const n = items.filter(f.match).length;
        return button([t("filter." + f.id), h("span.count", String(n))], () => {
          filter = f.id;
          try {
            localStorage.setItem(FILTER_KEY, filter);
          } catch {
            /* ignore */
          }
          update(ctx.state());
        }, "seg", { "aria-pressed": String(filter === f.id) });
      })
    );
  }

  function row(it) {
    const id = String(it.id);
    return h(
      `li.task.status-row-${String(it.status || "belum").replace(/[^a-z]/g, "")}`,
      button(
        [
          h("span.task-id", "#" + id),
          h("span.task-main", h("span.task-title", it.task || ""), h("span.task-meta", [it.area || null, minutes(it.estimateMin) || null].filter(Boolean).join(" · "))),
        ],
        () => openDetail(id),
        "task-open",
        { "aria-label": t("audit.open", { id, task: it.task || "" }) }
      ),
      h("span.task-side", prioBadge(it.priority), statusBadge(it.status), revisions(it), prChips(it.prs))
    );
  }

  function addForm() {
    const area = h("input", { name: "area", required: true, autocomplete: "off" });
    const task = h("input", { name: "task", required: true, autocomplete: "off" });
    const prio = h("select", { name: "priority", value: "Sedang" }, ["Tinggi", "Sedang", "Rendah"].map((p) => h("option", { value: p }, tv("prio", p))));
    const est = h("input", { name: "estimate", required: true, value: "30", inputmode: "text", autocomplete: "off" });
    const note = h("input", { name: "note", autocomplete: "off" });
    const err = h("p.form-error", { role: "alert" });
    const form = h(
      "form.add-form",
      {
        onsubmit: async (ev) => {
          ev.preventDefault();
          err.textContent = "";
          try {
            const r = await api("POST", "/audit", { area: area.value.trim(), task: task.value.trim(), priority: prio.value, estimate: est.value.trim(), note: note.value.trim() });
            ctx.toast(t("audit.added", { id: (r.item && r.item.id) || "" }), "", "ok");
            task.value = "";
            note.value = "";
            ctx.refresh();
          } catch (e) {
            err.textContent = e.message;
          }
        },
      },
      h("div.grid-2", field(t("audit.area"), area), field(t("audit.priority"), prio)),
      field(t("audit.task"), task),
      h("div.grid-2", field(t("audit.estimate"), est, t("audit.estimateHint")), field(t("audit.note"), note)),
      err,
      h("div.row-actions", h("button.btn.primary", { type: "submit" }, t("common.add")))
    );
    return h("details.add", h("summary", "+ " + t("audit.add")), form);
  }

  async function doAction(id, action, body) {
    try {
      await api("POST", `/audit/${encodeURIComponent(id)}/${action}`, body || {});
      const st = { start: "berjalan", review: "review", revise: "revisi", done: "selesai", cancel: "dibatalkan" }[action];
      if (st) ctx.toast(t("act.updated", { id, status: tv("status", st) }), "", "ok", 3000);
      await ctx.refresh();
    } catch (e) {
      ctx.toast(t("common.error"), e.message, "error");
    }
  }

  async function runAction(id, action) {
    if (action === "start") return doAction(id, "start");
    if (action === "review") {
      const v = await promptForm(t("act.review") + " #" + id, [{ name: "pr", label: t("act.pr"), required: true }], t("act.review"));
      return v && doAction(id, "review", { pr: v.pr });
    }
    if (action === "revise") {
      const v = await promptForm(t("act.revise") + " #" + id, [
        { name: "note", label: t("act.reviseNote"), required: true, multiline: true },
        { name: "minutes", label: t("act.minutes"), type: "number", value: "30", min: 1, max: 600 },
      ], t("act.revise"));
      return v && doAction(id, "revise", { note: v.note, minutes: Number(v.minutes) || 30 });
    }
    if (action === "done") {
      const v = await promptForm(t("act.done") + " #" + id, [{ name: "pr", label: t("act.prOptional") }], t("act.done"));
      return v && doAction(id, "done", { pr: v.pr });
    }
    if (action === "cancel") {
      const v = await promptForm(t("act.cancel") + " #" + id, [{ name: "reason", label: t("act.reason"), required: true, multiline: true }], t("act.cancel"));
      return v && doAction(id, "cancel", { reason: v.reason });
    }
    return null;
  }

  function actionsFor(it) {
    const s = it.status || "belum";
    const acts = [];
    if (s !== "berjalan" && s !== "selesai" && s !== "dibatalkan") acts.push("start");
    if (s === "berjalan" || s === "revisi") acts.push("review");
    if (s === "review" || s === "selesai") acts.push("revise");
    if (s !== "selesai" && s !== "dibatalkan") acts.push("done");
    if (s !== "selesai" && s !== "dibatalkan") acts.push("cancel");
    if (s === "dibatalkan") acts.push("start");
    return acts;
  }

  function renderDetail() {
    if (!detail) return;
    const items = ctx.state().audit.items || [];
    const it = items.find((x) => String(x.id) === detail.id);
    const b = detail.m.body;
    if (!it) {
      replace(b, empty(t("audit.gone")));
      return;
    }
    detail.m.setTitle(t("audit.detail", { id: it.id }));
    const dl = h("dl.facts");
    const fact = (k, v) => {
      if (v === null || v === undefined || v === "") return;
      dl.append(h("dt", k), h("dd", v));
    };
    fact(t("audit.status"), statusBadge(it.status));
    fact(t("audit.area"), it.area);
    fact(t("audit.priority"), prioBadge(it.priority));
    fact(t("audit.estimate"), minutes(it.estimateMin));
    fact(t("audit.pr"), prChips(it.prs));
    fact(t("audit.created"), it.createdAt ? fmtDateTime(it.createdAt) : "");
    fact(t("audit.started"), it.startedAt ? fmtDateTime(it.startedAt) : "");
    fact(t("audit.finished"), it.finishedAt ? fmtDateTime(it.finishedAt) : "");
    const hist = Array.isArray(it.history) ? it.history.slice().reverse() : [];
    const acts = actionsFor(it);
    replace(
      b,
      h("p.detail-task", it.task || ""),
      revisions(it),
      dl,
      it.note ? h("div.detail-note", h("h3", t("audit.note")), h("p.pre", it.note)) : null,
      h("h3", t("audit.history")),
      hist.length
        ? h(
            "ol.timeline",
            hist.map((e) => h("li", h("span.tl-time", fmtDateTime(e.at)), h("span.tl-kind", tv("hist", e.kind)), e.note ? h("span.tl-note", e.note) : null))
          )
        : h("p.muted", t("audit.noHistory")),
      h(
        "div.detail-actions",
        acts.map((a) => button(t("act." + (a === "cancel" ? "cancel" : a)), () => runAction(String(it.id), a), a === "cancel" ? "btn danger-ghost" : a === "done" ? "btn primary" : "btn")),
        button(t("act.askPm"), () => {
          detail.m.close();
          ctx.askPm(String(it.id));
        }, "btn accent")
      )
    );
  }

  function openDetail(id) {
    if (detail) detail.m.close();
    const m = modal({ title: t("audit.detail", { id }), cls: "modal-detail", onClose: () => (detail = null) });
    detail = { id, m };
    renderDetail();
  }

  function update(state) {
    const a = state.audit || { exists: false, items: [] };
    const items = (a.items || []).filter((x) => x && x.id !== undefined);
    c.titleText.textContent = a.exists && a.title ? a.title : t("w.audit");
    if (!a.exists) {
      progress.textContent = "";
      replace(filterBar);
      replace(list, h("li", empty(t("audit.empty"), h("p.muted", t("audit.emptyHint")), h("code", "deskctl audit init <file.json>"))));
      replace(addArea);
      return;
    }
    const done = items.filter((x) => x.status === "selesai").length;
    const total = items.filter((x) => x.status !== "dibatalkan").length;
    progress.textContent = t("audit.progress", { done, total });
    renderFilters(items);
    const f = FILTERS.find((x) => x.id === filter) || FILTERS[0];
    const shown = items.filter(f.match);
    replace(list, shown.length ? shown.map(row) : h("li", empty(t("audit.none"))));
    if (!addArea.firstChild) addArea.appendChild(addForm());
    renderDetail();
  }

  return { id: "audit", el: c.el, update };
}
