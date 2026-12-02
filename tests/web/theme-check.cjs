#!/usr/bin/env node
// Headless check of the web UI themes (and optional README screenshots).
//
//   npm install --no-save --prefix /tmp/pw playwright      # once; any folder outside the repo is fine
//   NODE_PATH=/tmp/pw/node_modules node tests/web/theme-check.cjs [--shots docs/screenshots]
//   (CHROMIUM_PATH=<chrome or headless_shell binary> uses an already installed browser instead of
//   `npx playwright install chromium`; CONFLICT_SHOTS=<folder> saves the task detail with the PR conflict badge.)
//
// Starts `deskctl serve` on a free port with a throwaway DESKWIDGETS_HOME filled with neutral sample data
// (examples/audit-example.json + a few made-up events and notes), DESKWIDGETS_DRY_RUN=1, then for every theme:
// loads the dashboard in headless Chromium, fails on console errors / page errors, and checks the theme applied.
// Also checks a single-widget desktop window (?widget=timer&shell=desktop) stays transparent around a themed
// card, and that the header picker saves config.json theme.name. Nothing outside the temp folder is touched.
"use strict";

const { spawn, execFileSync } = require("child_process");
const fs = require("fs");
const os = require("os");
const path = require("path");
const { chromium } = require("playwright");

const ROOT = path.resolve(__dirname, "..", "..");
const THEMES = ["light", "dark", "pastel", "anime", "comic"];
const shotsArg = process.argv.indexOf("--shots");
const SHOTS = shotsArg > 0 ? path.resolve(process.argv[shotsArg + 1] || "docs/screenshots") : null;

function seed(home) {
  fs.copyFileSync(path.join(ROOT, "examples", "audit-example.json"), path.join(home, "audit.json"));
  const cfg = JSON.parse(fs.readFileSync(path.join(ROOT, "examples", "config.example.json"), "utf8"));
  cfg.terminal = { backend: "clipboard", target: "" };
  cfg.widgets = { enabled: ["audit", "schedule", "timer", "notes", "prompt"] };
  cfg.pm = {};
  cfg.theme = {};
  fs.writeFileSync(path.join(home, "config.json"), JSON.stringify(cfg, null, 2));
  const pad = (n) => String(n).padStart(2, "0");
  const now = new Date();
  const off = -now.getTimezoneOffset();
  const tz = (off >= 0 ? "+" : "-") + pad(Math.floor(Math.abs(off) / 60)) + ":" + pad(Math.abs(off) % 60);
  const day = `${now.getFullYear()}-${pad(now.getMonth() + 1)}-${pad(now.getDate())}`;
  const at = (h, m) => `${day}T${pad(h)}:${pad(m)}:00${tz}`;
  const ev = (key, title, kind, h, m, mins) => {
    const end = h * 60 + m + mins;
    return { key, title, kind, start: at(h, m), end: at(Math.floor(end / 60), end % 60) };
  };
  fs.writeFileSync(path.join(home, "schedule.json"), JSON.stringify({ events: [
    ev("demo-1", "Stand-up", "audit", 9, 30, 15),
    ev("demo-2", "Design review", "review", 11, 0, 45),
    ev("demo-3", "Write release notes", "audit", 14, 0, 60),
    ev("demo-4", "Focus time", "revisi", 16, 0, 90),
  ] }, null, 2));
  // Task #2 (review, app#12) has a PR that conflicts with its base branch: "Conflict" badge.
  fs.writeFileSync(path.join(home, "pr-conflicts.json"), JSON.stringify({ version: 1, problem: null, checkedAt: at(9, 0),
    prs: [{ item: "2", pr: "my-app#12", state: "conflict", mergeableState: "dirty", since: at(9, 0) }] }, null, 2));
  fs.mkdirSync(path.join(home, "notes"));
  fs.writeFileSync(path.join(home, "notes", day + ".txt"),
    "09:10 Checked the sign-up flow on a small screen\n10:05 Loading state needs a shorter label\n");
  const env = { ...process.env, DESKWIDGETS_HOME: home, DESKWIDGETS_DRY_RUN: "1", DESKWIDGETS_NO_OS_NOTIFY: "1" };
  execFileSync("python3", [path.join(ROOT, "deskctl"), "timer", "25", "Focus: checkout"], { env, stdio: "ignore" });
}

function startServer(home) {
  const tokenFile = path.join(home, "serve-token");
  const env = { ...process.env, DESKWIDGETS_HOME: home, DESKWIDGETS_DRY_RUN: "1", DESKWIDGETS_NO_OS_NOTIFY: "1" };
  const proc = spawn("python3", [path.join(ROOT, "deskctl"), "serve", "--port", "0", "--token-file", tokenFile],
    { env, stdio: ["ignore", "pipe", "pipe"] });
  return new Promise((resolve, reject) => {
    let out = "";
    const timer = setTimeout(() => reject(new Error("server did not start: " + out)), 15000);
    proc.stdout.on("data", (d) => {
      out += d;
      const m = /DESKWIDGETS_READY (\S+)/.exec(out);
      if (m) {
        clearTimeout(timer);
        resolve({ proc, url: m[1], token: fs.readFileSync(tokenFile, "utf8").trim() });
      }
    });
    proc.on("exit", (c) => reject(new Error("server exited " + c + ": " + out)));
  });
}

async function openPage(browser, url, theme, viewport, problems) {
  const ctx = await browser.newContext({ viewport, deviceScaleFactor: 1, colorScheme: "light", locale: "en-US" });
  await ctx.addInitScript((t) => {
    localStorage.setItem("deskwidgets.theme", t);
    localStorage.setItem("deskwidgets.lang", "en");
  }, theme);
  const page = await ctx.newPage();
  page.on("console", (m) => { if (m.type() === "error") problems.push(`[${theme}] console: ${m.text()}`); });
  page.on("pageerror", (e) => problems.push(`[${theme}] pageerror: ${e.message}`));
  await page.goto(url);
  await page.waitForSelector(".card .card-body");
  await page.waitForTimeout(400);
  return { ctx, page };
}

(async () => {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), "deskwidgets-themes-"));
  seed(home);
  const srv = await startServer(home);
  const browser = await chromium.launch({ executablePath: process.env.CHROMIUM_PATH || undefined });
  const problems = [];
  const fail = (m) => problems.push(m);
  try {
    const seen = new Set();
    for (const theme of THEMES) {
      const { ctx, page } = await openPage(browser, `${srv.url}/?token=${srv.token}`, theme, { width: 1280, height: 900 }, problems);
      const info = await page.evaluate(() => {
        const card = document.querySelector(".grid > .card");
        const cs = getComputedStyle(card);
        return {
          attr: document.documentElement.dataset.theme || "",
          picker: document.getElementById("theme-sel") && document.getElementById("theme-sel").value,
          options: [...document.querySelectorAll("#theme-sel option")].map((o) => o.textContent),
          body: getComputedStyle(document.body).backgroundImage + getComputedStyle(document.body).backgroundColor,
          cardBg: cs.backgroundColor, border: cs.borderTopWidth, shadow: cs.boxShadow,
        };
      });
      if (info.attr !== theme) fail(`[${theme}] data-theme is "${info.attr}"`);
      if (info.picker !== theme) fail(`[${theme}] picker shows "${info.picker}"`);
      if (info.options.length !== 6 || info.options.some((o) => !o || o.startsWith("theme."))) fail(`[${theme}] picker options ${info.options}`);
      const sig = info.body + info.cardBg + info.border;
      if (seen.has(sig)) fail(`[${theme}] looks identical to another theme`);
      seen.add(sig);
      // PR conflict badge on task #2 only, coloured, inside its row; PR chip marked too.
      const cf = await page.evaluate(() => {
        const badges = [...document.querySelectorAll(".task .badge.conflict")];
        const b = badges[0];
        if (!b) return { n: 0 };
        const row = b.closest(".task").getBoundingClientRect();
        const r = b.getBoundingClientRect();
        const cs = getComputedStyle(b);
        return { n: badges.length, text: b.textContent, row: b.closest(".task").querySelector(".task-id").textContent,
                 bg: cs.backgroundColor, inside: r.left >= row.left && r.right <= row.right + 0.5 && r.top >= row.top && r.bottom <= row.bottom + 0.5,
                 chip: !!b.closest(".task").querySelector(".chip-pr.conflict") };
      });
      if (cf.n !== 1 || cf.row !== "#2" || cf.text !== "Conflict") fail(`[${theme}] conflict badge: ${JSON.stringify(cf)}`);
      else if (!cf.inside) fail(`[${theme}] conflict badge leaves its row`);
      else if (!cf.chip) fail(`[${theme}] conflicting PR chip not marked`);
      else if (/rgba\(0, 0, 0, 0\)/.test(cf.bg)) fail(`[${theme}] conflict badge has no background`);
      await page.click(".task:has(.badge.conflict) .task-open");
      await page.waitForSelector("dialog .conflict-hint");
      if (process.env.CONFLICT_SHOTS) {
        fs.mkdirSync(process.env.CONFLICT_SHOTS, { recursive: true });
        await page.screenshot({ path: path.join(process.env.CONFLICT_SHOTS, `conflict-${theme}.png`) });
      }
      await page.keyboard.press("Escape");
      await page.waitForTimeout(200);
      if (theme === "comic" && (parseFloat(info.border) < 3 || !/6px 6px 0px/.test(info.shadow))) fail(`[comic] card is not outlined: ${info.border} ${info.shadow}`);
      if (SHOTS) {
        fs.mkdirSync(SHOTS, { recursive: true });
        await page.screenshot({ path: path.join(SHOTS, `theme-${theme}.png`), clip: { x: 0, y: 0, width: 1280, height: 860 } });
      }
      console.log(`ok  ${theme}  card=${info.cardBg} border=${info.border}`);
      await ctx.close();
    }

    // single widget in the desktop shell: transparent page, themed card
    for (const theme of ["comic", "anime"]) {
      const { ctx, page } = await openPage(browser, `${srv.url}/?token=${srv.token}&widget=timer&shell=desktop`, theme, { width: 360, height: 420 }, problems);
      const w = await page.evaluate(() => ({
        html: getComputedStyle(document.documentElement).backgroundColor,
        body: getComputedStyle(document.body).backgroundColor + getComputedStyle(document.body).backgroundImage,
        attr: document.documentElement.dataset.theme,
        card: getComputedStyle(document.querySelector(".card")).backgroundColor,
      }));
      if (w.html !== "rgba(0, 0, 0, 0)" || w.body !== "rgba(0, 0, 0, 0)none") fail(`[${theme} widget] background not transparent: ${JSON.stringify(w)}`);
      if (w.attr !== theme) fail(`[${theme} widget] theme not applied`);
      console.log(`ok  ${theme} widget window  card=${w.card}`);
      await ctx.close();
    }

    // picker → config.json theme.name, and config wins in a fresh window
    {
      const { ctx, page } = await openPage(browser, `${srv.url}/?token=${srv.token}`, "light", { width: 1280, height: 800 }, problems);
      await page.selectOption("#theme-sel", "anime");
      await page.waitForTimeout(600);
      const saved = JSON.parse(fs.readFileSync(path.join(home, "config.json"), "utf8")).theme;
      if (!saved || saved.name !== "anime") fail(`picker did not save theme.name: ${JSON.stringify(saved)}`);
      await ctx.close();
      const second = await openPage(browser, `${srv.url}/?token=${srv.token}&widget=notes`, "pastel", { width: 400, height: 400 }, problems);
      const attr = await second.page.evaluate(() => document.documentElement.dataset.theme);
      if (attr !== "anime") fail(`config theme.name did not win in a new window: ${attr}`);
      console.log("ok  picker saved theme.name=anime and a new window followed it");
      await second.ctx.close();
    }
  } finally {
    await browser.close();
    srv.proc.kill();
    fs.rmSync(home, { recursive: true, force: true });
  }
  if (problems.length) {
    console.error(problems.join("\n"));
    process.exit(1);
  }
  console.log("all themes OK");
})().catch((e) => {
  console.error(e);
  process.exit(1);
});
