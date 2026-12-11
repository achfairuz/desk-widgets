// Prompt widget: task chips grouped by day, newest day first ("Hari ini" / "Kemarin" / "9 Des" / "9 Des 2025"),
// newest task first within a day, undated tasks last ("Lainnya"). Day = createdAt (fallback startedAt), so a chip
// does not jump between groups on every status change. Same rules as PromptChipGroups in Sources/PromptWidget.swift.
// No DOM / i18n imports, so tests/test_prompt_chips.py can run it under plain node.

function pad2(n) {
  return String(n).padStart(2, "0");
}

function dayKey(d) {
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`;
}

export function itemDate(it) {
  for (const v of [it && it.createdAt, it && it.startedAt]) {
    if (!v) continue;
    const d = new Date(v);
    if (!isNaN(d)) return d;
  }
  return null;
}

// Newest id first: numbers compared as numbers ("10" before "9"), otherwise as text.
export function idOrder(a, b) {
  const x = String(a), y = String(b);
  if (/^-?\d+$/.test(x) && /^-?\d+$/.test(y)) return Number(y) - Number(x);
  return y.localeCompare(x, undefined, { numeric: true });
}

// -> [{ key: "YYYY-MM-DD" | "", kind: "today" | "yesterday" | "date" | "none", date: Date | null, sameYear, items }]
export function groupByDate(items, now = new Date()) {
  const days = new Map();
  const other = [];
  for (const it of items || []) {
    const d = itemDate(it);
    if (!d) { other.push(it); continue; }
    const k = dayKey(d);
    if (!days.has(k)) days.set(k, { key: k, date: new Date(d.getFullYear(), d.getMonth(), d.getDate()), list: [] });
    days.get(k).list.push({ it, d });
  }
  const today = dayKey(now);
  const y = new Date(now.getFullYear(), now.getMonth(), now.getDate() - 1);
  const yesterday = dayKey(y);
  const out = [...days.values()]
    .sort((a, b) => (a.key < b.key ? 1 : a.key > b.key ? -1 : 0))
    .map((g) => ({
      key: g.key,
      kind: g.key === today ? "today" : g.key === yesterday ? "yesterday" : "date",
      date: g.date,
      sameYear: g.date.getFullYear() === now.getFullYear(),
      items: g.list.sort((a, b) => b.d - a.d || idOrder(a.it.id, b.it.id)).map((x) => x.it),
    }));
  if (other.length) {
    out.push({ key: "", kind: "none", date: null, sameYear: true, items: other.sort((a, b) => idOrder(a.id, b.id)) });
  }
  return out;
}

// Label for a group; `words` = { today, yesterday, none } (translated), `locale` e.g. "id-ID" -> "9 Des".
export function groupLabel(g, words, locale) {
  if (g.kind === "today") return words.today;
  if (g.kind === "yesterday") return words.yesterday;
  if (g.kind === "none") return words.none;
  const opts = g.sameYear ? { day: "numeric", month: "short" } : { day: "numeric", month: "short", year: "numeric" };
  return g.date.toLocaleDateString(locale, opts).replace(/\.$/, "");
}
