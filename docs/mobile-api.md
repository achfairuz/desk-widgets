# Kontrak API: DeskWidgets Mobile ↔ deskctl serve

Sumber kebenaran untuk dua sisi: `deskctl serve` (repo desk-widgets) dan app Flutter (repo ini). Kalau salah satu sisi perlu mengubah kontrak, ubah file ini dan file `docs/mobile-api.md` di desk-widgets dengan isi yang sama, lalu tulis perubahannya di laporan.

## Koneksi

- HP dan Mac ada di satu jaringan Tailscale. `deskctl serve --mobile` mendengarkan di IP Tailscale Mac (100.x) **dan** 127.0.0.1, port default 47823. Tidak pernah dibuka ke internet publik.
- Semua endpoint `/api/mobile/*` kecuali `/api/mobile/pair` memakai header `Authorization: Bearer <deviceToken>`.
- Token perangkat disimpan di Mac (`mobile-devices.json`, hanya hash), bisa dicabut (`deskctl mobile devices`, `deskctl mobile revoke <id>`).
- Pemeriksaan Host/Origin di server tetap berlaku. Host Tailscale ditambahkan ke daftar yang diizinkan.
- Semua respons JSON UTF-8. Error: `{"error": "<kode>", "message": "<teks Indonesia>"}` dengan status HTTP yang sesuai.

## Sambungkan (pairing)

- Mac: `deskctl mobile pair` (dan menu bar DeskWidgets › "Sambungkan HP") menampilkan QR + kode 6 digit, berlaku 5 menit, sekali pakai.
- Isi QR: `deskwidgets://pair?host=<ip-tailscale>&port=47823&code=<6digit>&name=<nama-mac>`
- `POST /api/mobile/pair` `{code, deviceName, platform}` → `{deviceToken, deviceId, macName, profile}`
- Salah kode 5x → kunci 5 menit.

## Data

- `GET /api/mobile/home` →
  ```json
  {"mac": {"name": "MacBook Fairuz", "connected": true},
   "profile": "developer|marketing|design",
   "pmTarget": {"pane": "w1:p34", "label": "tab widget"},
   "actions": [ {"id": "dlg-…", "kind": "pmQuestion", "source": "tab widget", "at": "ISO",
                 "title": "…", "subtitle": "…", "options": [{"id": "0", "label": "…", "description": "…"}]},
                {"id": "perm-…", "kind": "agentPermission", "agent": "stack-github", "pane": "wA:p4", "at": "ISO",
                 "title": "Jalankan gh pr merge 779?", "subtitle": "…"} ],
   "running": [ {"kind": "agent", "name": "app-prog-1", "detail": "…", "status": "working|blocked|done|idle", "minutes": 12},
                {"kind": "timer", "label": "Timer fokus", "detail": "Audit #46", "remainingSec": 1122, "running": true},
                {"kind": "schedule", "title": "Review #30 PPN", "start": "ISO"} ],
   "tasksSummary": {"dikerjakan": 4, "review": 3, "hold": 1, "selesai": 22},
   "tools": [ {"id": "figma", "label": "Figma"} ],
   "palette": ["#F5B544"],
   "kpi": [], "channels": [], "links": [] }
  ```
  `tools/palette/kpi/channels/links` mengikuti profil aktif (sama seperti widget Mac).
- `GET /api/mobile/tasks?status=&q=` → `{"items": [{"id", "num", "title", "area", "status", "pr", "updatedAt"}], "counts": {...}}`
- `POST /api/mobile/tasks/<id>/status` `{status}` → task terbaru. Ditulis ke file yang sama dengan widget (audit.json / tasks-<profil>.json).
- `GET /api/mobile/pm/messages?after=<id>` → `{"items": [{"id", "from": "me|pm", "text", "at", "via": "voice|text|quick", "state": "sent|received|working|replied"}], "pmWorking": bool}`
- `POST /api/mobile/pm/send` `{text, via, target?}` → `{"id", "state": "sent"}`. Diteruskan seperti widget Prompt (ke pane PM sesuai aturan routing yang sudah ada, `target` opsional = pane id).
- `POST /api/mobile/actions/<id>/answer` `{optionId? , text?}` → untuk pmQuestion = sama seperti `/api/dialog/answer`; untuk agentPermission `{decision: "allow|deny"}`, dikirim ke pane agen sebagai tombol yang setara dengan pilihan di prompt izin Claude Code. Hanya untuk prompt izin yang memang sedang terdeteksi di pane itu (cek ulang sebelum mengirim tombol).
- `GET /api/mobile/agents` → `{"items": [{"name", "workspace", "pane", "status", "detail", "minutes"}]}`
- `GET /api/mobile/agents/<name>/screen?lines=40` → `{"text"}` (baca saja)
- `POST /api/mobile/profile` `{profile}` → sama seperti ganti profil di Mac.
- `POST /api/mobile/tools/<id>/open` → buka alat di Mac (Figma/FigCraft/Photoshop/link).
- `POST /api/mobile/timer` `{action: "start|pause|resume|stop", minutes?, label?}`
- `GET /api/mobile/events` (SSE, token boleh lewat `?token=`) → event `home` (ada perubahan, ambil ulang home), `pm` (pesan baru / status berubah), `action` (aksi baru → app memunculkan notifikasi lokal), `ping`.

## Suara

- `GET /api/mobile/voice/config` → `{"mode": "agora|device", "agoraAvailable": bool, "reason"?: "quota|notConfigured|error", "usage": {"usedMinutes", "freeMinutes": 300, "switchAtRemaining": 30, "resetAt"}}`
- `POST /api/mobile/voice/session` → kalau mode agora: `{"appId", "channel", "token", "uid", "expiresAt", …data lain yang dibutuhkan transkripsi}`; kalau tidak: `{"mode": "device", "reason"}`
- `POST /api/mobile/voice/session/<id>/end` `{seconds}` → catat pemakaian.
- Kredensial Agora hanya di Mac: `deskctl config set agora.appId …` dan rahasia (`appCertificate`, `customerId`, `customerSecret`) di file `agora-secrets.json` (izin 600), tidak pernah dikirim ke HP kecuali token RTC sementara.
- Pindah ke mode device otomatis kalau: belum dikonfigurasi, sisa kuota < `switchAtRemaining`, atau Agora menolak (error dari REST/token). App juga pindah ke mode device sendiri kalau sesi Agora gagal tersambung dalam 8 detik.
- Mode device: STT/TTS bawaan HP (speech_to_text, flutter_tts), bahasa id-ID. Balasan PM yang dibacakan = teks pesan PM (dipotong ±400 karakter, tabel markdown dibuang).

## Catatan implementasi sisi Mac (tambahan 2026-12-06, desk-widgets `feat/mobile-api`)

Bagian ini hanya memperjelas dan menambah field; bentuk di atas tidak berubah. App boleh mengabaikan field yang tidak dikenalnya.

- **Error.** Kode yang dipakai: `unauthorized` (401), `forbidden` (403, Host/Origin ditolak), `not_found` (404), `bad_request` (400), `conflict` (409), `mobile_disabled` (404, server jalan tanpa `--mobile`), `send_failed` (502, teks/tombol gagal dikirim ke terminal), `internal` (500), ditambah kode khusus di bawah.
- **Alamat lain selain 127.0.0.1** (IP Tailscale) hanya melayani `/api/mobile/*` dan `/api/health`; web UI dan API-nya dijawab 403.
- **Pairing.** Kode salah → 403 `wrong_code`; kode kedaluwarsa / sudah dipakai / belum dibuat → 410 `expired`; terkunci → 429 `locked`. `platform` disimpan huruf kecil.
- **Home.** `tools[]` = `{id, label, status: "installed|web|missing"}`; di profil design ditambah tautan Figma tersimpan sebagai `{id: "figma-<n>", label, status: "web"}`. `links[]` = `{id: "link-<n>", label, url}` (id ini bisa dipakai di `/tools/<id>/open`). `kpi[]` = `{id, label, current, target, unit}`. `channels[]` = rencana konten 7 hari ke depan `{id, date, title, channel, status}` (profil marketing). `running[]` jenis `agent` membawa `pane`; hanya agen yang tidak `idle` yang masuk.
- **Tasks.** Datanya daftar profil aktif: `audit.json` (developer), `tasks-marketing.json`, `tasks-design.json`. Item ditambah `priority`. `counts` berisi jumlah per status (`belum`, `berjalan`, `menunggu-pr`, `review`, `revisi`, `hold`, `selesai`, `dibatalkan`) dan ringkasan `dikerjakan` (= berjalan + revisi; `review` di ringkasan home = review + menunggu-pr). `?status=` menerima satu status atau `dikerjakan`. Ubah status: profil developer menerima `belum | berjalan | menunggu-pr | review | hold | selesai` (sama dengan `deskctl audit …`: timer dan jadwal ikut); profil marketing/design menerima `belum | berjalan | selesai`. Status lain → 400 `bad_status`.
- **Pesan tentang tugas.** `POST /pm/send` menerima `item` (id tugas di daftar profil aktif, mis. `"12"`): pesan masuk ke tab PM pemilik tugas itu selama tab-nya masih berisi sesi Claude (mengalahkan `target`), dengan awalan `[Widget Audit #12]`; kalau tab pemiliknya sudah tidak ada, aturan biasa dipakai dan `note` menjelaskan. App mengirim `item` untuk chat/suara yang dibuka dari sebuah tugas, dan saat membalas pesan PM yang punya `item`. `POST /actions/<id>/answer` juga menerima `item` untuk jawaban teks; tombol (allow/cancel) selalu ke pane yang menampilkan prompt.
- **PM.** Item pesan ditambah `pane` dan `item` (`""` kalau tidak terkait tugas). `state` pesan `me`: `sent` (sudah diketik ke pane PM) → `received` (sesi PM mencatat prompt-nya) → `working` (agen PM sedang bekerja) → `replied` (ada kabar/balasan PM sesudahnya). Pesan `pm` selalu `received`. `POST /pm/send` mengembalikan juga `pane` dan `label`; `target` yang bukan sesi PM tercatat → 400 `unknown_target`.
- **Aksi.** Sejak aturan popup di main, `pmQuestion` hanya muncul untuk permintaan izin sesi PM (notifikasi idle dll. tidak jadi aksi), jadi praktis `canReply` selalu `false`. `pmQuestion`: `options[].id` = `allow` (hanya untuk izin) dan `cancel`; `canReply: true` berarti boleh dijawab dengan `{text}`. `agentPermission`: `options[].id` = `allow | deny`, jawab dengan `{decision}` (atau `{optionId}`). Jawaban → `{ok, id, sent, pane}`. Aksi sudah tidak ada → 409 `gone`. Prompt izin tidak sedang tampil di pane (dicek ulang saat itu juga), layar tidak bisa dibaca, atau pilihan "Yes" tidak sedang disorot → 409 `not_detected` dan tidak ada tombol yang dikirim.
- **Agen.** `name` = nama agen herdr, kalau tidak bernama = label tab. `/agents/<name>/screen` juga menerima id pane; jawabannya `{name, pane, status, text}`, `lines` 1–200.
- **Timer.** Jawaban: `{state: "idle|running|paused|finished", running, remainingSec, totalSec, label}`. `stop` = reset.
- **Alat.** Jawaban: `{ok, id, label}`; belum terpasang dan tidak punya versi web → 404 `not_installed`.
- **Events.** Baris pertama `event: hello`. `home` membawa `{"topics": [...]}`, `pm` membawa `{}`, `action` membawa `{id, kind, title, agent?}`, `ping` tiap 15 detik.
- **Suara, mode agora.** `voice/config` dan `voice/session` (mode device) ditambah `detail` (teks penjelas). `POST /voice/session` mode agora → `{"mode": "agora", "sessionId", "appId", "channel", "token", "uid", "expiresAt", "stt": {"botUid", "language": "id-ID", "protocol": "protobuf|json", "agentId"}}`. Token berlaku 10 menit (join + publish audio + data stream). App: gabung ke `channel` sebagai host dengan `uid` + `token`, publish mikrofon, lalu baca hasil transkripsi dari pesan data stream yang dikirim `stt.botUid` (Agora Real-Time STT). Protokol `protobuf` (default) memakai `SttMessage.proto` Agora: `message Text { int64 uid = 4; int64 time = 6; repeated Word words = 10; int32 duration_ms = 12; string data_type = 13; repeated Translation trans = 14; string culture = 15; int64 text_ts = 16; int64 sentence_id = 19; }` dan `message Word { string text = 1; bool is_final = 4; }`; satu pesan bisa berisi beberapa potongan. Teks final dikirim ke Mac lewat `POST /pm/send` dengan `via: "voice"`. Sesudahnya panggil `POST /voice/session/<sessionId>/end` `{seconds}` → `{ok, seconds, sttStopped, usage}`; sesi yang tidak ditutup dihitung 10 menit.
- **Kuota.** `usage.freeMinutes` dan `switchAtRemaining` diambil dari config Mac (`agora.freeMinutes`, `agora.switchAtRemaining`), jadi app harus memakai nilai dari server, bukan angka tetap. Default: `freeMinutes` 300 dan `switchAtRemaining` 30, karena gratisnya Agora Real-Time STT hanya 300 menit. Setelah Agora menolak, server tetap di mode device selama 10 menit (`reason: "error"`).
