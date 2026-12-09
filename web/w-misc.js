// Schedule, timer, notes, PM messages and PM dialog widgets.
import { h, replace, safeUrl, debounce, pad2, nextId } from "./dom.js";
import { t, fmtTime, fmtDateTime, fmtDay } from "./i18n.js";
import { api } from "./api.js";
import { card, empty, field, button } from "./ui.js";

// -- schedule -------------------------------------------------------------------------------------------

function nextQuarter() {
  const d = new Date(Date.now() + 5 * 60000);
  const m = Math.ceil(d.getMinutes() / 15) * 15;
  d.setMinutes(m, 0, 0);
  return `${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
}

export function createSchedule(ctx) {
  const c = card("schedule", t("w.schedule"));
  const day = h("span.card-meta");
  c.tools.appendChild(day);
  const list = h("ol.events");
  const title = h("input", { name: "title", required: true, autocomplete: "off" });
  const time = h("input", { name: "time", type: "time", required: true, value: nextQuarter() });
  const mins = h("input", { name: "minutes", type: "number", min: 1, max: 600, value: "30", required: true });
  const err = h("p.form-error", { role: "alert" });
  const form = h(
    "form.add-form",
    {
      onsubmit: async (ev) => {
        ev.preventDefault();
        err.textContent = "";
        try {
          await api("POST", "/schedule", { title: title.value.trim(), time: time.value, minutes: Number(mins.value) || 30 });
          title.value = "";
          ctx.toast(t("sched.added"), "", "ok", 2500);
          ctx.refresh();
        } catch (e) {
          err.textContent = e.message;
        }
      },
    },
    field(t("sched.title"), title),
    h("div.grid-2", field(t("sched.time"), time), field(t("sched.minutes"), mins)),
    err,
    h("div.row-actions", h("button.btn.primary", { type: "submit" }, t("common.add")))
  );
  c.body.append(list, h("details.add", h("summary", "+ " + t("sched.add")), form));

  let events = [];
  function render() {
    const now = Date.now();
    if (!events.length) {
      replace(list, h("li", empty(t("sched.empty"))));
      return;
    }
    replace(
      list,
      events.map((e) => {
        const s = Date.parse(e.start);
        const en = Date.parse(e.end || e.start);
        const live = s <= now && now < en;
        const past = en <= now;
        const kind = String(e.kind || "other").replace(/[^a-z]/g, "") || "other";
        const allDay = en - s >= 24 * 3600 * 1000 - 60000;
        return h(
          `li.event.kind-${kind}${live ? ".live" : ""}${past ? ".past" : ""}`,
          h("span.ev-time", allDay ? t("sched.allDay") : `${fmtTime(e.start)}–${fmtTime(e.end || e.start)}`),
          h("span.ev-main", h("span.ev-title", e.title || ""), live ? h("span.ev-now", t("sched.now")) : null, e.notes ? h("span.ev-notes", e.notes) : null),
          e.key
            ? button("×", async () => {
                try {
                  await api("DELETE", "/schedule/" + encodeURIComponent(e.key));
                  ctx.toast(t("sched.deleted"), "", "ok", 2500);
                  ctx.refresh();
                } catch (er) {
                  ctx.toast(t("common.error"), er.message, "error");
                }
              }, "icon-btn ev-del", { "aria-label": t("sched.delete", { title: e.title || "" }) })
            : null
        );
      })
    );
  }
  const tick = setInterval(render, 60000);

  function update(state) {
    events = Array.isArray(state.schedule) ? state.schedule : [];
    day.textContent = fmtDay(state.today);
    render();
  }
  return { id: "schedule", el: c.el, update, destroy: () => clearInterval(tick) };
}

// -- timer ----------------------------------------------------------------------------------------------

const SVGNS = "http://www.w3.org/2000/svg";
function svg(tag, attrs) {
  const el = document.createElementNS(SVGNS, tag);
  for (const [k, v] of Object.entries(attrs || {})) el.setAttribute(k, String(v));
  return el;
}

export function fmtClock(sec) {
  const s = Math.max(0, Math.ceil(sec));
  const hh = Math.floor(s / 3600);
  const mm = Math.floor((s % 3600) / 60);
  const ss = s % 60;
  return hh ? `${hh}:${pad2(mm)}:${pad2(ss)}` : `${pad2(mm)}:${pad2(ss)}`;
}

export function createTimer(ctx) {
  const c = card("timer", t("w.timer"));
  const stateLabel = h("span.card-meta");
  c.tools.appendChild(stateLabel);
  const R = 52;
  const CIRC = 2 * Math.PI * R;
  const ring = svg("svg", { viewBox: "0 0 120 120", class: "ring", "aria-hidden": "true" });
  ring.appendChild(svg("circle", { cx: 60, cy: 60, r: R, class: "ring-track" }));
  const arc = svg("circle", { cx: 60, cy: 60, r: R, class: "ring-arc", "stroke-dasharray": CIRC.toFixed(2), "stroke-dashoffset": "0", transform: "rotate(-90 60 60)" });
  ring.appendChild(arc);
  const clock = h("div.clock", { role: "timer", "aria-live": "off" }, "25:00");
  const bar = h("progress.sr-only", { max: 100, value: 0, "aria-label": t("timer.progress") });
  const label = h("div.timer-label");
  const face = h("div.timer-face", ring, h("div.timer-center", clock, label), bar);
  const mainBtn = h("button.btn.primary", { type: "button" }, t("timer.start"));
  const resetBtn = button(t("timer.reset"), () => send({ action: "reset" }), "btn ghost");
  const presets = h(
    "div.presets",
    { role: "group", "aria-label": t("timer.presets") },
    [5, 15, 25, 45].map((n) => button(t("timer.min", { n }), () => send({ action: "start", minutes: n }), "chip chip-btn", { "aria-label": t("timer.preset", { n }) }))
  );
  c.body.append(face, h("div.timer-actions", mainBtn, resetBtn), presets);

  let st = null;
  let fetchedAt = 0;
  let iv = null;

  async function send(body) {
    try {
      await api("POST", "/timer", body);
      ctx.refresh();
    } catch (e) {
      ctx.toast(t("common.error"), e.message, "error");
    }
  }
  mainBtn.addEventListener("click", () => {
    if (st && st.state === "running") send({ action: "pause" });
    else send({ action: "start", label: (st && st.label) || "" });
  });

  function remaining() {
    if (!st) return 0;
    if (st.state === "running") return Math.max(0, Number(st.remainingSec) - (Date.now() - fetchedAt) / 1000);
    if (st.state === "finished") return 0;
    return Number(st.remainingSec) || 0;
  }

  function draw() {
    if (!st) return;
    const total = Number(st.totalSec) || 1;
    const rem = remaining();
    let state = st.state;
    if (state === "running" && rem <= 0) state = "finished";
    clock.textContent = fmtClock(rem);
    const frac = Math.min(1, Math.max(0, rem / total));
    arc.setAttribute("stroke-dashoffset", (CIRC * (1 - frac)).toFixed(2));
    bar.value = Math.round(frac * 100);
    c.el.dataset.state = state;
    stateLabel.textContent = t("timer." + state);
    mainBtn.textContent = state === "running" ? t("timer.pause") : state === "paused" ? t("timer.resume") : t("timer.start");
    label.textContent = state === "finished" ? t("timer.finished") : st.label || "";
    clock.setAttribute("aria-label", `${t("timer." + state)} ${fmtClock(rem)}`);
  }

  function update(state) {
    st = state.timer || { state: "idle", totalSec: 1500, remainingSec: 1500 };
    fetchedAt = ctx.stateAt();
    clearInterval(iv);
    iv = null;
    if (st.state === "running") iv = setInterval(draw, 250);
    draw();
  }
  return { id: "timer", el: c.el, update, destroy: () => clearInterval(iv) };
}

// -- notes ----------------------------------------------------------------------------------------------

export function createNotes(ctx) {
  const c = card("notes", t("w.notes"));
  const status = h("span.card-meta", { "aria-live": "polite" });
  c.tools.appendChild(status);
  const pick = h("select", { "aria-label": t("notes.history") });
  const dateInput = h("input", { type: "date", "aria-label": t("notes.date") });
  const area = h("textarea.notes-text", { "aria-label": t("w.notes"), placeholder: t("notes.placeholder"), spellcheck: "true" });
  const ro = h("p.muted.notes-ro", { hidden: true }, t("notes.readOnly"));
  c.body.append(h("div.notes-bar", pick, dateInput), ro, area);

  let today = "";
  let cur = "";
  let baseline = "";
  let lastKey = 0;
  let saving = false;
  let readOnly = false;
  let lastDates = "";

  const setStatus = (s) => (status.textContent = s);

  async function save() {
    if (readOnly) return;
    const text = area.value;
    if (text === baseline) {
      setStatus(t("notes.saved"));
      return;
    }
    saving = true;
    setStatus(t("notes.saving"));
    try {
      const r = await api("PUT", "/notes", { date: cur, text, baseline });
      baseline = r.text || "";
      if (area.value === text && baseline !== text) {
        const pos = area.selectionStart;
        area.value = baseline;
        try {
          area.setSelectionRange(pos, pos);
        } catch {
          /* ignore */
        }
      }
      if (r.conflictBackup) ctx.toast(t("w.notes"), t("notes.conflict", { file: r.conflictBackup }), "info", 10000);
      setStatus(area.value === baseline ? t("notes.saved") : t("notes.unsaved"));
    } catch (e) {
      setStatus(t("notes.failed", { err: e.message }));
    } finally {
      saving = false;
      if (area.value !== baseline && !autosave.pending()) autosave();
    }
  }
  const autosave = debounce(save, 600);
  area.addEventListener("input", () => {
    lastKey = Date.now();
    setStatus(t("notes.unsaved"));
    autosave();
  });
  area.addEventListener("blur", () => autosave.flush());
  window.addEventListener("pagehide", () => autosave.flush());

  function show(n) {
    cur = n.date;
    baseline = n.text || "";
    readOnly = !!n.readOnly || cur < today;
    area.value = baseline;
    area.readOnly = readOnly;
    area.placeholder = readOnly ? t("notes.empty") : t("notes.placeholder");
    ro.hidden = !readOnly;
    dateInput.value = cur;
    pick.value = cur;
    c.el.classList.toggle("readonly", readOnly);
    setStatus(cur === today ? "" : fmtDay(cur));
  }

  async function load(date) {
    autosave.flush();
    try {
      const n = await api("GET", "/notes?date=" + encodeURIComponent(date));
      show(n);
    } catch (e) {
      ctx.toast(t("common.error"), e.message, "error");
    }
  }
  pick.addEventListener("change", () => load(pick.value));
  dateInput.addEventListener("change", () => {
    if (dateInput.value) load(dateInput.value);
  });

  function renderDates(state) {
    const dates = [...new Set([state.today, ...(state.noteDates || [])])];
    if (cur && !dates.includes(cur)) dates.push(cur);
    const key = dates.join(",") + "|" + cur;
    if (key === lastDates) return;
    lastDates = key;
    replace(pick, dates.map((d) => h("option", { value: d }, d === state.today ? `${t("notes.today")} · ${fmtDay(d)}` : fmtDay(d))));
    pick.value = cur;
    dateInput.max = state.today;
  }

  function update(state, topics) {
    const first = !cur;
    if (state.today !== today) {
      const wasToday = cur === today;
      today = state.today;
      if (wasToday && !first) cur = today;
    }
    if (first) show(state.notes || { date: today, text: "" });
    else if (topics === null || topics.includes("notes")) {
      const typing = Date.now() - lastKey < 1500;
      const dirty = area.value !== baseline || autosave.pending() || saving;
      if (!typing && !dirty) {
        if (state.notes && state.notes.date === cur) {
          if ((state.notes.text || "") !== baseline) show(state.notes);
        } else if (topics !== null) {
          load(cur);
        }
      }
    }
    renderDates(state);
  }
  return { id: "notes", el: c.el, update, destroy: () => autosave.flush() };
}

// -- PM messages ----------------------------------------------------------------------------------------

export function messageRow(m) {
  const url = safeUrl(m.url);
  const reply = m.kind === "reply";
  return h(
    `li.msg${reply ? ".msg-reply" : ""}`,
    h("div.msg-head", h("strong.msg-title", reply ? t("prompt.reply") : m.title || "PM"), m.item ? h("span.chip.chip-item", "#" + m.item) : null, h("time.msg-time", { datetime: m.at || "" }, fmtDateTime(m.at))),
    m.body ? h("p.msg-body.pre", m.body) : null,
    url ? h("a.link", { href: url, target: "_blank", rel: "noopener noreferrer" }, t("msg.open") + " ↗") : null
  );
}

export function createMessages(ctx) {
  const c = card("messages", t("w.messages"));
  const list = h("ol.msgs");
  c.body.appendChild(list);
  let last = "";
  function update(state) {
    const msgs = (state.messages || []).slice().reverse();
    const key = msgs.map((m) => m.id).join(",") + ctx.lang();
    if (key === last) return;
    last = key;
    replace(list, msgs.length ? msgs.map(messageRow) : h("li", empty(t("msg.empty"))));
  }
  return { id: "messages", el: c.el, update };
}

// -- PM dialog ------------------------------------------------------------------------------------------

/** Heading of a PM request: a popup whose pane could not be read does not claim to know what is asked. */
export function dialogKindText(d) {
  if (d.fallback) return t("pm.attention");
  return d.kind === "permission" ? t("pm.permission") : t("pm.question");
}

/** Body of a PM request (shared by the modal and the pmdialog card). Answers only on a user click.
 *  A dialog read from the PM pane's screen shows its own options (a question or a permission prompt); a popup whose
 *  screen could not be read has none and is answered in the terminal (never a blind Enter). */
export function dialogContent(d, ctx, onAnswered) {
  const err = h("p.form-error", { role: "alert" });
  const out = [];
  out.push(h("p.pm-kind", dialogKindText(d)));
  if (d.title) out.push(h("p.muted", d.fromScreen ? d.title : t("pm.where", { dir: d.title })));
  if ((d.body || []).length) out.push(h("p.pm-question.pre", d.body.join("\n")));
  if (d.question) out.push(h("p.pm-question.pre", d.question));
  const answer = async (action, text, option) => {
    err.textContent = "";
    try {
      await api("POST", "/dialog/answer", { id: d.id, action, text, option });
      ctx.toast(t("pm.sent"), "", "ok", 2500);
      if (onAnswered) onAnswered();
      ctx.refresh();
    } catch (e) {
      err.textContent = e.message;
      if (e.status === 409) ctx.refresh();
    }
  };
  const actions = h("div.row-actions.pm-actions");
  const opts = (d.options || []).filter((o) => !o.isOther && o.number);
  if (d.answerInTerminal) {
    out.push(h("p.pm-terminal", d.fallback ? t("pm.unreadable") : d.multiSelect ? t("pm.multi") : t("pm.terminal")));
  } else if (opts.length) {
    out.push(h("div.pm-options", opts.map((o) =>
      button([h("span.pm-opt-label", `${o.number}. ${o.label}`), o.detail ? h("span.pm-opt-detail", o.detail) : null],
        () => answer("choose", "", o.number), "btn pm-opt" + (o.number === d.cursor ? " current" : ""))
    )));
    if (d.canReply) {
      const id = nextId("pm-answer");
      const ta = h("textarea", { id, rows: 2 });
      out.push(h("div.field", h("label", { for: id }, t("pm.other")), ta));
      actions.appendChild(button(t("pm.reply"), () => (ta.value.trim() ? answer("reply", ta.value.trim()) : ta.focus()), "btn"));
    }
    if (d.canCancel) actions.appendChild(button(t("pm.cancel"), () => answer("cancel"), "btn ghost pm-cancel"));
  } else if (d.canReply) {
    const id = nextId("pm-answer");
    const ta = h("textarea", { id, rows: 3 });
    const send = () => {
      if (ta.value.trim()) answer("reply", ta.value.trim());
      else ta.focus();
    };
    ta.addEventListener("keydown", (ev) => {
      if (ev.key === "Enter" && (ev.metaKey || ev.ctrlKey)) {
        ev.preventDefault();
        send();
      }
    });
    out.push(h("div.field", h("label", { for: id }, t("pm.answer")), ta));
    if (d.canCancel) actions.appendChild(button(t("pm.cancel"), () => answer("cancel"), "btn ghost pm-cancel"));
    actions.appendChild(button(t("pm.reply"), send, "btn primary"));
  }
  out.push(err, actions);
  return out;
}

export function createPmDialog(ctx) {
  const c = card("pmdialog", t("w.pmdialog"));
  let last = "";
  function update(state) {
    const d = state.dialog;
    const key = d ? d.key || d.id : "";
    c.el.classList.toggle("has-request", !!d);
    if (key === last && c.body.firstChild) return;
    last = key;
    replace(c.body, d ? h("div.pm-box", dialogContent(d, ctx)) : empty(t("pm.none")));
  }
  return { id: "pmdialog", el: c.el, update };
}
