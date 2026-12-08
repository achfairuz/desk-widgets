# Kontrak API: DeskWidgets Mobile ↔ deskctl serve

Sumber kebenaran untuk dua sisi: `deskctl serve` (repo desk-widgets) dan app Flutter (repo ini). Kalau salah satu sisi perlu mengubah kontrak, ubah file ini dan file `docs/mobile-api.md` di desk-widgets dengan isi yang sama, lalu tulis perubahannya di laporan.

## Koneksi

HP tidak perlu memasang apa pun selain app. Mac tidak pernah dibuka ke internet publik (tanpa port forwarding atau tunnel publik).

Urutan yang dicoba app:

1. **Wi-Fi yang sama (LAN).** Alamat dari Bonjour `_deskwidgets._tcp` (yang `fp`-nya sama), lalu alamat `lan` yang tersimpan.
2. **Tailscale**, hanya kalau pengguna memang memakainya (alamat `ts` / `addresses.tailscale`).
3. **Relay Agora** untuk di luar jaringan (lihat bagian "Relay"), kalau `relay.enabled`. Kalau semua gagal, app menampilkan "Mac tidak terjangkau".

Server:

- `deskctl serve --mobile` mendengarkan HTTP di `127.0.0.1` (web UI) dan **HTTPS** di IP LAN Mac (Wi-Fi/Ethernet, alamat privat 10/8, 172.16/12, 192.168/16) serta IP Tailscale bila ada; port sama, default 47823. `--no-lan` mematikan LAN, `--host <ip>` hanya satu alamat. Alamat publik dan `0.0.0.0` ditolak; klien beralamat publik diputus. Ganti Wi-Fi: listener menyesuaikan dalam ±20 detik.
- Alamat jaringan hanya melayani `/api/mobile/*` dan `/api/health`. Tidak ada HTTP polos di alamat jaringan.
- Header `Host` harus `<ip-listener>:<port>` atau `<LocalHostName>.local:<port>`; selain itu 403.
- Semua endpoint `/api/mobile/*` kecuali `/api/mobile/pair` memakai header `Authorization: Bearer <deviceToken>`.
- Token perangkat disimpan di Mac (`mobile-devices.json`, hanya hash), bisa dicabut (`deskctl mobile devices`, `deskctl mobile revoke <id>`).
- Badan permintaan dari jaringan maksimal 1 MB; koneksi diam diputus setelah 60 detik.
- Semua respons JSON UTF-8. Error: `{"error": "<kode>", "message": "<teks Indonesia>"}` dengan status HTTP yang sesuai.

### Sertifikat dan pinning (wajib)

- Sertifikat self-signed EC P-256, dibuat sekali dengan `openssl` bawaan macOS (tanpa dependensi pip): `mobile-tls.crt` dan `mobile-tls.key` (izin 600) di folder data. Berlaku 10 tahun.
- `fp` = SHA-256 dari isi **DER** sertifikat, 64 digit heksadesimal huruf kecil.
- App **hanya** menerima sertifikat yang SHA-256-nya sama dengan `fp` tersimpan (Dart: `HttpClient.badCertificateCallback`, bandingkan `sha256(cert.der)`). Nama host dan masa berlaku tidak dipakai sebagai dasar percaya. Sidik jari beda → tolak, jangan kirim token, minta sambungkan ulang. Berlaku juga untuk `/events` (SSE).
- Sertifikat dihapus atau rusak → Mac membuat yang baru; semua HP harus disambungkan ulang.

### Penemuan otomatis (Bonjour)

- Layanan `_deskwidgets._tcp` (domain `local`), nama instance = nama Mac, TXT: `txtvers=1`, `name=<nama Mac>`, `fp=<sidik jari>`. Diumumkan dengan `dns-sd` selama server jalan dan ada alamat LAN (hanya macOS).
- Bonjour hanya untuk menemukan alamat. TXT bisa dipalsukan orang lain di Wi-Fi yang sama, jadi untuk HP yang sudah tersambung, pakai `fp` yang tersimpan, bukan yang diumumkan.

### Izin yang muncul

- **macOS, Local Network:** tidak muncul kalau `deskctl serve --mobile` dijalankan dari Terminal (command-line tool dan proses anaknya dikecualikan, Apple TN3179). Kalau kelak dijalankan oleh app atau LaunchAgent, pendaftaran Bonjour butuh izin itu.
- **macOS, Firewall:** kalau Firewall menyala, macOS bisa bertanya apakah "Python" boleh menerima koneksi masuk; pilih **Allow** (atau tambahkan di System Settings › Network › Firewall). Kalau ditolak, HP tidak bisa menyambung.
- **iOS (app):** `Info.plist` perlu `NSLocalNetworkUsageDescription` dan `NSBonjourServices` = `_deskwidgets._tcp`; pengguna akan ditanya sekali.
- **Wi-Fi tamu / kantor** dengan isolasi antar-perangkat: HP tidak akan menemukan Mac walau satu jaringan.

## Sambungkan (pairing)

- Mac: `deskctl mobile pair` (dan menu bar DeskWidgets › "Sambungkan HP") menampilkan QR + kode 6 digit, berlaku 5 menit, sekali pakai.
- Isi QR: `deskwidgets://pair?host=<ip>&port=47823&code=<6digit>&name=<nama-mac>&lan=<ip>[,<ip>]&ts=<ip-tailscale>&fp=<64 hex>`
  - `host` = alamat pertama yang dicoba (LAN kalau ada, kalau tidak Tailscale). `lan` dan `ts` hanya ada kalau alamatnya ada. `name` bisa dipotong supaya muat di QR.
  - Tidak ada QR kalau Mac tidak tersambung ke jaringan apa pun.
- `POST /api/mobile/pair` (HTTPS) `{code, deviceName, platform}` → `{deviceToken, deviceId, macName, profile, port, fp, addresses: {lan: [ip], tailscale: ip|""}, relay: {enabled, appId, key, userId, macUserId}}`
- **Tanpa pindai QR** (ketik kode): app menemukan Mac lewat Bonjour, lalu **wajib** menampilkan 16 digit pertama `fp` (`ABCD 1234 …`) untuk dicocokkan dengan baris "Sidik jari" di Mac sebelum mengirim kode. Tanpa langkah ini orang di Wi-Fi yang sama bisa menyamar jadi Mac.
- Salah kode 5x → kunci 5 menit.

## Relay (di luar Wi-Fi)

HP dan Mac sama-sama menyambung keluar ke **Agora Signaling (RTM 2.x)**; tidak ada port yang dibuka. Setiap pesan dienkripsi ujung-ke-ujung dengan kunci milik HP itu; Agora hanya melihat id pengguna, ukuran, dan waktu.

Syarat di Mac: `deskctl config set relay.appId <App ID>` (proyek Agora khusus relay, **tanpa App Certificate**, bukan proyek suara), app DeskWidgets jalan dan dibangun dengan SDK (`./fetch-agora-sdk.sh`, `./build.sh`), dan `deskctl serve --mobile` jalan. Status: `deskctl mobile status`.

### Data untuk HP

`relay` di jawaban pair, atau `GET /api/mobile/relay` (hanya lewat LAN/Tailscale):

```json
{"enabled": true, "appId": "<32 hex>", "key": "<base64, 32 byte>", "userId": "phone-<deviceId>", "macUserId": "mac-<12 hex>"}
```

App memanggil `GET /api/mobile/relay` setiap kali tersambung langsung (relay bisa baru dinyalakan setelah pairing) dan menyimpan `key` di penyimpanan aman (Keychain/Keystore). `enabled: false` → jangan pakai relay.

### Signaling

- `userId` login = `userId` dari data di atas; token login = `appId` (proyek tanpa certificate).
- Kirim: `publish(channelName: macUserId, message: <string amplop>, channelType: user)`. Terima: pesan user channel dari `macUserId`; tidak perlu subscribe channel apa pun. Jangan aktifkan presence, history, atau storage.
- Putuskan koneksi saat sudah tersambung langsung atau app di latar belakang (hemat kuota koneksi).

### Amplop (satu pesan = satu string JSON, ≤ 32 KB)

```json
{"v": 1, "d": "<deviceId>", "i": "<msgId>", "p": 0, "n": 1, "iv": "<base64>", "c": "<base64>"}
```

- `d` = `deviceId`; `i` = id pesan, 16–32 digit hex huruf kecil, acak 16 byte (32 hex) dan **tidak pernah dipakai ulang**.
- `p` = nomor potongan mulai 0, `n` = jumlah potongan.
- `iv` = nonce 12 byte, **acak baru untuk setiap potongan**.
- `c` = base64 dari `ciphertext || tag` (tag 16 byte).
- Algoritma: **AES-256-GCM** dengan `key`.
- AAD (UTF-8): `dwr1|<arah>|<d>|<i>|<p>|<n>`, `<arah>` = `up` (HP → Mac) atau `down` (Mac → HP).

Vektor uji (`key` = byte `00 01 … 1f`, `iv` = byte `00 … 0b`, AAD `dwr1|up|0123456789ab|00112233445566778899aabbccddeeff|0|1`, teks asli `{"t":"req"}`):
`c` = `PCCiOf/HsH78Y+qJDb0CDYfLLeoHsMpCRqYu`

### Potongan

Teks asli (UTF-8) dipotong per **20.000 byte**; tiap potongan dienkripsi sendiri dengan `i` dan `n` yang sama. Penerima menyusun menurut `p` (urutan datang bebas), baru membaca JSON-nya. Permintaan maksimal 8 potongan, balasan maksimal 16 (≈ 320 KB; lebih → status 413). Potongan yang tidak lengkap dibuang setelah 60 detik.

### Isi (teks asli)

Permintaan (HP → Mac):

```json
{"t": "req", "ts": 1796713200000, "method": "GET", "path": "/api/mobile/home", "token": "<deviceToken>", "body": null}
```

- `ts` = waktu HP dalam milidetik epoch. Selisih > 120 detik → balasan 409 `stale` dengan `serverTime` (ms); pakai itu untuk mengoreksi lalu kirim ulang dengan `i` baru.
- `method` = `GET` atau `POST`. `body` = objek JSON atau `null`. `path` boleh membawa query (`?status=review`); segmen yang berisi spasi dsb. di-percent-encode.
- Hanya `/api/mobile/*`, **kecuali** `pair`, `relay`, dan `events` → selain itu 403 `relay_forbidden`.

Balasan (Mac → HP), `i` sama dengan permintaannya:

```json
{"t": "res", "ts": 1796713200450, "status": 200, "body": { … sama seperti HTTP … }}
```

Pemberitahuan (Mac → HP), `i` baru:

```json
{"t": "event", "ts": …, "event": "action", "data": {"id": "perm-…", "kind": "agentPermission", "title": "…"}}
```

Tidak ada SSE lewat relay: setelah `event`, atau saat layar dibuka, app mengambil data sendiri. Pemberitahuan tidak diantre; HP yang sedang tidak tersambung melewatkannya.

### Aturan

- HP: terima `res` hanya untuk `i` yang sedang ditunggu (sekali); `event` ditolak kalau `i` sudah pernah dilihat atau `ts` lebih tua dari 120 detik. Pesan yang gagal didekripsi dibuang.
- Mac **tidak membalas** pesan yang gagal didekripsi, dari pengirim yang tidak cocok dengan `d`, dari HP yang dicabut, atau ulangan `i`. Karena itu app memakai batas tunggu (15 detik).
- Jangan mengulang `POST` otomatis setelah batas tunggu (mis. `pm/send` bisa terkirim dua kali); tampilkan "belum ada balasan".
- Batas 60 permintaan per menit per HP (429 `rate_limited`, lalu diam).
- Relay menambah kode: 409 `stale`, 413 `too_large`, 429 `rate_limited`, 403 `relay_forbidden`, 503 `server_down` (`serve --mobile` mati).
- Hemat kuota: Agora menghitung per 1 KB dan per penerima; jangan polling berkala lewat relay.

## Data

- `GET /api/mobile/home` →
  ```json
  {"mac": {"name": "MacBook Fairuz", "connected": true},
   "connection": {"port": 47823, "fp": "<64 hex>", "addresses": {"lan": ["192.168.1.27"], "tailscale": ""}},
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
  App menyimpan ulang `connection.addresses` setiap kali, supaya IP LAN yang berubah ikut terbarui.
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
- **Alamat lain selain 127.0.0.1** (LAN, Tailscale) hanya melayani `/api/mobile/*` dan `/api/health`; web UI dan API-nya dijawab 403.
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
