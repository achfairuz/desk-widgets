// UI strings. English is the default; Indonesian follows the wording of the macOS app.
// Status and priority values are data contract values (Indonesian) and are only translated for display.

const en = {
  "app.title": "DeskWidgets",
  "conn.live": "Live",
  "conn.connecting": "Connecting…",
  "conn.offline": "Offline — reconnecting",
  "theme.auto": "Auto",
  "theme.light": "Light",
  "theme.dark": "Dark",
  "theme.pastel": "Pastel",
  "theme.anime": "Anime",
  "theme.comic": "Comic",
  "theme.label": "Theme",
  "lang.label": "Language",
  "notif.enable": "Enable notifications",
  "notif.enabled": "Notifications are on",
  "notif.denied": "Notifications are blocked by the browser",
  "settings.title": "Settings",
  "dryRun": "dry run",

  "token.title": "Token required",
  "token.hint": "Open the link printed by deskctl serve, or paste the token from the serve-token file in the DeskWidgets data folder.",
  "token.label": "Token",
  "token.connect": "Connect",
  "token.wrong": "That token was not accepted. The server may have restarted with a new token.",

  "common.cancel": "Cancel",
  "common.close": "Close",
  "common.save": "Save",
  "common.add": "Add",
  "common.remove": "Remove",
  "common.loading": "Loading…",
  "common.error": "Something went wrong",
  "common.retry": "Retry",
  "common.dismiss": "Dismiss",

  "widget.off": "This widget is turned off",
  "widget.offHint": "Turn it on in Settings.",
  "widget.unknown": "Unknown widget",

  "w.audit": "Audit",
  "w.schedule": "Schedule",
  "w.timer": "Timer",
  "w.notes": "Notes",
  "w.prompt": "Ask PM",
  "w.messages": "PM messages",
  "w.pmdialog": "PM request",

  "status.belum": "To do",
  "status.berjalan": "In progress",
  "status.review": "Review",
  "status.revisi": "Revision",
  "status.menunggu-pr": "Awaiting PR",
  "status.hold": "On hold",
  "status.selesai": "Done",
  "status.dibatalkan": "Cancelled",
  "prio.Tinggi": "High",
  "prio.Sedang": "Medium",
  "prio.Rendah": "Low",

  "filter.all": "All",
  "filter.active": "Active",
  "filter.waitpr": "Awaiting PR",
  "filter.hold": "On hold",
  "filter.todo": "To do",
  "filter.done": "Done",
  "filter.cancelled": "Cancelled",
  "filter.label": "Filter tasks",

  "audit.empty": "No audit list yet",
  "audit.emptyHint": "Create one with:",
  "audit.none": "No tasks here",
  "audit.progress": "{done}/{total} done",
  "audit.add": "Add task",
  "audit.area": "Area",
  "audit.task": "Task",
  "audit.priority": "Priority",
  "audit.estimate": "Estimate",
  "audit.estimateHint": "Minutes, e.g. 90, 90m, 2j, 1j30",
  "audit.note": "Note",
  "audit.added": "Task #{id} added",
  "audit.revisions": "{n}× revised",
  "audit.minutes": "{n} min",
  "audit.detail": "Task #{id}",
  "audit.status": "Status",
  "audit.holdReason": "Hold reason",
  "audit.holdSince": "On hold since",
  "audit.holdFrom": "was {status}",
  "audit.noReason": "No reason given",
  "audit.created": "Created",
  "audit.started": "Started",
  "audit.finished": "Finished",
  "audit.history": "History",
  "audit.noHistory": "No history yet",
  "audit.pr": "PR",
  "audit.open": "Open task #{id}: {task}",
  "audit.gone": "This task no longer exists",

  "act.start": "Start",
  "act.review": "Review",
  "act.revise": "Revise",
  "act.done": "Done",
  "act.cancel": "Cancel task",
  "act.waitpr": "Mark awaiting PR",
  "act.hold": "Put on hold",
  "act.resume": "Resume",
  "act.openPr": "Open PR",
  "act.noteOptional": "Note (optional)",
  "act.holdReason": "Reason (optional), e.g. other priority",
  "act.askPm": "Ask PM",
  "act.pr": "Pull request (e.g. app#12)",
  "act.prOptional": "Pull request (optional)",
  "act.reviseNote": "What needs to change?",
  "act.minutes": "Minutes",
  "act.reason": "Reason",
  "act.confirm": "Confirm",
  "act.updated": "Task #{id}: {status}",
  "act.required": "This field is required",

  "hist.mulai": "Started",
  "hist.review": "Sent to review",
  "hist.revisi": "Revision requested",
  "hist.menunggu-pr": "Awaiting PR",
  "hist.hold": "On hold",
  "hist.lanjut": "Resumed",
  "hist.selesai": "Done",
  "hist.batal": "Cancelled",
  "hist.dibatalkan": "Cancelled",

  "sched.empty": "Nothing scheduled today",
  "sched.title": "Title",
  "sched.time": "Time",
  "sched.minutes": "Minutes",
  "sched.add": "Add event",
  "sched.delete": "Delete “{title}”",
  "sched.deleted": "Event deleted",
  "sched.added": "Event added",
  "sched.now": "now",
  "sched.allDay": "All day",

  "timer.start": "Start",
  "timer.pause": "Pause",
  "timer.resume": "Resume",
  "timer.reset": "Reset",
  "timer.finished": "Time's up!",
  "timer.idle": "Ready",
  "timer.running": "Running",
  "timer.paused": "Paused",
  "timer.preset": "Start {n} minutes",
  "timer.presets": "Presets",
  "timer.min": "{n}m",
  "timer.progress": "Time remaining",

  "notes.placeholder": "Write today's notes…",
  "notes.date": "Date",
  "notes.today": "Today",
  "notes.history": "Earlier notes",
  "notes.readOnly": "Past notes are read-only",
  "notes.saving": "Saving…",
  "notes.saved": "Saved",
  "notes.unsaved": "Unsaved changes",
  "notes.failed": "Not saved: {err}",
  "notes.conflict": "The note changed elsewhere. Your text was kept; the other version was backed up to {file}.",
  "notes.empty": "No note for this day",

  "prompt.item": "Task",
  "prompt.general": "General",
  "prompt.templates": "Templates",
  "prompt.text": "Instruction for the PM",
  "prompt.placeholder": "Write an instruction for the PM… (Ctrl/⌘+Enter to send)",
  "prompt.attach": "Add image",
  "prompt.images": "Images {n}/4",
  "prompt.drop": "Drop images here",
  "prompt.send": "Send",
  "prompt.sending": "Sending…",
  "prompt.sent": "Sent to the PM",
  "prompt.dry": "Dry run — nothing was sent",
  "prompt.failed": "Failed: {err}",
  "prompt.clipboard": "Copied — paste into the PM terminal",
  "prompt.history": "History",
  "prompt.empty": "No prompts yet",
  "prompt.reply": "PM reply",
  "prompt.followUp": "Follow up",
  "prompt.replyingTo": "Follow-up to: {text}",
  "prompt.clearParent": "Stop following up",
  "prompt.removeImage": "Remove image {n}",
  "prompt.tooMany": "At most 4 images",
  "prompt.uploading": "Uploading…",
  "prompt.notImage": "Only PNG, JPEG, GIF or WebP images",
  "prompt.emptyText": "Write something or add an image first",
  "prompt.via": "Sends via {label}",
  "prompt.image": "Image {n}",
  "st.terkirim": "Sent",
  "st.gagal": "Failed",
  "st.dry-run": "Dry run",

  "msg.empty": "No messages from the PM yet",
  "msg.open": "Open link",

  "pm.permission": "PM needs permission",
  "pm.question": "PM needs an answer",
  "pm.allow": "Allow",
  "pm.cancel": "Cancel (Esc)",
  "pm.reply": "Reply",
  "pm.terminal": "Answer this in the PM terminal",
  "pm.none": "No pending request",
  "pm.hide": "Hide for now",
  "pm.answer": "Your answer",
  "pm.where": "in {dir}",
  "pm.sent": "Answer sent",

  "set.widgets": "Widgets",
  "set.backend": "Terminal backend",
  "set.target": "Target",
  "set.targetHint": "herdr agent or pane, tmux target, … (empty = default)",
  "set.templates": "Prompt templates",
  "set.repos": "Repositories",
  "set.label": "Label",
  "set.text": "Text",
  "set.owner": "Owner",
  "set.name": "Name",
  "set.saved": "Settings saved",
  "set.webOnlyNote": "herdr and Emulator widgets need the macOS app.",
  "set.configPath": "Config file: {path}",
  "cw.audit": "Audit",
  "cw.calendar": "Calendar",
  "cw.schedule": "Schedule",
  "cw.timer": "Timer",
  "cw.notes": "Notes",
  "cw.prompt": "Prompt + PM messages",
  "cw.pmDialog": "PM dialog",
  "cw.herdr": "herdr",
  "cw.emulator": "Emulator",
};

const id = {
  "app.title": "DeskWidgets",
  "conn.live": "Tersambung",
  "conn.connecting": "Menyambung…",
  "conn.offline": "Terputus — menyambung ulang",
  "theme.auto": "Otomatis",
  "theme.light": "Terang",
  "theme.dark": "Gelap",
  "theme.pastel": "Pastel",
  "theme.anime": "Anime",
  "theme.comic": "Komik",
  "theme.label": "Tema",
  "lang.label": "Bahasa",
  "notif.enable": "Nyalakan notifikasi",
  "notif.enabled": "Notifikasi menyala",
  "notif.denied": "Notifikasi diblokir browser",
  "settings.title": "Pengaturan",
  "dryRun": "dry-run",

  "token.title": "Butuh token",
  "token.hint": "Buka link yang dicetak deskctl serve, atau tempel token dari file serve-token di folder data DeskWidgets.",
  "token.label": "Token",
  "token.connect": "Sambungkan",
  "token.wrong": "Token ditolak. Mungkin server dijalankan ulang dengan token baru.",

  "common.cancel": "Batal",
  "common.close": "Tutup",
  "common.save": "Simpan",
  "common.add": "Tambah",
  "common.remove": "Hapus",
  "common.loading": "Memuat…",
  "common.error": "Terjadi kesalahan",
  "common.retry": "Coba lagi",
  "common.dismiss": "Tutup",

  "widget.off": "Widget ini dimatikan",
  "widget.offHint": "Nyalakan di Pengaturan.",
  "widget.unknown": "Widget tidak dikenal",

  "w.audit": "Audit",
  "w.schedule": "Jadwal",
  "w.timer": "Timer",
  "w.notes": "Catatan",
  "w.prompt": "Tanya PM",
  "w.messages": "Kabar PM",
  "w.pmdialog": "Permintaan PM",

  "status.belum": "Belum",
  "status.berjalan": "Berjalan",
  "status.review": "Review",
  "status.revisi": "Revisi",
  "status.menunggu-pr": "Menunggu PR",
  "status.hold": "Hold",
  "status.selesai": "Selesai",
  "status.dibatalkan": "Batal",
  "prio.Tinggi": "Tinggi",
  "prio.Sedang": "Sedang",
  "prio.Rendah": "Rendah",

  "filter.all": "Semua",
  "filter.active": "Aktif",
  "filter.waitpr": "Menunggu PR",
  "filter.hold": "Hold",
  "filter.todo": "Belum",
  "filter.done": "Selesai",
  "filter.cancelled": "Batal",
  "filter.label": "Saring tugas",

  "audit.empty": "Belum ada daftar audit",
  "audit.emptyHint": "Buat dengan:",
  "audit.none": "Tidak ada tugas",
  "audit.progress": "{done}/{total} selesai",
  "audit.add": "Tambah tugas",
  "audit.area": "Area",
  "audit.task": "Tugas",
  "audit.priority": "Prio",
  "audit.estimate": "Estimasi",
  "audit.estimateHint": "Menit, mis. 90, 90m, 2j, 1j30",
  "audit.note": "Catatan",
  "audit.added": "Tugas #{id} ditambahkan",
  "audit.revisions": "revisi {n}×",
  "audit.minutes": "{n} mnt",
  "audit.detail": "Tugas #{id}",
  "audit.status": "Status",
  "audit.holdReason": "Alasan hold",
  "audit.holdSince": "Hold sejak",
  "audit.holdFrom": "sebelumnya {status}",
  "audit.noReason": "Tanpa alasan",
  "audit.created": "Dibuat",
  "audit.started": "Dimulai",
  "audit.finished": "Selesai",
  "audit.history": "Riwayat",
  "audit.noHistory": "Belum ada riwayat",
  "audit.pr": "PR",
  "audit.open": "Buka tugas #{id}: {task}",
  "audit.gone": "Tugas ini sudah tidak ada",

  "act.start": "Mulai",
  "act.review": "Review",
  "act.revise": "Revisi",
  "act.done": "Selesai",
  "act.cancel": "Batalkan",
  "act.waitpr": "Tandai menunggu PR",
  "act.hold": "Hold",
  "act.resume": "Lanjutkan",
  "act.openPr": "Buka PR",
  "act.noteOptional": "Catatan (opsional)",
  "act.holdReason": "Alasan (opsional), mis. prioritas lain",
  "act.askPm": "Tanya PM",
  "act.pr": "Pull request (mis. app#12)",
  "act.prOptional": "Pull request (opsional)",
  "act.reviseNote": "Apa yang perlu diubah?",
  "act.minutes": "Menit",
  "act.reason": "Alasan",
  "act.confirm": "Konfirmasi",
  "act.updated": "Tugas #{id}: {status}",
  "act.required": "Wajib diisi",

  "hist.mulai": "Mulai",
  "hist.review": "Masuk review",
  "hist.revisi": "Diminta revisi",
  "hist.menunggu-pr": "Menunggu PR",
  "hist.hold": "Hold",
  "hist.lanjut": "Dilanjutkan",
  "hist.selesai": "Selesai",
  "hist.batal": "Dibatalkan",
  "hist.dibatalkan": "Dibatalkan",

  "sched.empty": "Belum ada jadwal hari ini",
  "sched.title": "Judul",
  "sched.time": "Jam",
  "sched.minutes": "Menit",
  "sched.add": "Tambah jadwal",
  "sched.delete": "Hapus “{title}”",
  "sched.deleted": "Jadwal dihapus",
  "sched.added": "Jadwal ditambahkan",
  "sched.now": "sekarang",
  "sched.allDay": "Seharian",

  "timer.start": "Mulai",
  "timer.pause": "Jeda",
  "timer.resume": "Lanjut",
  "timer.reset": "Reset",
  "timer.finished": "Waktu habis!",
  "timer.idle": "Siap",
  "timer.running": "Berjalan",
  "timer.paused": "Dijeda",
  "timer.preset": "Mulai {n} menit",
  "timer.presets": "Pilihan cepat",
  "timer.min": "{n}m",
  "timer.progress": "Sisa waktu",

  "notes.placeholder": "Tulis catatan hari ini…",
  "notes.date": "Tanggal",
  "notes.today": "Hari ini",
  "notes.history": "Catatan sebelumnya",
  "notes.readOnly": "Catatan lampau hanya bisa dibaca",
  "notes.saving": "Menyimpan…",
  "notes.saved": "Tersimpan",
  "notes.unsaved": "Belum tersimpan",
  "notes.failed": "Gagal menyimpan: {err}",
  "notes.conflict": "Catatan berubah di tempat lain. Teksmu dipakai; versi lain dicadangkan ke {file}.",
  "notes.empty": "Tidak ada catatan di hari ini",

  "prompt.item": "Tugas",
  "prompt.general": "Umum",
  "prompt.templates": "Template",
  "prompt.text": "Instruksi untuk PM",
  "prompt.placeholder": "Tulis instruksi untuk PM… (Ctrl/⌘+Enter = kirim)",
  "prompt.attach": "Tambah gambar",
  "prompt.images": "Gambar {n}/4",
  "prompt.drop": "Lepas gambar di sini",
  "prompt.send": "Kirim",
  "prompt.sending": "Mengirim…",
  "prompt.sent": "Terkirim ke PM",
  "prompt.dry": "Dry-run — tidak ada yang dikirim",
  "prompt.failed": "Gagal: {err}",
  "prompt.clipboard": "Tersalin — tempel di terminal PM",
  "prompt.history": "Riwayat",
  "prompt.empty": "Belum ada prompt",
  "prompt.reply": "Balasan PM",
  "prompt.followUp": "Balas",
  "prompt.replyingTo": "Lanjutan dari: {text}",
  "prompt.clearParent": "Batal membalas",
  "prompt.removeImage": "Hapus gambar {n}",
  "prompt.tooMany": "Maksimal 4 gambar",
  "prompt.uploading": "Mengunggah…",
  "prompt.notImage": "Hanya gambar PNG, JPEG, GIF, atau WebP",
  "prompt.emptyText": "Tulis sesuatu atau tambah gambar dulu",
  "prompt.via": "Dikirim lewat {label}",
  "prompt.image": "Gambar {n}",
  "st.terkirim": "Terkirim",
  "st.gagal": "Gagal",
  "st.dry-run": "Dry-run",

  "msg.empty": "Belum ada kabar PM",
  "msg.open": "Buka link",

  "pm.permission": "PM butuh izin",
  "pm.question": "PM butuh jawaban",
  "pm.allow": "Ya, izinkan",
  "pm.cancel": "Batal (Esc)",
  "pm.reply": "Balas",
  "pm.terminal": "Jawab di terminal PM",
  "pm.none": "Tidak ada permintaan",
  "pm.hide": "Sembunyikan dulu",
  "pm.answer": "Jawabanmu",
  "pm.where": "di {dir}",
  "pm.sent": "Jawaban terkirim",

  "set.widgets": "Widget",
  "set.backend": "Backend terminal",
  "set.target": "Target",
  "set.targetHint": "agent/pane herdr, target tmux, … (kosong = bawaan)",
  "set.templates": "Template prompt",
  "set.repos": "Repo",
  "set.label": "Label",
  "set.text": "Teks",
  "set.owner": "Pemilik",
  "set.name": "Nama",
  "set.saved": "Pengaturan disimpan",
  "set.webOnlyNote": "Widget herdr dan Emulator butuh app macOS.",
  "set.configPath": "File config: {path}",
  "cw.audit": "Audit",
  "cw.calendar": "Kalender",
  "cw.schedule": "Jadwal",
  "cw.timer": "Timer",
  "cw.notes": "Catatan",
  "cw.prompt": "Prompt + kabar PM",
  "cw.pmDialog": "Dialog PM",
  "cw.herdr": "herdr",
  "cw.emulator": "Emulator",
};

export const DICTS = { en, id };
export const LANGS = [
  { id: "en", label: "English" },
  { id: "id", label: "Bahasa Indonesia" },
];

const LANG_KEY = "deskwidgets.lang";
let lang = "en";
try {
  const saved = localStorage.getItem(LANG_KEY);
  if (saved && DICTS[saved]) lang = saved;
} catch {
  /* storage unavailable */
}

export function getLang() {
  return lang;
}

export function setLang(l) {
  if (!DICTS[l]) return;
  lang = l;
  try {
    localStorage.setItem(LANG_KEY, l);
  } catch {
    /* ignore */
  }
  document.documentElement.lang = l;
}

export function locale() {
  return lang === "id" ? "id-ID" : "en-US";
}

/** Translate `key`, replacing {name} placeholders from `vars`. Falls back to English, then to the key. */
export function t(key, vars) {
  let s = DICTS[lang][key];
  if (s === undefined) s = en[key];
  if (s === undefined) s = key;
  if (vars) s = s.replace(/\{(\w+)\}/g, (m, k) => (vars[k] === undefined ? m : String(vars[k])));
  return s;
}

/** Like t(), but returns `fallback` (default: the raw value) when the key is unknown. */
export function tv(prefix, value, fallback) {
  const k = `${prefix}.${value}`;
  if (DICTS[lang][k] !== undefined || en[k] !== undefined) return t(k);
  return fallback === undefined ? String(value ?? "") : fallback;
}

export function fmtTime(iso) {
  const d = iso instanceof Date ? iso : new Date(iso);
  if (Number.isNaN(d.getTime())) return "";
  return d.toLocaleTimeString(locale(), { hour: "2-digit", minute: "2-digit", hour12: false });
}

export function fmtDateTime(iso) {
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return "";
  const today = new Date();
  const same = d.toDateString() === today.toDateString();
  if (same) return fmtTime(d);
  return d.toLocaleString(locale(), { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit", hour12: false });
}

export function fmtDay(ymd) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(ymd || ""));
  if (!m) return String(ymd || "");
  const d = new Date(Number(m[1]), Number(m[2]) - 1, Number(m[3]));
  return d.toLocaleDateString(locale(), { weekday: "short", day: "numeric", month: "short", year: "numeric" });
}

setLang(lang);
