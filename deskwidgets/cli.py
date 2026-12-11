"""deskctl command line (same commands, arguments and output as the former bash script)."""

import io
import json
import os
import shutil
import sys
import time

from . import VERSION, core

USAGE = """Pakai:
  deskctl audit init <file.json>          salin JSON ke audit.json
  deskctl audit list                      tampilkan daftar tugas
  deskctl audit add "<area>" "<tugas>" <prioritas> <estimasi> [catatan]
                                          tambah tugas baru (id berikutnya, status belum, createdAt
                                          sekarang); prioritas Tinggi|Sedang|Rendah, estimasi menit
                                          (90, 90m, 2j, 1j30); audit.json dibuat kalau belum ada
  deskctl audit start <id>                status berjalan + timer + acara kalender
  deskctl audit waitpr <id> [catatan]     status menunggu-pr: kode selesai tapi PR BELUM dibuka (beda dengan
                                          review = PR sudah terbuka); timer di-reset, acara kalender diakhiri
  deskctl audit review <id> [pr]          status review (PR menunggu review/merge), timer di-reset,
                                          penanda 15 mnt di kalender "Audit UI · Review"
  deskctl audit revise <id> "<catatan>" [menit]
                                          status revisi (perubahan diminta), timer (default 30 mnt),
                                          acara di kalender "Audit UI · Revisi"
  deskctl audit done <id> [pr]            status selesai (+pr), reset timer, akhiri acara kalender
  deskctl audit cancel <id> "<alasan>"    status dibatalkan (cancelledAt, history "batal"); timer di-reset
                                          kalau tugas itu yang berjalan; acara kalender audit-/revisi-
                                          diakhiri sekarang; PR tetap seperti apa adanya
  deskctl audit hold <id> [alasan]        status hold (dijeda sementara, bukan batal): status sebelumnya +
                                          alasan disimpan (holdFrom/holdReason, history "hold"), timer tugas
                                          itu dijeda, acara kalender hari ini diakhiri
  deskctl audit resume <id>               kembali ke status sebelum hold (default berjalan); berjalan/revisi:
                                          timer lanjut dari sisa waktu + acara kalender baru
  deskctl audit set <id> <field> <value>  ubah satu field (estimateMin angka; "" = hapus)
  deskctl audit resync                    rapikan acara kalender hari ini sesuai audit.json:
                                          tugas yang dimulai hari ini punya acara "audit-<id>";
                                          yang sudah review/revisi/selesai diakhiri saat pertama
                                          masuk review (history), kalau tidak ada: finishedAt
  deskctl audit … --profile <developer|marketing|design>
                                          semua perintah audit untuk daftar tugas profil itu; tanpa --profile
                                          deskctl audit = audit.json (developer/PM). Profil lain punya file sendiri
                                          (tasks-marketing.json, tasks-design.json; format sama, mulai kosong)
  deskctl task <perintah audit…> [--profile <p>]
                                          sama dengan deskctl audit, tapi default = daftar tugas profil AKTIF
                                          (untuk perintah manual), mis. task add "Konten" "Banner" Sedang 30
  deskctl audit conflicts [--once] [--json] [--no-notify]
                                          PR tugas review/menunggu-pr yang KONFLIK dengan base branch (badge
                                          "Konflik"). Tanpa --once: hasil tersimpan; --once: cek sekarang lewat
                                          `gh api` (hanya baca), simpan ke pr-conflicts.json, notifikasi + catatan
                                          untuk konflik baru. deskctl serve & app macOS mengecek tiap
                                          conflicts.interval dtk (default 300)
  deskctl config show                     tampilkan config efektif (backend, widget, template, repo, …)
  deskctl config path                     path config.json
  deskctl config get <kunci>              nilai mentah, mis. terminal.target, widgets.enabled
  deskctl config set <kunci> <nilai>      ubah satu kunci bertitik (nilai JSON atau teks), mis.
                                          set calendar.name "Kerja"; set prompt.prefix "[Widget #{item}]";
                                          set theme.name comic (auto light dark pastel anime comic)
  deskctl config unset <kunci>            hapus kunci (kembali ke default)
  deskctl config set-backend <herdr|tmux|terminal|clipboard> [target] [--app Terminal|iTerm2]
                                          herdr: pane "w1:p2" / nama agent; tmux: "sesi:window.pane";
                                          terminal: "" (tab depan), "<jendela>:<tab>", atau tty "/dev/ttys003";
                                          clipboard: salin teks ke clipboard (Linux/Windows, UI web)
                                          target = cadangan: widget Prompt mengirim ke sesi PM aktif (lihat
                                          deskctl sessions); sematkan target: config set terminal.follow fixed
  deskctl config enable-widget <id>…      aktifkan widget (audit calendar schedule timer notes prompt
  deskctl config disable-widget <id>…     pmDialog herdr emulator); widget mati tidak tampil & tidak polling.
                                          Di profil marketing: audit calendar schedule timer notes links kpi
                                          palette; design: audit calendar schedule timer notes palette moodboard
                                          links (tersimpan di widgets.byProfile.<profil>)
                                          island = Dynamic Island app macOS, ideas (alias ide) = Rencana Ide:
                                          semua profil, default nyala (dimatikan lewat widgets.disabled)
                                          widget alat profil, default nyala di profilnya (widgets.disabled):
                                          devtools (Alat Dev, developer), channels (Kanal Marketing, marketing),
                                          designtools (Alat Desain, design)
  deskctl config set profile.name <developer|marketing|design>
                                          profil app macOS: set widget + layout per peran. developer = seperti
                                          biasa (PM/AI); marketing = Tugas manual, Kalender, Jadwal, Catatan, Timer,
                                          Tautan Cepat, Target/KPI, Kanal Marketing; design = Tugas manual, Catatan,
                                          Timer, Palet Warna, Moodboard (folder gambar: config set moodboard.dir
                                          <folder>), Alat Desain; developer juga punya Alat Dev
  deskctl config add-template "<label>" ["<teks>"]   chip aksi cepat di widget Prompt (teks default = label)
  deskctl config remove-template "<label>"
  deskctl config add-repo <nama|owner/nama> <label> [--owner <org>]
                                          tambah/ubah repo; tiap repo boleh punya org sendiri
  deskctl config remove-repo <nama|label>
  deskctl config set-org <org>            org default untuk repo tanpa owner
  deskctl config default-repo <nama>      repo untuk nomor PR tanpa prefiks (#809)
                                          PR di audit review/done/set pr dinormalisasi: "#809" -> "<default>#809",
                                          "app#809" -> nama repo; repo bernama sama di dua org -> "owner/nama#809"
  deskctl config migrate [--target <t>] [--wallpaper-dir <dir>]
                                          ubah config lama (org/default/repos) ke versi 2 (backup dulu);
                                          backend herdr dipertahankan
  deskctl cal end <key> <ISO8601>         akhiri acara <key> pada waktu itu
  deskctl cal get <key>                   tampilkan mulai/selesai/judul acara <key>
  deskctl cal add <key> <audit|review|revisi> "<judul>" <mulaiISO> <selesaiISO>
                                          buat/perbarui acara (awalan [Audit]/[Review]/[Revisi]
                                          ditambahkan kalau judul belum diawali "[")
  deskctl notify "<judul>" "<isi>" [--item <id>] [--url <link>]
                                          kabar PM ke widget Prompt Audit + notifikasi macOS
                                          (pm-messages.json, 50 terakhir); pane pengirim dicatat, balasan
                                          kabar kembali ke pane itu
  deskctl reply "<teks>" [--item <id>]    balasan PM untuk prompt dari widget (wajib di backend terminal yang
                                          layarnya tidak dibaca; di herdr/tmux juga diterima)
  deskctl hook [--clear]                  untuk hook Claude Code (JSON di stdin): Notification permission_prompt
                                          -> popup izin PM; idle_prompt & notifikasi lain hanya dicatat di
                                          hook.log (tanpa popup); --clear (Stop/UserPromptSubmit/PostToolUse) ->
                                          tutup popup. Hanya sesi PM: pane herdr di workspace pm.workspaces
                                          (default ["pm"]; [] = semua), workspace lain tidak pernah. Kalau
                                          workspace tidak diketahui (tmux): cwd SAMA PERSIS dengan pm.cwd (bukan
                                          subfolder) atau env DESKWIDGETS_ROLE=pm
                                          Pane asal (HERDR_PANE_ID / TMUX_PANE) dicatat: jawaban popup kembali
                                          ke pane itu; UserPromptSubmit/permission menjadikannya sesi PM aktif
  deskctl ask --from-hook                 sama dengan `deskctl hook`
  Pemilik tugas: pane yang terakhir menjalankan deskctl audit untuk tugas itu; prompt widget yang membawa
  #id dikirim ke pane itu selama masih berisi sesi Claude.
  deskctl sessions [--json]               sesi PM yang tercatat (pm-sessions.json, terbaru = aktif) + ke mana
                                          widget Prompt mengirim sekarang (terminal.follow active|fixed)
  deskctl sessions prune                  buang sesi yang pane-nya sudah tidak ada
  deskctl links [list]                    widget Tautan Cepat (links.json)
  deskctl links add "<judul>" <url|path>  tambah tautan: alamat web, mailto:, atau path file/app
  deskctl links remove <id|judul>
  deskctl kpi [list]                      widget Target/KPI (kpi.json)
  deskctl kpi add "<label>" <target> [capaian] [satuan]
  deskctl kpi set <id|label> <capaian>    capaian baru; "+5" = tambah 5 dari nilai sekarang
  deskctl kpi target <id|label> <target>  ubah angka target
  deskctl kpi remove <id|label>
  deskctl ide [list] [--json]             widget Rencana Ide (ideas.json, alias: idea): ide ke depan, bukan
                                          tugas; dikelompokkan per target, terdekat dulu
  deskctl ide add "<judul>" [target] [prioritas] [catatan]
                                          target: bulan-ini | bulan-depan | kuartal-ini | nanti (default) |
                                          YYYY-MM; prioritas Tinggi|Sedang (default)|Rendah
  deskctl ide set <id|judul> <field> <nilai>
                                          field: judul catatan target prio status ("" = hapus catatan)
  deskctl ide status <id|judul> <status>  ide | direncanakan | dikerjakan | selesai | dibuang
  deskctl ide task <id|judul> [estimasi] [--profile <p>]
                                          jadikan tugas (seperti task add, area "Ide", estimasi default 30) di
                                          daftar tugas profil aktif; ide jadi "dikerjakan" + taut ke id tugas
  deskctl ide rm <id|judul>
  deskctl palette [list]                  widget Palet Warna (palette.json)
  deskctl palette new "<nama>" [hex…]     palet baru, mis. new "Brand" "#FF8FB8" 5B4A6B
  deskctl palette add <id|nama> <hex>…    tambah warna ke palet
  deskctl palette remove <id|nama> [hex]  hapus satu warna, atau seluruh palet
  deskctl tools [list] [--json]          ringkasan widget alat profil aktif (nyala/mati), tautan Figma, rencana
                                          konten 7 hari ke depan
  deskctl tools figma [list] [--json]     tautan Figma widget Alat Desain (design-tools.json)
  deskctl tools figma add <url> ["<judul>"]
                                          hanya alamat figma.com; tanpa judul = bagian akhir URL
  deskctl tools figma remove <id|judul>
  deskctl content [list] [--json]         rencana konten widget Kanal Marketing (content-plan.json), urut tanggal
  deskctl content add <tanggal> "<judul>" [kanal] [status]
                                          tanggal YYYY-MM-DD | hari-ini | besok | +N (hari dari sekarang);
                                          status ide | draft | terjadwal | tayang (default ide)
  deskctl content status <id|judul> <status>
  deskctl content move <id|judul> <tanggal>
  deskctl content remove <id|judul>       (juga: deskctl tools content ...)
  deskctl note "<teks>"                   tambah baris "HH:MM <teks>" ke Catatan hari ini (notes/<tanggal>.txt);
                                          perubahan status audit & notify dicatat otomatis (matikan:
                                          deskctl config set notes.autoLog false)
  deskctl timer <menit> ["<label>"]       set timer dan mulai
  deskctl timer pause | reset [menit]      reset (opsional: atur ulang ke N menit tanpa mulai)
  deskctl schedule "<judul>" <HH:MM> <menit>   tambah acara hari ini di kalender "Audit UI"
  deskctl schedule-delete <key>           hapus acara yang dibuat deskctl (key dicetak saat dibuat)
  deskctl mcp list | add | remove | enable | disable | sync | status | import <ai> | path
                                          hub MCP: satu daftar server MCP (mcp.json) yang disalin ke semua AI
                                          terpasang (Claude Code, Codex, Claude Desktop, Cursor, Gemini CLI);
                                          hanya server buatan DeskWidgets yang diubah. Detail: deskctl mcp help
  deskctl agents [--once] [--json]       agent (Claude Code di pane herdr lain) yang menunggu kamu: dialog trust
                                          folder, izin perintah, pilihan. Tanpa --once: daftar tersimpan; --once:
                                          pindai sekali sekarang (hanya baca, tidak pernah mengetik ke pane)
  deskctl agents dismiss <id|pane>        abaikan popup itu (muncul lagi kalau jenis dialognya berubah)
  deskctl agents open <id|pane>           buka pane-nya (herdr agent focus <pane>)
  deskctl watch-agents [--interval N] [--no-notify]
                                          pindai terus tiap N dtk (default agents.interval, 5) + notifikasi
                                          sistem untuk tiap dialog baru; Ctrl+C untuk berhenti
  deskctl serve [--host 127.0.0.1] [--port 47823] [--open] [--token-file PATH] [--mobile]
                                          UI web (dashboard semua widget) di browser / app desktop
  deskctl serve --mobile [--host <ip>] [--no-lan]
                                          juga melayani app HP "DeskWidgets Mobile" (/api/mobile) lewat HTTPS di
                                          IP LAN (Wi-Fi) dan Tailscale Mac ini (atau hanya --host) + 127.0.0.1
  deskctl mobile pair [--json]            QR + kode 6 digit untuk menyambungkan HP (5 menit, sekali pakai)
  deskctl mobile status [--json]          server, jumlah HP, dan relay (Agora)
  deskctl config set relay.appId <id>     relay untuk di luar Wi-Fi (proyek Agora khusus, tanpa App Certificate)
  deskctl mobile devices [--json]         HP yang tersambung
  deskctl mobile revoke <id|nama>         cabut akses satu HP
  deskctl mobile voice [--json]           mode suara (agora/device), status ngobrol, pemakaian menit (total + RTC)
  deskctl version                         versi deskctl
"""


class Exit(Exception):
    def __init__(self, code):
        Exception.__init__(self, code)
        self.code = code


class IO(object):
    """Collects output and prints it at the very end, like the old script: `deskctl … | head -1` can close the
    pipe early without killing deskctl halfway through an update."""

    def __init__(self):
        self.out = io.StringIO()
        self.err = io.StringIO()

    def print(self, s=""):
        self.out.write(s + "\n")

    def eprint(self, s=""):
        self.err.write(s + "\n")

    def result(self, r):
        for l in r.err:
            self.eprint(l)
        for l in r.out:
            self.print(l)

    def flush(self):
        for stream, buf in ((sys.stderr, self.err), (sys.stdout, self.out)):
            text = buf.getvalue()
            if not text:
                continue
            try:
                b = getattr(stream, "buffer", None)
                if b is not None:
                    b.write(text.encode("utf-8", "replace"))
                    b.flush()
                else:
                    stream.write(text)
                    stream.flush()
            except (BrokenPipeError, OSError, ValueError):
                # Reader went away (`deskctl … | head -1`): silence the stream so the exit flush cannot fail.
                try:
                    devnull = os.open(os.devnull, os.O_WRONLY)
                    os.dup2(devnull, stream.fileno())
                except (OSError, ValueError, AttributeError):
                    pass


def usage_exit(o, msg, code=2):
    o.eprint(msg)
    raise Exit(code)


# ---------------------------------------------------------------------------------------------------------
# config


def _config(o, sub, args):
    c = core.load_config()
    CONFIG = core.config_path()

    def usage():
        raise core.DeskError(
            "pakai: deskctl config show | path | get <kunci> | set <kunci> <nilai> | unset <kunci> |"
            " set-backend <herdr|tmux|terminal|clipboard> [target] [--app Terminal|iTerm2] |"
            " enable-widget <id>... | disable-widget <id>... | add-template <label> [teks] | remove-template <label> |"
            " add-repo <nama|owner/nama> <label> [--owner org] | remove-repo <nama|label> | set-org <org> |"
            " default-repo <nama> | migrate [--target t] [--wallpaper-dir dir]", 1)

    def opt(name):
        if name in args:
            i = args.index(name)
            if i + 1 >= len(args):
                usage()
            v = args[i + 1]
            del args[i:i + 2]
            return v
        return None

    def show():
        e = core.eff(c)
        o.print("config  : %s%s" % (CONFIG, "  (format lama; jalankan: deskctl config migrate)" if e["legacy"] else ""))
        o.print("backend : %s  target %s%s" % (e["backend"], e["target"] or "(belum diatur)",
                                               ("  app " + e["app"]) if e["backend"] in ("terminal", "tmux") else ""))
        ss = core.sessions_read()
        o.print("ikuti   : %s%s" % (e["follow"], ("  (sesi aktif: %s %s)" % (core.session_label(ss[0]), ss[0]["pane"]))
                                    if ss and e["follow"] == "active" else ""))
        prof = core.profile_name(c)
        o.print("profil  : %s" % prof)
        o.print("widgets : %s" % " ".join(w for w in core.active_widgets(c) if not (w == "herdr" and e["backend"] != "herdr")))
        o.print("island  : %s" % ("nyala" if core.default_on_enabled(c, "island") else "mati (widgets.disabled)"))
        o.print("prefix  : %s" % e["prefix"])
        for t in e["templates"]:
            o.print("template: %-16s -> %s" % (t.get("label"), t.get("text") or t.get("label")))
        o.print("kalender: %s" % e["calendar"])
        from . import mobile
        rid = mobile.relay_app_id(c)
        o.print("relay   : %s" % (("App ID " + mobile.mask(rid)) if rid else "mati (relay.appId kosong)"))
        th = c.get("theme") if isinstance(c.get("theme"), dict) else {}
        o.print("tema    : %s" % (th.get("name") or "(bawaan)"))
        o.print("default : %s" % (e["default"] or "(belum ada)"))
        for r in e["repos"]:
            o.print("repo    : %-34s label %s" % (r["owner"] + "/" + r["name"], r["label"]))
        pm = e["pm"]
        rules = core.pm_rules(c)
        o.print("pm      : cwd %s (persis)  workspaces %s  role env DESKWIDGETS_ROLE=pm  acceptAllSessions=%s" % (
            " ".join(core._str_list(pm.get("cwd"))) or "-", ",".join(rules["workspaces"]) or "(semua)",
            rules["acceptAll"]))
        from . import agents
        s = agents.settings(c)
        o.print("agents  : %s  tiap %g dtk  jenis %s  notifikasi %s" % (
            "aktif" if s["enabled"] else "mati", s["interval"], ",".join(s["kinds"]) or "-", "ya" if s["notify"] else "tidak"))
        from . import conflicts
        s = conflicts.settings(c)
        o.print("konflik : %s  tiap %g dtk  notifikasi %s  gh %s" % (
            "aktif" if s["enabled"] else "mati", s["interval"], "ya" if s["notify"] else "tidak",
            conflicts.gh_path(c) or "(tidak ditemukan)"))

    def getk(obj, key):
        for k in key.split("."):
            if not isinstance(obj, dict) or k not in obj:
                return None
            obj = obj[k]
        return obj

    if sub == "show":
        show()
        return
    if sub == "path":
        o.print(CONFIG)
        return
    if sub == "get" and len(args) == 1:
        v = getk(c, args[0])
        o.print(json.dumps(v, ensure_ascii=False, indent=2) if isinstance(v, (dict, list)) else ("" if v is None else str(v)))
        return
    if sub == "set" and len(args) == 2:
        try:
            v = json.loads(args[1])
        except ValueError:
            v = args[1]
        if args[0] == "relay.appId":
            from . import mobile
            v = args[1].strip()
            if not mobile.APP_ID_RE.match(v):
                raise core.DeskError("relay.appId harus 32 digit heksadesimal (App ID dari Agora Console)")
            if v == str(getk(c, "agora.appId") or ""):
                raise core.DeskError("relay.appId harus proyek Agora yang berbeda dari agora.appId (relay memakai "
                                     "proyek tanpa App Certificate)")
        if args[0] == "profile.name":
            v = core.norm_profile(v)
            if not v:
                raise core.DeskError("profil tidak dikenal: %s (pilih: %s)" % (args[1], " ".join(core.PROFILES)))
        set_key(c, args[0], v)
    elif sub == "unset" and len(args) == 1:
        set_key(c, args[0], None)
    elif sub == "set-backend" and 1 <= len(args) <= 4:
        app = opt("--app")
        if not args or args[0] not in core.BACKENDS:
            usage()
        t = c.get("terminal") if isinstance(c.get("terminal"), dict) else {}
        t["backend"] = args[0]
        if len(args) > 1:
            t["target"] = args[1]
        if app:
            t["app"] = app
        c["terminal"] = t
        if args[0] == "tmux" and core.platform_name() != "windows":
            from . import backends
            exe = backends.TmuxBackend(t.get("target", ""), t).exe
            if not (os.access(exe, os.X_OK) if "/" in exe else shutil.which(exe)):
                o.eprint("peringatan: tmux tidak ditemukan; pasang dulu (macOS: brew install tmux, Linux: sudo apt "
                         "install tmux) atau atur terminal.tmuxPath. Tanpa tmux: deskctl config set-backend clipboard")
    elif sub in ("enable-widget", "disable-widget") and args:
        prof = core.profile_name(c)
        avail = core.profile_available(prof)
        ws = list(core.profile_widgets(c))
        rest = []
        for a in args:
            w = core.norm_widget(a)
            if w in core.DEFAULT_ON_WIDGETS:          # Dynamic Island / Rencana Ide: every profile, widgets.disabled
                core.set_default_on(c, w, sub == "enable-widget")
                continue
            if w not in avail:
                raise core.DeskError("widget tidak dikenal%s: %s (pilih: %s)" % (
                    "" if prof == "developer" else " di profil " + prof, a,
                    " ".join(avail + [x for x in core.DEFAULT_ON_WIDGETS if x not in avail])))
            if w in core.PROFILE_TOOLS.values():      # profile tool widget: on by default, widgets.disabled
                core.set_default_on(c, w, sub == "enable-widget")
                continue
            rest.append(w)
        avail = [w for w in avail if w not in core.PROFILE_TOOLS.values() and w not in core.DEFAULT_ON_WIDGETS]
        for w in rest:
            if sub == "enable-widget" and w not in ws:
                ws.append(w)
            if sub == "disable-widget" and w in ws:
                ws.remove(w)
        cur = c.get("widgets") if isinstance(c.get("widgets"), dict) else {}
        if rest and prof == "developer":
            c["widgets"] = dict(cur, enabled=[w for w in avail if w in ws])
        elif rest:  # other profiles keep their own list; widgets.enabled (developer) stays as it is
            by = dict(cur.get("byProfile") if isinstance(cur.get("byProfile"), dict) else {})
            by[prof] = [w for w in avail if w in ws]
            c["widgets"] = dict(cur, byProfile=by)
    elif sub == "add-template" and 1 <= len(args) <= 2:
        ts = [dict(t) for t in core.eff(c)["templates"]]
        text = args[1] if len(args) > 1 and args[1] else args[0]
        for t in ts:
            if t.get("label") == args[0]:
                t["text"] = text
                break
        else:
            ts.append({"label": args[0], "text": text})
        c["prompt"] = dict(c.get("prompt") or {}, templates=ts)
    elif sub == "remove-template" and len(args) == 1:
        ts = [dict(t) for t in core.eff(c)["templates"]]
        left = [t for t in ts if t.get("label") != args[0]]
        if len(left) == len(ts):
            raise core.DeskError("template %r tidak ada" % args[0])
        c["prompt"] = dict(c.get("prompt") or {}, templates=left)
    elif sub == "add-repo" and 2 <= len(args) <= 4:
        owner = opt("--owner")
        if len(args) != 2:
            usage()
        name, label = args
        if "/" in name:
            owner, name = name.split("/", 1)
        owner = owner or c.get("org") or ""
        if not owner:
            raise core.DeskError("owner/org belum diketahui; pakai add-repo <owner/nama> <label> atau --owner <org>")
        rs = c.setdefault("repos", [])
        for r in rs:
            r_owner = r.get("owner") or c.get("org") or ""
            if str(r.get("name", "")).lower() == name.lower() and r_owner.lower() == owner.lower():
                r["label"] = label
                r["owner"] = owner
                break
        else:
            rs.append({"owner": owner, "name": name, "label": label})
        if not c.get("default"):
            c["default"] = name
    elif sub == "remove-repo" and len(args) == 1:
        r = core.find_repo(c, args[0])
        if not r:
            raise core.DeskError("repo %r tidak ada" % args[0])
        c["repos"] = [x for x in c.get("repos", []) if not (str(x.get("name", "")).split("/")[-1] == r["name"]
                      and (x.get("owner") or c.get("org") or "") in (r["owner"], ""))]
        if str(c.get("default", "")).lower() == r["name"].lower():
            c["default"] = (core.repos(c)[0]["name"] if core.repos(c) else "")
    elif sub == "set-org" and len(args) == 1:
        c["org"] = args[0]
    elif sub == "default-repo" and len(args) == 1:
        name = core.resolve_repo(c, args[0])
        if not core.find_repo(c, name):
            if not c.get("org") and "/" not in name:
                raise core.DeskError("repo %r belum ada; tambah dulu dengan add-repo" % args[0])
            c.setdefault("repos", []).append({"owner": name.split("/")[0] if "/" in name else c["org"],
                                              "name": name.split("/")[-1], "label": name.split("/")[-1]})
        c["default"] = name.split("/")[-1] if "/" in name and sum(
            1 for r in core.repos(c) if r["name"] == name.split("/")[-1]) == 1 else name
    elif sub == "migrate":
        target = opt("--target")
        wall = opt("--wallpaper-dir")
        if args:
            usage()
        if "version" in c and target is None and wall is None:
            o.print("config sudah versi %s; tidak ada yang diubah" % c["version"])
            show()
            return
        if os.path.exists(CONFIG):
            bak = CONFIG + ".bak-" + time.strftime("%Y%m%d-%H%M%S")
            shutil.copy2(CONFIG, bak)
            o.print("backup: %s" % bak)
        if "version" not in c:
            e = core.eff(c)
            c["repos"] = [{"owner": r["owner"], "name": r["name"], "label": r["label"]} for r in e["repos"]]
            t = c.get("terminal") if isinstance(c.get("terminal"), dict) else {}
            t.setdefault("backend", "herdr")
            t.setdefault("target", "")
            c["terminal"] = t
            c.setdefault("widgets", {"enabled": e["widgets"]})
            c["version"] = 2
        if target is not None:
            c["terminal"]["target"] = target
        if wall is not None:
            c["theme"] = dict(c.get("theme") or {}, wallpaperDir=wall)
    else:
        usage()
    core.save_config(c)
    show()


def set_key(obj, key, val):
    ks = key.split(".")
    for k in ks[:-1]:
        if not isinstance(obj.get(k), dict):
            obj[k] = {}
        obj = obj[k]
    if val is None:
        obj.pop(ks[-1], None)
    else:
        obj[ks[-1]] = val


# ---------------------------------------------------------------------------------------------------------


def _parse_opts(args, names, o, prog):
    """--item/--url style options; returns (positional, {name: value})."""
    pos, opts = [], {}
    i = 0
    while i < len(args):
        a = args[i]
        if a in names and i + 1 < len(args):
            opts[a] = args[i + 1]
            i += 2
            continue
        if a.startswith("--"):
            raise core.DeskError("opsi tidak dikenal: %s" % a)
        pos.append(a)
        i += 1
    return pos, opts


def _take_profile(o, args, cmd):
    """Remove `--profile <name>` / `--profile=<name>` from args; (args, profile or None)."""
    out, prof, i = [], None, 0
    while i < len(args):
        a = args[i]
        if a == "--profile" or a.startswith("--profile="):
            v = a.split("=", 1)[1] if "=" in a else (args[i + 1] if i + 1 < len(args) else "")
            i += 1 if "=" in a else 2
            prof = core.norm_profile(v)
            if not prof:
                usage_exit(o, "deskctl %s: profil tidak dikenal: %r (developer|marketing|design)" % (cmd, v))
            continue
        out.append(a)
        i += 1
    return out, prof


def _audit(o, args, cmd="audit"):
    """deskctl audit … (PM: default audit.json = profil developer) and deskctl task … (manual: default the
    active profile's list); both accept --profile <developer|marketing|design>."""
    args, prof = _take_profile(o, list(args), cmd)
    if prof is None:
        prof = core.profile_name(core.load_config()) if cmd == "task" else "developer"
    with core.tasks_profile(prof):
        _audit_run(o, args)


def _audit_run(o, args):
    sub = args[0] if args else ""
    a = args[1:]
    n = len(a)
    if sub == "init":
        if n != 1 or not os.path.isfile(a[0]):
            usage_exit(o, "pakai: deskctl audit init <file.json>")
        o.result(core.audit_init(a[0]))
    elif sub == "list":
        o.result(core.audit_list())
    elif sub == "add":
        if not (4 <= n <= 5 and a[0] and a[1]):
            usage_exit(o, "pakai: deskctl audit add \"<area>\" \"<tugas>\" <Tinggi|Sedang|Rendah> <estimasi menit> [catatan]")
        o.result(core.audit_add(a[0], a[1], a[2], a[3], a[4] if n > 4 else ""))
    elif sub == "start":
        if n != 1:
            usage_exit(o, "pakai: deskctl audit start <id>")
        o.result(core.audit_start(a[0]))
    elif sub == "review":
        if not 1 <= n <= 2:
            usage_exit(o, "pakai: deskctl audit review <id> [pr]")
        o.result(core.audit_review(a[0], a[1] if n > 1 else ""))
    elif sub == "revise":
        if not (2 <= n <= 3 and a[1]):
            usage_exit(o, "pakai: deskctl audit revise <id> \"<catatan singkat>\" [menit]")
        if n > 2 and a[2] and not a[2].isdigit():
            usage_exit(o, "deskctl: menit harus angka")
        o.result(core.audit_revise(a[0], a[1], a[2] if n > 2 and a[2] else "30"))
    elif sub == "done":
        if not 1 <= n <= 2:
            usage_exit(o, "pakai: deskctl audit done <id> [pr]")
        o.result(core.audit_done(a[0], a[1] if n > 1 else ""))
    elif sub == "cancel":
        if not (n == 2 and a[1]):
            usage_exit(o, "pakai: deskctl audit cancel <id> \"<alasan>\"")
        o.result(core.audit_cancel(a[0], a[1]))
    elif sub == "waitpr":
        if not 1 <= n <= 2:
            usage_exit(o, "pakai: deskctl audit waitpr <id> [catatan]")
        o.result(core.audit_waitpr(a[0], a[1] if n > 1 else ""))
    elif sub == "hold":
        if not 1 <= n <= 2:
            usage_exit(o, "pakai: deskctl audit hold <id> [alasan]")
        o.result(core.audit_hold(a[0], a[1] if n > 1 else ""))
    elif sub == "resume":
        if n != 1:
            usage_exit(o, "pakai: deskctl audit resume <id>")
        o.result(core.audit_resume(a[0]))
    elif sub == "resync":
        if n != 0:
            usage_exit(o, "pakai: deskctl audit resync")
        o.result(core.audit_resync())
    elif sub == "conflicts":
        _conflicts(o, a)
    elif sub == "set":
        if n != 3:
            usage_exit(o, "pakai: deskctl audit set <id> <field> <value>")
        o.result(core.audit_set(a[0], a[1], a[2]))
    else:
        o.print(USAGE.rstrip("\n"))
        raise Exit(2)


def _conflicts(o, args):
    from . import conflicts
    bad = [x for x in args if x not in ("--once", "--json", "--no-notify")]
    if bad:
        usage_exit(o, "pakai: deskctl audit conflicts [--once] [--json] [--no-notify]")
    once = "--once" in args
    if once:
        r = conflicts.check_once(notify="--no-notify" not in args)
        st = r["state"]
    else:
        st = conflicts.read_state()
    if "--json" in args:
        o.print(json.dumps(conflicts.public(st), ensure_ascii=False, indent=2))
        return
    if st.get("problem"):
        o.eprint("deskctl: %s" % st["problem"])
    prs = st.get("prs") or []
    if not prs:
        if not st.get("problem"):
            o.print("tidak ada PR tugas review/menunggu-pr untuk dicek%s" % (
                "" if once else " (data tersimpan; cek sekarang: deskctl audit conflicts --once)"))
        if once and st.get("problem"):
            raise Exit(1)
        return
    n = sum(1 for e in prs if e.get("state") == "conflict")
    for e in sorted(prs, key=lambda e: (e.get("state") != "conflict", str(e.get("item")))):
        o.print(conflicts.describe(e))
    o.print("%d PR konflik dari %d PR%s" % (n, len(prs), "" if once else " (tersimpan %s)" % (st.get("checkedAt") or "-")))


def _links(o, args):
    sub = args[0] if args else "list"
    a = args[1:]
    if sub == "list" and not a:
        items = core.links_read()
        if not items:
            o.print("belum ada tautan (tambah: deskctl links add \"<judul>\" <url|path>)")
        for it in items:
            o.print("%-4s %-24s %s" % (it.get("id"), it.get("title") or "", it.get("url") or ""))
    elif sub == "add" and len(a) == 2 and a[1]:
        o.result(core.links_add(a[0], a[1]))
    elif sub == "remove" and len(a) == 1:
        o.result(core.links_remove(a[0]))
    else:
        usage_exit(o, "pakai: deskctl links [list] | add \"<judul>\" <url|path> | remove <id|judul>")


def _kpi(o, args):
    sub = args[0] if args else "list"
    a = args[1:]
    if sub == "list" and not a:
        items = core.kpi_read()
        if not items:
            o.print("belum ada target (tambah: deskctl kpi add \"<label>\" <target> [capaian] [satuan])")
        for it in items:
            o.print(core.kpi_line(it))
    elif sub == "add" and 2 <= len(a) <= 4 and a[0]:
        o.result(core.kpi_add(a[0], a[1], a[2] if len(a) > 2 else 0, a[3] if len(a) > 3 else ""))
    elif sub in ("set", "target") and len(a) == 2:
        o.result(core.kpi_set(a[0], a[1], "target" if sub == "target" else "current"))
    elif sub == "remove" and len(a) == 1:
        o.result(core.kpi_remove(a[0]))
    else:
        usage_exit(o, "pakai: deskctl kpi [list] | add \"<label>\" <target> [capaian] [satuan] | set <id|label> <capaian> |"
                      " target <id|label> <target> | remove <id|label>")


IDE_USAGE = ("pakai: deskctl ide [list] [--json] | add \"<judul>\" [target] [prioritas] [catatan] |"
             " set <id|judul> <judul|catatan|target|prio|status> <nilai> | status <id|judul> <status> |"
             " task <id|judul> [estimasi] [--profile p] | apply <id|judul> [--repo <label>] | rm <id|judul>"
             " (set … repo <label|->)")


def _ide_apply_args(a):
    """apply <id> [--repo <label>] (--repo may come first; --repo=<label> too) -> (id, repo) or None."""
    a, repo = list(a), None
    for i, x in enumerate(a):
        if x.startswith("--repo="):
            repo = x.split("=", 1)[1]
            del a[i]
            break
        if x == "--repo" and i + 1 < len(a):
            repo = a[i + 1]
            del a[i:i + 2]
            break
    return (a[0], repo) if len(a) == 1 and a[0] and not a[0].startswith("--") else None


def _ide(o, args):
    """deskctl ide … (alias idea): widget Rencana Ide (ideas.json)."""
    args, prof = _take_profile(o, list(args), "ide")
    as_json = "--json" in args
    args = [x for x in args if x != "--json"]
    sub = args[0] if args else "list"
    a = args[1:]
    # target dua kata tanpa tanda kutip: ide add "X" bulan depan Tinggi
    if sub == "add" and len(a) > 2 and a[1].lower() in ("bulan", "kuartal"):
        a = [a[0], a[1] + " " + a[2]] + a[3:]
    if sub == "set" and len(a) > 3 and a[1].lower() == "target" and a[2].lower() in ("bulan", "kuartal"):
        a = [a[0], a[1], a[2] + " " + a[3]] + a[4:]
    if sub in ("-h", "--help", "help"):
        o.print(IDE_USAGE[len("pakai: "):])
    elif sub == "list" and not a:
        if as_json:
            o.print(json.dumps(core.ideas_read(), ensure_ascii=False, indent=2))
        else:
            o.result(core.ideas_list())
    elif sub == "add" and 1 <= len(a) <= 4 and a[0]:
        o.result(core.idea_add(a[0], a[1] if len(a) > 1 else "", a[2] if len(a) > 2 else "", a[3] if len(a) > 3 else ""))
    elif sub == "set" and len(a) == 3:
        o.result(core.idea_set(a[0], a[1], a[2]))
    elif sub == "status" and len(a) == 2:
        o.result(core.idea_status(a[0], a[1]))
    elif sub in ("task", "tugas") and 1 <= len(a) <= 2:
        o.result(core.idea_to_task(a[0], a[1] if len(a) > 1 else "30", prof))
    elif sub in ("rm", "remove", "hapus") and len(a) == 1:
        o.result(core.idea_remove(a[0]))
    elif sub in ("apply", "terapkan") and _ide_apply_args(a):
        key, repo = _ide_apply_args(a)
        o.result(core.idea_apply(key, repo))
    else:
        usage_exit(o, IDE_USAGE)


def _palette(o, args):
    sub = args[0] if args else "list"
    a = args[1:]
    if sub == "list" and not a:
        items = core.palette_read()
        if not items:
            o.print("belum ada palet (buat: deskctl palette new \"<nama>\" [hex...])")
        for it in items:
            cs = it.get("colors") if isinstance(it.get("colors"), list) else []
            o.print("%-4s %-20s %s" % (it.get("id"), it.get("name") or "", " ".join(str(c) for c in cs)))
    elif sub == "new" and a and a[0]:
        o.result(core.palette_new(a[0], a[1:]))
    elif sub == "add" and len(a) >= 2:
        o.result(core.palette_add(a[0], a[1:]))
    elif sub == "remove" and 1 <= len(a) <= 2:
        o.result(core.palette_remove(a[0], a[1] if len(a) > 1 else None))
    else:
        usage_exit(o, "pakai: deskctl palette [list] | new \"<nama>\" [hex...] | add <id|nama> <hex>... | remove <id|nama> [hex]")


def _json_flag(args):
    """(args without --json, whether --json was given)."""
    return [a for a in args if a != "--json"], "--json" in args


def _emit(o, res, as_json):
    if as_json:
        o.print(json.dumps(res.as_dict(), ensure_ascii=False, indent=2))
    else:
        o.result(res)


def _figma(o, args):
    args, as_json = _json_flag(args)
    sub = args[0] if args else "list"
    a = args[1:]
    if sub == "list" and not a:
        items = core.figma_read()
        if as_json:
            o.print(json.dumps({"figma": items}, ensure_ascii=False, indent=2))
            return
        if not items:
            o.print("belum ada tautan Figma (tambah: deskctl tools figma add <url> [\"<judul>\"])")
        for it in items:
            o.print("%-4s %-24s %s" % (it.get("id"), it.get("title") or "", it.get("url") or ""))
    elif sub == "add" and 1 <= len(a) <= 2 and a[0]:
        _emit(o, core.figma_add(a[0], a[1] if len(a) > 1 else ""), as_json)
    elif sub == "remove" and len(a) == 1:
        _emit(o, core.figma_remove(a[0]), as_json)
    else:
        usage_exit(o, "pakai: deskctl tools figma [list] | add <url> [\"<judul>\"] | remove <id|judul>")


def _content(o, args):
    args, as_json = _json_flag(args)
    sub = args[0] if args else "list"
    a = args[1:]
    if sub == "list" and not a:
        items = core.content_read()
        if as_json:
            o.print(json.dumps({"items": items}, ensure_ascii=False, indent=2))
            return
        if not items:
            o.print("belum ada rencana konten (tambah: deskctl content add <tanggal> \"<judul>\" [kanal] [status])")
        for it in items:
            o.print(core.content_line(it))
    elif sub == "add" and 2 <= len(a) <= 4 and a[1]:
        _emit(o, core.content_add(a[0], a[1], a[2] if len(a) > 2 else "", a[3] if len(a) > 3 else "ide"), as_json)
    elif sub == "status" and len(a) == 2:
        _emit(o, core.content_status(a[0], a[1]), as_json)
    elif sub == "move" and len(a) == 2:
        _emit(o, core.content_move(a[0], a[1]), as_json)
    elif sub == "remove" and len(a) == 1:
        _emit(o, core.content_remove(a[0]), as_json)
    else:
        usage_exit(o, "pakai: deskctl content [list] | add <tanggal> \"<judul>\" [kanal] [status] |"
                      " status <id|judul> <status> | move <id|judul> <tanggal> | remove <id|judul>")


_TOOL_TITLES = {"devtools": "Alat Dev", "designtools": "Alat Desain", "channels": "Kanal Marketing"}


def _tools(o, args):
    sub = next((x for x in args if x != "--json"), "list")
    if sub == "figma":
        rest = list(args)
        rest.remove("figma")
        return _figma(o, rest)
    if sub == "content":
        rest = list(args)
        rest.remove("content")
        return _content(o, rest)
    args, as_json = _json_flag(args)
    if args not in ([], ["list"]):
        usage_exit(o, "pakai: deskctl tools [list] [--json] | figma ... | content ...")
    s = core.tools_summary()
    if as_json:
        o.print(json.dumps(s, ensure_ascii=False, indent=2))
        return
    o.print("profil  : %s" % s["profile"])
    o.print("widget  : %s (%s) %s" % (s["tool"], _TOOL_TITLES[s["tool"]],
                                      "nyala" if s["toolOn"] else "mati (widgets.disabled)"))
    o.print("figma   : %d tautan" % len(s["figma"]))
    for it in s["figma"]:
        o.print("  %-4s %-22s %s" % (it.get("id"), it.get("title") or "", it.get("url") or ""))
    o.print("konten  : %d rencana dalam 7 hari ke depan" % s["contentNext7Days"])
    for it in s["content"]:
        o.print("  " + core.content_line(it))


def _cal(o, args):
    import datetime
    import re
    sub = args[0] if args else ""
    a = args[1:]
    res = core.Result()
    if sub == "end":
        if len(a) != 2:
            usage_exit(o, "pakai: deskctl cal end <key> <ISO8601>")
        end = core.parse_iso(a[1])
        if not end:
            raise core.DeskError("waktu bukan ISO8601: %r" % a[1])
        core.cal_cmd({"op": "end", "key": a[0], "end": end.isoformat()}, res)
    elif sub == "add":
        if not (len(a) == 5 and re.fullmatch(r"audit|review|revisi", a[1]) and a[2]):
            usage_exit(o, "pakai: deskctl cal add <key> <audit|review|revisi> \"<judul>\" <mulaiISO> <selesaiISO>")
        key, kind, title = a[0], a[1], a[2]
        start, end = core.parse_iso(a[3]), core.parse_iso(a[4])
        if not start or not end:
            raise core.DeskError("waktu bukan ISO8601: %s" % (a[3] if not start else a[4]))
        if end <= start:
            raise core.DeskError("waktu selesai harus setelah waktu mulai")
        if not title.startswith("["):
            title = "[%s] %s" % (kind.capitalize(), title)
        core.cal_cmd({"op": "add", "key": key, "kind": kind, "title": title, "start": start.isoformat(),
                      "end": end.isoformat()}, res)
    elif sub == "get":
        if len(a) != 1:
            usage_exit(o, "pakai: deskctl cal get <key>")
        core.cal_cmd({"op": "get", "key": a[0]}, res)
    else:
        o.print(USAGE.rstrip("\n"))
        raise Exit(2)
    del datetime
    o.result(res)


def _timer(o, a):
    import re
    first = a[0] if a else ""
    if first in ("reset", "pause"):
        if len(a) > 1 and a[1] and not a[1].isdigit():
            usage_exit(o, "pakai: deskctl timer reset [menit]")
        mins = a[1] if len(a) > 1 else ""
        core.timer_command(first, mins, "")
        o.print("timer: %s%s" % (first, (" ke %s menit" % mins) if mins else ""))
    elif not first or not re.fullmatch(r"[0-9.]+", first):
        usage_exit(o, "pakai: deskctl timer <menit> [\"<label>\"] | reset | pause")
    else:
        label = a[1] if len(a) > 1 else ""
        try:
            core.timer_command("start", first, label)
        except core.DeskError:
            usage_exit(o, "pakai: deskctl timer <menit> [\"<label>\"] | reset | pause")
        o.print("timer: %s menit%s" % (first, (", label \"%s\"" % label) if label else ""))


def _hook(o, cmd, args):
    # Called by Claude Code hooks; JSON event on stdin. Never prints to stdout (UserPromptSubmit stdout goes into
    # Claude's context) and always exits 0 so the session is never disturbed.
    clear = False
    for a in args:
        if a == "--clear":
            clear = True
        elif a == "--from-hook":
            pass
        else:
            o.eprint("pakai: deskctl hook [--clear]  (JSON hook Claude Code di stdin)")
            raise Exit(0)
    if cmd == "ask" and "--from-hook" not in args:
        o.eprint("pakai: deskctl ask --from-hook")
        raise Exit(0)
    # Fast path for PostToolUse & co.: nothing to close and no pane to record as the active PM session.
    if clear and not os.path.exists(core.hook_event_path()) and not core.origin_from_env():
        try:
            sys.stdin.read()
        except Exception:
            pass
        raise Exit(0)
    try:
        b = getattr(sys.stdin, "buffer", None)
        raw = b.read().decode("utf-8", "replace") if b is not None else sys.stdin.read()
    except Exception:
        raw = ""
    try:
        core.hook(raw, clear)
    except Exception:
        pass
    raise Exit(0)


def _sessions(o, args):
    c = core.load_config()
    if args == ["prune"]:
        before = len(core.sessions_read())
        left = core.sessions_prune(c)
        o.print("%d sesi dibuang, %d tersisa" % (before - len(left), len(left)))
        return
    if args not in ([], ["--json"]):
        usage_exit(o, "pakai: deskctl sessions [--json] | prune")
    ss = core.sessions_read()
    r = core.route(c, alive=lambda b, p: None)          # no herdr calls: what the widget would pick
    if args == ["--json"]:
        o.print(json.dumps({"follow": core.eff(c)["follow"], "sessions": ss, "route": r}, ensure_ascii=False, indent=2))
        return
    if not ss:
        o.print("belum ada sesi PM tercatat (hook UserPromptSubmit/Notification atau deskctl notify dari pane herdr/tmux)")
    for i, s in enumerate(ss):
        o.print("%s %-10s %-8s %-18s %s %s" % ("*" if i == 0 else " ", s["pane"], s["backend"], core.session_label(s)[:18],
                                             s.get("at") or "-", s.get("event") or ""))
    o.print("kirim ke: %s %s (%s)" % (r["backend"], r["target"] or "(kosong)", {
        "active": "sesi aktif", "fixed": "terminal.follow fixed", "config": "terminal.target"}.get(r["source"], r["source"])))


def _agents(o, args):
    from . import agents
    sub = args[0] if args and not args[0].startswith("--") else ""
    rest = args[1:] if sub else list(args)
    if sub in ("dismiss", "open"):
        if len(rest) != 1:
            usage_exit(o, "pakai: deskctl agents %s <id|pane>" % sub)
        if sub == "dismiss":
            a = agents.dismiss(rest[0])
            o.print("diabaikan: %s %s (%s)" % (a["kind"], a.get("agent") or a["pane"], a["pane"]))
            return
        a, err, line = agents.open_pane(rest[0])
        if err:
            raise core.DeskError("%s; buka manual: %s" % (err, line or "herdr agent focus " + a["pane"]))
        o.print("dibuka: %s (%s)" % (a.get("agent") or a["pane"], line))
        return
    if sub:
        usage_exit(o, "pakai: deskctl agents [--once] [--json] | dismiss <id|pane> | open <id|pane>")
    bad = [x for x in rest if x not in ("--once", "--json", "--no-notify")]
    if bad:
        usage_exit(o, "pakai: deskctl agents [--once] [--json] [--no-notify]")
    if "--once" in rest:
        st = agents.scan_once(notify="--no-notify" not in rest)["state"]
    else:
        st = agents.read_state()
    if "--json" in rest:
        o.print(json.dumps(agents.public(st), ensure_ascii=False, indent=2))
        return
    if st.get("problem"):
        o.eprint("deskctl: %s" % st["problem"])
    alerts = st.get("alerts") or []
    if not alerts:
        o.print("tidak ada agent yang menunggu%s" % ("" if "--once" in rest else " (data tersimpan; pindai: deskctl agents --once)"))
        return
    for a in alerts:
        o.print("%s  %s" % (a["id"], agents.describe(a)))
        for line in a.get("snippet") or []:
            if line:
                o.print("              %s" % line)


def _watch_agents(o, args):
    from . import agents
    interval = None
    notify = True
    i = 0
    while i < len(args):
        if args[i] == "--interval" and i + 1 < len(args):
            try:
                interval = max(agents.MIN_INTERVAL, float(args[i + 1]))
            except ValueError:
                usage_exit(o, "deskctl: --interval harus angka (detik)")
            i += 2
        elif args[i] == "--no-notify":
            notify = False
            i += 1
        else:
            usage_exit(o, "pakai: deskctl watch-agents [--interval N] [--no-notify]")
    o.flush()
    o.out, o.err = io.StringIO(), io.StringIO()

    def say(line):
        try:
            sys.stdout.write(line + "\n")
            sys.stdout.flush()
        except (BrokenPipeError, OSError):
            raise Exit(0)
    known = {}
    last_problem = None
    say("deskctl watch-agents: memantau agent yang menunggu (Ctrl+C untuk berhenti)")
    try:
        while True:
            c = core.load_config()
            s = agents.settings(c)
            r = agents.scan_once(c, notify=notify)
            st = r["state"]
            if st.get("problem") != last_problem:
                last_problem = st.get("problem")
                if last_problem:
                    say("! %s" % last_problem)
            now = {a["key"]: a for a in st.get("alerts") or []}
            for k, a in now.items():
                if k not in known:
                    say("%s + %s  %s" % (time.strftime("%H:%M:%S"), a["id"], agents.describe(a)))
            for k, a in known.items():
                if k not in now:
                    say("%s - %s  %s selesai" % (time.strftime("%H:%M:%S"), a["id"], a.get("agent") or a["pane"]))
            known = now
            time.sleep(interval or s["interval"])
    except KeyboardInterrupt:
        raise Exit(0)


def _mobile(o, args):
    from . import mobile, qr, voice_agora, voice_call
    args, as_json = _json_flag(args)
    sub = args[0] if args else ""
    if sub == "pair" and len(args) == 1:
        r = mobile.pair_start()
        if as_json:
            o.print(json.dumps(r, ensure_ascii=False, indent=2))
            return
        if not r["serverRunning"]:
            o.eprint("deskctl: server mobile belum jalan; nyalakan dulu: deskctl serve --mobile")
        if not r["host"]:
            o.eprint("deskctl: Mac ini belum tersambung ke Wi-Fi/LAN atau Tailscale; QR tidak dibuat.")
        elif not r["url"]:
            o.eprint("deskctl: sertifikat HTTPS tidak bisa dibuat (openssl tidak ditemukan?); QR tidak dibuat.")
        else:
            for line in qr.terminal(r["url"]):
                o.print(line)
            o.print(r["url"])
        o.print("Kode   : %s %s" % (r["code"][:3], r["code"][3:]))
        o.print("Mac    : %s  (%s, port %d)" % (r["name"], ", ".join(
            r["lan"] + ([r["tailscale"] + " Tailscale"] if r["tailscale"] else [])) or "?", r["port"]))
        if r["fp"]:     # compare with the phone when it was found by Bonjour instead of the QR code
            o.print("Sidik  : %s" % " ".join(r["fp"][i:i + 4].upper() for i in range(0, 16, 4)))
        o.print("Berlaku: 5 menit, sekali pakai (sampai %s)" % r["expiresAt"][11:16])
    elif sub == "devices" and len(args) == 1:
        devs = [{k: v for k, v in d.items() if k not in ("tokenHash", "relayKey")} for d in mobile.devices()]
        if as_json:
            o.print(json.dumps(devs, ensure_ascii=False, indent=2))
            return
        if not devs:
            o.print("belum ada HP yang tersambung (pakai: deskctl mobile pair)")
        for d in devs:
            o.print("%-13s %-24s %-8s tersambung %s, terakhir aktif %s" % (
                d["id"], d.get("name") or "", d.get("platform") or "-", str(d.get("createdAt") or "")[:16],
                str(d.get("lastSeenAt") or "-")[:16]))
    elif sub == "revoke" and len(args) == 2:
        for d in mobile.revoke(args[1]):
            o.print("akses dicabut: %s (%s)" % (d.get("name") or "", d["id"]))
    elif sub == "status" and len(args) == 1:
        info, relay = mobile.server_info(), mobile.relay_status()
        n = len(mobile.devices())
        if as_json:
            o.print(json.dumps({"server": {"running": bool(info), "port": (info or {}).get("port"),
                                           "lan": (info or {}).get("lan") or [],
                                           "tailscale": (info or {}).get("tailscale") or ""},
                                "devices": n, "relay": relay}, ensure_ascii=False, indent=2))
            return
        if info:
            hosts = list(info.get("lan") or []) + [x for x in [info.get("tailscale")] if x]
            o.print("server : jalan, port %s di %s" % (info.get("port"), ", ".join(hosts) or "127.0.0.1 saja"))
        else:
            o.print("server : tidak jalan (nyalakan: deskctl serve --mobile)")
        o.print("HP     : %d tersambung" % n)
        o.print("relay  : %s%s%s" % (relay["state"], (" — " + relay["detail"]) if relay["detail"] else "",
                                     (" (App ID %s)" % relay["appId"]) if relay["configured"] else ""))
    elif sub == "voice" and len(args) == 1:
        d = voice_agora.decide()
        a, call, s = voice_call.availability(decision=d), voice_call.active(), voice_call.settings()
        if as_json:
            o.print(json.dumps(dict(d, call=dict(a, active=voice_call.status(call) if call else None, voice=s["voice"],
                                                 rate=s["rate"])), ensure_ascii=False, indent=2))
            return
        u = d["usage"]
        o.print("mode suara : %s%s" % (d["mode"], (" (%s: %s)" % (d.get("reason"), d.get("detail"))) if d.get("reason") else ""))
        if call:
            v = voice_call.status(call)
            o.print("ngobrol    : sedang berlangsung, sisa %d:%02d, bot %s%s" % (
                v["remainingSec"] // 60, v["remainingSec"] % 60, v["bot"]["state"],
                (" (%s)" % v["bot"]["detail"]) if v["bot"]["detail"] else ""))
        elif a["available"]:
            o.print("ngobrol    : siap (maks %g menit)" % a["maxMinutes"])
        else:
            o.print("ngobrol    : nonaktif (%s: %s)" % (a.get("reason"), a.get("detail")))
        o.print("suara PM   : %s%s" % (s["voice"], (", %d kata/menit" % s["rate"]) if s["rate"] else ""))
        o.print("STT        : %s dari %s menit (jatah sekali, total; pindah ke device saat sisa < %s)" % (
            u["usedMinutes"], u["freeMinutes"], u["switchAtRemaining"]))
        o.print("RTC        : %s dari %s menit bulan %s" % (
            u["rtc"]["usedMinutes"], u["rtc"]["freeMinutes"], u["rtc"]["month"]))
    else:
        usage_exit(o, "pakai: deskctl mobile pair [--json] | status [--json] | devices [--json] | revoke <id|nama>"
                      " | voice [--json]")


def run(argv, o):
    cmd = argv[0] if argv else ""
    args = argv[1:]
    if cmd in ("audit", "task", "tugas"):
        _audit(o, args, "task" if cmd == "tugas" else cmd)
    elif cmd == "notify":
        if not args or not args[0]:
            usage_exit(o, "pakai: deskctl notify \"<judul>\" \"<isi>\" [--item <id>] [--url <link>]")
        pos, opts = _parse_opts(args[1:], ("--item", "--url"), o, "notify")
        o.result(core.notify(args[0], "\n".join(pos), opts.get("--item", ""), opts.get("--url", "")))
    elif cmd == "config":
        sub = args[0] if args else "show"
        _config(o, sub, list(args[1:]))
    elif cmd == "reply":
        if not args or not args[0]:
            usage_exit(o, "pakai: deskctl reply \"<teks>\" [--item <id>]")
        pos, opts = _parse_opts(args, ("--item",), o, "reply")
        o.result(core.reply("\n".join(pos), opts.get("--item", "")))
    elif cmd in ("hook", "ask"):
        _hook(o, cmd, args)
    elif cmd == "sessions":
        _sessions(o, args)
    elif cmd == "note":
        if not args or args[0] in ("-h", "--help"):
            usage_exit(o, "pakai: deskctl note \"<teks>\"", 0 if args else 2)
        o.result(core.note_append(" ".join(args)))
    elif cmd == "links":
        _links(o, args)
    elif cmd == "kpi":
        _kpi(o, args)
    elif cmd in ("palette", "palet"):
        _palette(o, args)
    elif cmd in ("ide", "idea", "ideas"):
        _ide(o, args)
    elif cmd in ("tools", "alat"):
        _tools(o, args)
    elif cmd in ("content", "konten"):
        _content(o, args)
    elif cmd == "timer":
        _timer(o, args)
    elif cmd == "schedule":
        import re
        if not (len(args) == 3 and re.fullmatch(r"[0-9]{1,2}[:.][0-9]{2}", args[1]) and args[2].isdigit()):
            usage_exit(o, "pakai: deskctl schedule \"<judul>\" <HH:MM> <menit>")
        o.result(core.schedule_add(args[0], args[1], args[2]))
    elif cmd == "cal":
        _cal(o, args)
    elif cmd == "schedule-delete":
        if len(args) != 1:
            usage_exit(o, "pakai: deskctl schedule-delete <key>")
        res = core.Result()
        core.cal_cmd({"op": "delete", "key": args[0]}, res)
        o.result(res)
    elif cmd == "mcp":
        from . import mcp
        if args[:1] in (["help"], ["-h"], ["--help"]):
            o.print(mcp.CLI_USAGE)
        else:
            code = mcp.cli(o, args)
            if code:
                raise Exit(code)
    elif cmd == "agents":
        _agents(o, args)
    elif cmd == "watch-agents":
        _watch_agents(o, args)
    elif cmd == "mobile":
        _mobile(o, args)
    elif cmd == "serve":
        o.flush()
        o.out, o.err = io.StringIO(), io.StringIO()
        from . import server
        raise Exit(server.main(args))
    elif cmd in ("version", "--version"):
        o.print("deskctl %s" % VERSION)
    elif cmd in ("-h", "--help", "help", ""):
        o.print(USAGE.rstrip("\n"))
    else:
        o.print(USAGE.rstrip("\n"))
        raise Exit(2)


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    o = IO()
    code = 0
    try:
        core.ensure_dir()
        run(argv, o)
    except Exit as e:
        code = e.code
    except core.DeskError as e:
        o.eprint("deskctl: %s" % e.message if not e.message.startswith("pakai:") else e.message)
        code = e.code
    except KeyboardInterrupt:
        code = 130
    finally:
        o.flush()
    return code
