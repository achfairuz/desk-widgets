// Prompt widget: send an instruction (with up to 4 images) to the PM terminal, plus history and PM replies.
import { h, replace, nextId } from "./dom.js";
import { t, tv, fmtDateTime, locale } from "./i18n.js";
import { groupByDate, groupLabel } from "./chip-groups.js";
import { api, imageUrl } from "./api.js";
import { card, empty, button } from "./ui.js";

const MAX_IMAGES = 4;
const TYPES = ["image/png", "image/jpeg", "image/gif", "image/webp"];
const ACTIVE = ["berjalan", "review", "revisi"];

// Draft survives re-mounts (language switch) within the page.
export const draft = { text: "", item: "", images: [], parent: null };

export function createPrompt(ctx) {
  const c = card("prompt", t("w.prompt"));
  const via = h("span.card-meta");
  c.tools.appendChild(via);

  const items = h("div.chips.item-chips", { role: "group", "aria-label": t("prompt.item") });
  const templates = h("div.chips.template-chips", { role: "group", "aria-label": t("prompt.templates") });
  const parentBox = h("div.parent-box", { hidden: true });
  const taId = nextId("prompt-text");
  const ta = h("textarea.prompt-text", { id: taId, rows: 4, placeholder: t("prompt.placeholder"), value: draft.text });
  const thumbs = h("ul.thumbs");
  const fileInput = h("input.sr-only", { type: "file", accept: TYPES.join(","), multiple: true, tabindex: -1, "aria-hidden": "true" });
  const attachBtn = button("+ " + t("prompt.attach"), () => fileInput.click(), "btn ghost small");
  const count = h("span.muted.small-text");
  const sendBtn = h("button.btn.primary", { type: "submit" }, t("prompt.send"));
  // "→ <tab>": the PM session this prompt goes to (a task goes to the pane that owns it).
  const dest = h("span.muted.small-text");
  const feedback = h("p.feedback", { role: "status", "aria-live": "polite" });
  const dropZone = h(
    "form.prompt-box",
    { onsubmit: (ev) => (ev.preventDefault(), send()) },
    h("label.sr-only", { for: taId }, t("prompt.text")),
    ta,
    h("div.drop-hint", { "aria-hidden": "true" }, t("prompt.drop")),
    thumbs,
    h("div.prompt-actions", attachBtn, count, fileInput, h("span.spacer"), dest, sendBtn)
  );
  const histList = h("ol.history");
  c.body.append(items, templates, parentBox, dropZone, feedback, h("h3.section-title", t("prompt.history")), histList);

  let st = null;
  let busy = false;
  let uploading = 0;

  // -- draft & attachments ------------------------------------------------------------------------------

  ta.addEventListener("input", () => (draft.text = ta.value));
  ta.addEventListener("keydown", (ev) => {
    if (ev.key === "Enter" && (ev.metaKey || ev.ctrlKey)) {
      ev.preventDefault();
      send();
    }
  });

  async function addFiles(files) {
    for (const f of files) {
      if (!TYPES.includes(f.type)) {
        setFeedback(t("prompt.notImage"), "error");
        continue;
      }
      if (draft.images.length + uploading >= MAX_IMAGES) {
        setFeedback(t("prompt.tooMany"), "error");
        break;
      }
      uploading += 1;
      renderThumbs();
      try {
        const r = await api("POST", "/prompt/images", f, { raw: true, contentType: f.type });
        draft.images.push({ name: r.name, url: URL.createObjectURL(f) });
      } catch (e) {
        setFeedback(t("prompt.failed", { err: e.message }), "error");
      } finally {
        uploading -= 1;
        renderThumbs();
      }
    }
  }
  fileInput.addEventListener("change", () => {
    addFiles([...fileInput.files]);
    fileInput.value = "";
  });
  ta.addEventListener("paste", (ev) => {
    const files = [...(ev.clipboardData ? ev.clipboardData.items : [])].filter((i) => i.kind === "file").map((i) => i.getAsFile()).filter(Boolean);
    if (files.length) {
      ev.preventDefault();
      addFiles(files);
    }
  });
  dropZone.addEventListener("dragover", (ev) => {
    if ([...(ev.dataTransfer ? ev.dataTransfer.types : [])].includes("Files")) {
      ev.preventDefault();
      dropZone.classList.add("dragging");
    }
  });
  dropZone.addEventListener("dragleave", (ev) => {
    if (!dropZone.contains(ev.relatedTarget)) dropZone.classList.remove("dragging");
  });
  dropZone.addEventListener("drop", (ev) => {
    dropZone.classList.remove("dragging");
    const files = [...(ev.dataTransfer ? ev.dataTransfer.files : [])];
    if (files.length) {
      ev.preventDefault();
      addFiles(files);
    }
  });

  function renderThumbs() {
    replace(
      thumbs,
      draft.images.map((img, i) =>
        h(
          "li.thumb",
          h("img", { src: img.url, alt: t("prompt.image", { n: i + 1 }) }),
          button("×", () => {
            URL.revokeObjectURL(img.url);
            draft.images.splice(i, 1);
            renderThumbs();
          }, "icon-btn thumb-del", { "aria-label": t("prompt.removeImage", { n: i + 1 }) })
        )
      ),
      Array.from({ length: uploading }, () => h("li.thumb.loading", h("span.sr-only", t("prompt.uploading"))))
    );
    count.textContent = draft.images.length || uploading ? t("prompt.images", { n: draft.images.length + uploading }) : "";
    attachBtn.disabled = draft.images.length + uploading >= MAX_IMAGES;
  }

  function setFeedback(text, kind = "") {
    feedback.textContent = text;
    feedback.className = "feedback" + (kind ? " " + kind : "");
  }

  // -- send ---------------------------------------------------------------------------------------------

  async function send() {
    if (busy || uploading) return;
    const text = ta.value.trim();
    if (!text && !draft.images.length) {
      setFeedback(t("prompt.emptyText"), "error");
      ta.focus();
      return;
    }
    busy = true;
    sendBtn.disabled = true;
    sendBtn.textContent = t("prompt.sending");
    setFeedback("");
    try {
      const body = { text, images: draft.images.map((i) => i.name) };
      if (draft.item) body.item = draft.item;
      if (draft.parent) body.parent = draft.parent.id;
      const r = await api("POST", "/prompt", body);
      const status = r.entry && r.entry.status;
      setFeedback(status === "dry-run" ? t("prompt.dry") : r.clipboard ? t("prompt.clipboard") : t("prompt.sent"), "ok");
      draft.images.forEach((i) => URL.revokeObjectURL(i.url));
      draft.text = "";
      draft.images = [];
      draft.parent = null;
      ta.value = "";
      renderThumbs();
      renderParent();
      ctx.refresh();
    } catch (e) {
      setFeedback(t("prompt.failed", { err: e.message }), "error");
      if (e.data && e.data.entry) ctx.refresh();
    } finally {
      busy = false;
      sendBtn.disabled = false;
      sendBtn.textContent = t("prompt.send");
    }
  }

  // -- item / template chips ----------------------------------------------------------------------------

  async function renderDest() {
    const item = draft.item;
    try {
      const r = await api("GET", "/route" + (item ? "?item=" + encodeURIComponent(item) : ""));
      if (item !== draft.item) return;
      // source "none": terminal.target is gone and no PM session is alive; sending fails with r.error.
      dest.textContent = r.error ? "⚠ tanpa sesi PM" : r.tab || r.target ? "→ " + (r.tab || r.target) : "";
      dest.title = r.error || r.note || "";
    } catch (e) {
      dest.textContent = "";
    }
  }

  function selectItem(id) {
    draft.item = id || "";
    renderItems();
    renderDest();
  }

  function renderItems() {
    if (!st) return;
    const all = (st.audit && st.audit.items) || [];
    const shown = all.filter((it) => ACTIVE.includes(it.status));
    if (draft.item && !shown.some((it) => String(it.id) === draft.item)) {
      const extra = all.find((it) => String(it.id) === draft.item);
      shown.unshift(extra || { id: draft.item, task: "" });
    }
    // Grouped by day, newest first (same rules as the macOS widget: web/chip-groups.js).
    const words = { today: t("prompt.today"), yesterday: t("prompt.yesterday"), none: t("prompt.undated") };
    replace(
      items,
      button(t("prompt.general"), () => selectItem(""), "chip chip-btn", { "aria-pressed": String(!draft.item) }),
      groupByDate(shown).map((g) => [
        h("span.chip-day", { "data-day": g.key }, groupLabel(g, words, locale())),
        g.items.map((it) =>
          button([h("span.chip-id", "#" + it.id), it.task ? " " + it.task : ""], () => selectItem(String(it.id)), "chip chip-btn chip-task", {
            "aria-pressed": String(draft.item === String(it.id)),
            title: [it.task, tv("status", it.status || "")].filter(Boolean).join(" · "),
          })
        ),
      ])
    );
  }

  function renderTemplates() {
    const ts = (st && st.config && st.config.templates) || [];
    templates.hidden = !ts.length;
    replace(
      templates,
      ts.map((tp) =>
        button(tp.label, () => {
          ta.value = tp.text || tp.label;
          draft.text = ta.value;
          ta.focus();
          ta.setSelectionRange(ta.value.length, ta.value.length);
        }, "chip chip-btn chip-template", { title: tp.text || tp.label })
      )
    );
  }

  function renderParent() {
    parentBox.hidden = !draft.parent;
    if (!draft.parent) return replace(parentBox);
    replace(parentBox, h("span", t("prompt.replyingTo", { text: draft.parent.text.slice(0, 80) || "…" })), button("×", () => {
      draft.parent = null;
      renderParent();
    }, "icon-btn", { "aria-label": t("prompt.clearParent") }));
  }

  // -- history ------------------------------------------------------------------------------------------

  function histRow(e) {
    const status = String(e.status || "");
    const names = e.imageNames || [];
    return h(
      "li.hist",
      h(
        "div.hist-head",
        e.item ? h("span.chip.chip-item", "#" + e.item) : h("span.chip.chip-item", t("prompt.general")),
        h(`span.badge.send-${status.replace(/[^a-z-]/g, "")}`, tv("st", status)),
        h("time.hist-time", { datetime: e.date || "" }, fmtDateTime(e.date)),
        button(t("prompt.followUp"), () => {
          draft.parent = { id: e.id, text: e.text || "" };
          if (e.item) draft.item = String(e.item);
          renderItems();
          renderDest();
          renderParent();
          ta.focus();
        }, "link-btn")
      ),
      e.text ? h("p.hist-text.pre", e.text) : null,
      e.error ? h("p.form-error", e.error) : null,
      names.length ? h("div.hist-images", names.map((n, i) => h("img", { src: imageUrl(n), alt: t("prompt.image", { n: i + 1 }), loading: "lazy" }))) : null
    );
  }

  function replyRow(m) {
    return h(
      "li.hist.hist-reply",
      h("div.hist-head", h("strong", "↳ " + t("prompt.reply")), m.item ? h("span.chip.chip-item", "#" + m.item) : null, h("time.hist-time", { datetime: m.at || "" }, fmtDateTime(m.at))),
      h("p.hist-text.pre", m.body || "")
    );
  }

  let lastHist = "";
  function renderHistory() {
    const hist = (st.history || []).map((e) => ({ at: Date.parse(e.date) || 0, el: () => histRow(e), key: e.id + e.status }));
    const replies = (st.messages || []).filter((m) => m.kind === "reply").map((m) => ({ at: Date.parse(m.at) || 0, el: () => replyRow(m), key: m.id }));
    const rows = hist.concat(replies).sort((a, b) => b.at - a.at);
    const key = rows.map((r) => r.key).join(",");
    if (key === lastHist) return;
    lastHist = key;
    replace(histList, rows.length ? rows.map((r) => r.el()) : h("li", empty(t("prompt.empty"))));
  }

  function update(state) {
    st = state;
    const be = state.backend || {};
    via.textContent = be.label ? t("prompt.via", { label: be.label }) + (be.dryRun ? ` (${t("dryRun")})` : "") : "";
    via.title = be.problem || "";
    via.classList.toggle("warn", !!be.problem);
    renderItems();
    renderDest();
    renderTemplates();
    renderParent();
    renderThumbs();
    renderHistory();
  }

  return {
    id: "prompt",
    el: c.el,
    update,
    selectItem(id) {
      selectItem(id);
      c.el.scrollIntoView({ behavior: "smooth", block: "nearest" });
      ta.focus({ preventScroll: true });
    },
  };
}
