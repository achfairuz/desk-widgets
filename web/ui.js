// Shared UI pieces: cards, modals, toasts, badges and form fields.
import { h, nextId, safeUrl, replace } from "./dom.js";
import { t, tv } from "./i18n.js";

export const ICONS = {
  audit: "✓",
  schedule: "◷",
  timer: "⏱",
  notes: "✎",
  prompt: "✉",
  messages: "☖",
  pmdialog: "!",
  agents: "⚑",
};

/** A widget card: <section> with a heading, optional header actions and a body. */
export function card(id, title, ...actions) {
  const hid = nextId("card-title");
  const titleEl = h("h2.card-title", { id: hid, "data-tauri-drag-region": true }, h("span.card-icon", { "aria-hidden": "true" }, ICONS[id] || "•"), h("span.card-title-text", title));
  const tools = h("div.card-tools", actions);
  const body = h("div.card-body");
  const el = h(`section.card.card-${id}`, { "aria-labelledby": hid, dataset: { widget: id } }, h("header.card-head", { "data-tauri-drag-region": true }, titleEl, tools), body);
  return { el, body, tools, titleText: titleEl.querySelector(".card-title-text") };
}

export function empty(text, ...extra) {
  return h("div.empty", h("p", text), extra);
}

export function statusBadge(status) {
  const s = String(status || "belum");
  return h(`span.badge.status-${s.replace(/[^a-z-]/g, "")}`, tv("status", s));
}

/** "Conflict" badge for a task whose PR conflicts with its base branch (deskctl audit conflicts). */
export function conflictBadge(it) {
  if (!it || !it.conflict) return null;
  return h("span.badge.conflict", { title: t("audit.conflictHint", { prs: conflictLabels(it) }) }, t("audit.conflict"));
}

/** Labels ("app #12") of the conflicting PRs of a task. */
export function conflictLabels(it) {
  const chips = Array.isArray(it.prs) ? it.prs.filter((p) => p && p.conflict).map((p) => p.label || p.key) : [];
  return (chips.length ? chips : it.conflictPrs || []).join(", ");
}

export function prioBadge(prio) {
  if (!prio) return null;
  return h(`span.prio.prio-${String(prio).toLowerCase().replace(/[^a-z]/g, "")}`, tv("prio", prio));
}

export function prChips(prs) {
  if (!Array.isArray(prs) || !prs.length) return null;
  return h(
    "span.chips",
    prs.map((p) => {
      const url = p && safeUrl(p.url);
      const label = (p && (p.label || p.key)) || "";
      const cls = p && p.conflict ? "chip.chip-pr.conflict" : "chip.chip-pr";
      const extra = p && p.conflict ? { title: t("audit.conflictPr") } : {};
      return url
        ? h("a." + cls, { href: url, target: "_blank", rel: "noopener noreferrer", ...extra }, label, h("span.sr-only", " ↗"))
        : h("span." + cls, extra, label);
    })
  );
}

export function field(label, input, hint) {
  const id = input.id || nextId("f");
  input.id = id;
  let hintEl = null;
  if (hint) {
    hintEl = h("small.hint", { id: id + "-hint" }, hint);
    input.setAttribute("aria-describedby", hintEl.id);
  }
  return h("div.field", h("label", { for: id }, label), input, hintEl);
}

export function button(label, onClick, cls = "", attrs = {}) {
  return h(`button${cls ? "." + cls.split(" ").join(".") : ""}`, Object.assign({ type: "button", onclick: onClick }, attrs), label);
}

// -- toasts ---------------------------------------------------------------------------------------------

let toastRoot = null;
export function toastHost() {
  if (!toastRoot) {
    toastRoot = h("div.toasts", { role: "status", "aria-live": "polite", "aria-atomic": "false" });
    document.body.appendChild(toastRoot);
  }
  return toastRoot;
}

/** kind: info | ok | error */
export function toast(title, body = "", kind = "info", ms = 6000) {
  const host = toastHost();
  placeToasts();
  const el = h(`div.toast.toast-${kind}`, h("div.toast-text", h("strong", title), body ? h("p", body) : null));
  const close = () => {
    el.classList.add("leaving");
    setTimeout(() => el.remove(), 200);
  };
  el.appendChild(button("×", close, "icon-btn toast-close", { "aria-label": t("common.dismiss") }));
  host.appendChild(el);
  while (host.children.length > 5) host.firstChild.remove();
  if (ms) setTimeout(close, kind === "error" ? ms * 1.5 : ms);
  return el;
}

/** Keep the toast stack in the top-most open modal: a modal <dialog> makes the rest of the page inert. */
export function placeToasts() {
  if (!toastRoot) return;
  const open = [...document.querySelectorAll("dialog[open]")];
  const parent = open.length ? open[open.length - 1] : document.body;
  if (toastRoot.parentNode !== parent) parent.appendChild(toastRoot);
}

// -- modals ---------------------------------------------------------------------------------------------

/**
 * Open a modal <dialog>. Returns {dialog, body, setTitle, close}. `onClose` runs once when it closes
 * (Esc, close button or close()). `onCancel(ev)` may call ev.preventDefault() to handle Esc itself.
 */
export function modal({ title, cls = "", onClose, onCancel, labelledBy } = {}) {
  const hid = nextId("modal-title");
  const titleEl = h("h2.modal-title", { id: hid }, title || "");
  const body = h("div.modal-body");
  const closeBtn = button("×", () => close(), "icon-btn modal-close", { "aria-label": t("common.close") });
  const dialog = h(`dialog.modal${cls ? "." + cls : ""}`, { "aria-labelledby": labelledBy || hid }, h("header.modal-head", titleEl, closeBtn), body);
  let closed = false;
  const close = () => {
    if (closed) return;
    closed = true;
    if (toastRoot && dialog.contains(toastRoot)) document.body.appendChild(toastRoot);
    if (dialog.open) dialog.close();
    dialog.remove();
    placeToasts();
    if (onClose) onClose();
  };
  dialog.addEventListener("cancel", (ev) => {
    if (onCancel) onCancel(ev);
    if (!ev.defaultPrevented) {
      ev.preventDefault();
      close();
    }
  });
  dialog.addEventListener("close", () => close());
  dialog.addEventListener("click", (ev) => {
    if (ev.target === dialog) close(); // backdrop click
  });
  document.body.appendChild(dialog);
  dialog.showModal();
  placeToasts();
  return {
    dialog,
    body,
    closeBtn,
    setTitle: (s) => replace(titleEl, s),
    close,
    isOpen: () => !closed,
  };
}

/** Ask for a few values in a small modal; resolves with an object or null when cancelled. */
export function promptForm(title, fields, submitLabel) {
  return new Promise((resolve) => {
    let done = false;
    const m = modal({
      title,
      cls: "modal-small",
      onClose: () => {
        if (!done) resolve(null);
      },
    });
    const inputs = {};
    const err = h("p.form-error", { role: "alert" });
    const form = h("form.stack", {
      onsubmit: (ev) => {
        ev.preventDefault();
        const out = {};
        for (const f of fields) {
          const v = inputs[f.name].value.trim();
          if (f.required && !v) {
            err.textContent = t("act.required");
            inputs[f.name].focus();
            return;
          }
          out[f.name] = v;
        }
        done = true;
        resolve(out);
        m.close();
      },
    });
    for (const f of fields) {
      const input = f.multiline
        ? h("textarea", { name: f.name, rows: 3, required: !!f.required, value: f.value || "" })
        : h("input", { name: f.name, type: f.type || "text", required: !!f.required, value: f.value || "", min: f.min, max: f.max, placeholder: f.placeholder });
      inputs[f.name] = input;
      form.appendChild(field(f.label, input, f.hint));
    }
    form.appendChild(err);
    form.appendChild(h("div.row-actions", button(t("common.cancel"), () => m.close(), "btn ghost"), h("button.btn.primary", { type: "submit" }, submitLabel || t("act.confirm"))));
    m.body.appendChild(form);
    const first = fields.length ? inputs[fields[0].name] : null;
    if (first) first.focus();
  });
}
