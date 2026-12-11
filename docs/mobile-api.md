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
   "actions": [ {"id": "dlg-…", "kind": "pmQuestion", "source": "tab widget", "pane": "w1:p34", "at": "ISO",
                 "title": "…", "subtitle": "…", "options": [{"id": "0", "label": "…", "description": "…"}]},
                {"id": "perm-…", "kind": "agentPermission", "agent": "stack-github", "pane": "wA:p4", "at": "ISO",
                 "title": "Jalankan gh pr merge 779?", "subtitle": "…"} ],
   "running": [ {"kind": "agent", "name": "app-prog-1", "detail": "…", "status": "working|blocked|done|idle", "minutes": 12},
                {"kind": "timer", "label": "Timer fokus", "detail": "Audit #46", "remainingSec": 1122, "running": true},
                {"kind": "schedule", "title": "Review #30 PPN", "start": "ISO"} ],
   "tasksSummary": {"dikerjakan": 4, "review": 3, "hold": 1, "selesai": 22},
   "tools": [ {"id": "figma", "label": "Figma"} ],
   "palette": ["#F5B544"],
   "kpi": [], "channels": [], "links": [], "ideas": [] }
  ```
  App menyimpan ulang `connection.addresses` setiap kali, supaya IP LAN yang berubah ikut terbarui.
  `tools/palette/kpi/channels/links` mengikuti profil aktif (sama seperti widget Mac).
- `GET /api/mobile/tasks?status=&q=` → `{"items": [{"id", "num", "title", "area", "status", "pr", "updatedAt"}], "counts": {...}}`
- `POST /api/mobile/tasks/<id>/status` `{status}` → task terbaru. Ditulis ke file yang sama dengan widget (audit.json / tasks-<profil>.json).
- `GET /api/mobile/pm/sessions` → daftar sesi PM, terbaru dulu:
  ```json
  {"items": [
    {"pane": "w1:p34", "label": "tab widget", "tab": "tab widget", "workspace": "pm",
     "status": "working", "active": true, "lastAt": "2026-12-08T23:05:00+07:00",
     "title": "Widget draggable dan tema profesi", "since": "2026-12-08T23:01:12+07:00"},
    {"pane": "w1:p40", "label": "bug", "tab": "bug", "workspace": "pm",
     "status": "idle", "active": false, "lastAt": "2026-12-08T21:40:00+07:00",
     "title": "Pencarian hotel terdekat wisata", "since": null}
  ]}
  ```
  Sumbernya `pm-sessions.json` dengan aturan sesi PM yang sama dengan widget (pane agen programmer/github tidak masuk). `label` = nama tab, atau id pane kalau tab tidak bernama (`tab` = `""`). `workspace` = `""` kalau tidak diketahui (tmux). `status` = `working | blocked | idle` dari agen di pane itu (`done`, tanpa agen, atau tidak bisa diperiksa = `idle`). `active: true` = tujuan `pm/send` tanpa `target` sekarang (paling banyak satu; tidak ada kalau tujuannya `terminal.target` di luar daftar). `lastAt` = terakhir sesi itu tercatat aktif (prompt, notifikasi, atau `notify`), bukan waktu pesan terakhir. `title` = judul pekerjaan sesi, dari judul terminal pane herdr (ikon status seperti `✳`/`◐`/spinner di depan dibuang, maks 80 karakter, dipotong dengan `…`); `""` kalau tidak ada, pane tanpa agen, tmux, atau judulnya hanya nama agen/`claude`. `since` = waktu ISO sejak status `working`/`blocked` yang sekarang dimulai, `null` kalau `idle`. Waktunya = saat server pertama kali melihat status itu (dicatat di memori proses setiap daftar agen dibaca, paling lama ±3 detik sekali), jadi setelah server dijalankan ulang atau kalau tidak ada yang bertanya, `since` bisa lebih lambat dari mulainya yang sebenarnya. Field lama tidak berubah. Pane herdr yang sudah ditutup tidak ditampilkan. Ambil ulang saat ada event `pm` / `home`; pergantian `working` ↔ `idle` sendiri tidak mengirim event.
- `GET /api/mobile/pm/messages?after=<id>&pane=<id pane>` → `{"items": [{"id", "from": "me|pm", "text", "at", "via": "voice|text|quick", "state": "sent|received|working|replied", "pane", "item"}], "pmWorking": bool}`. `pane` opsional: hanya pesan sesi itu (pesan tanpa `pane` ikut sesi yang `active`), dan `pmWorking` jadi status pane itu. Id pane harus di-URL-encode (tmux `%5` → `pane=%255`).
- `POST /api/mobile/pm/send` `{text, via, target?}` → `{"id", "state": "sent"}`. Diteruskan seperti widget Prompt (ke pane PM sesuai aturan routing yang sudah ada, `target` opsional = pane id).
- `POST /api/mobile/actions/<id>/answer` `{optionId? , text?}` → untuk pmQuestion = sama seperti `/api/dialog/answer`; untuk agentPermission `{decision: "allow|deny"}`, dikirim ke pane agen sebagai tombol yang setara dengan pilihan di prompt izin Claude Code. Hanya untuk prompt izin yang memang sedang terdeteksi di pane itu (cek ulang sebelum mengirim tombol).
- `GET /api/mobile/agents` → `{"items": [{"name", "workspace", "pane", "status", "detail", "minutes"}]}`
- `GET /api/mobile/agents/<name>/screen?lines=40` → `{"text"}` (baca saja)
- `POST /api/mobile/profile` `{profile}` → sama seperti ganti profil di Mac.
- `POST /api/mobile/tools/<id>/open` → buka alat di Mac (Figma/FigCraft/Photoshop/link).
- `POST /api/mobile/timer` `{action: "start|pause|resume|stop", minutes?, label?}`
- `GET /api/mobile/events` (SSE, token boleh lewat `?token=`) → event `home` (ada perubahan, ambil ulang home), `pm` (pesan baru / status berubah), `action` (aksi baru → app memunculkan notifikasi lokal), `ping`.

## Suara

- `GET /api/mobile/voice/config` → `{"mode": "agora|device", "agoraAvailable": bool, "reason"?: "quota|notConfigured|error", "usage": {"usedMinutes", "freeMinutes": 300, "switchAtRemaining": 30, "scope": "total", "resetAt": null, "rtc": {"month", "usedMinutes", "freeMinutes": 10000}}, "call": {…lihat "Ngobrol"}}`
- `POST /api/mobile/voice/session` → kalau mode agora: `{"appId", "channel", "token", "uid", "expiresAt", …data lain yang dibutuhkan transkripsi}`; kalau tidak: `{"mode": "device", "reason"}`
- `POST /api/mobile/voice/session/<id>/end` `{seconds}` → catat pemakaian.
- Kredensial Agora hanya di Mac: `deskctl config set agora.appId …` dan rahasia (`appCertificate`, `customerId`, `customerSecret`) di file `agora-secrets.json` (izin 600), tidak pernah dikirim ke HP kecuali token RTC sementara.
- Pindah ke mode device otomatis kalau: belum dikonfigurasi, sisa kuota < `switchAtRemaining`, atau Agora menolak (error dari REST/token). App juga pindah ke mode device sendiri kalau sesi Agora gagal tersambung dalam 8 detik.
- Mode device: STT/TTS bawaan HP (speech_to_text, flutter_tts), bahasa id-ID. Balasan PM yang dibacakan = teks pesan PM (dipotong ±400 karakter, tabel markdown dibuang).
- `/voice/session` di atas = tekan-untuk-bicara (HP hanya mengirim suara). Untuk percakapan dua arah lihat "Ngobrol".

## Ngobrol (panggilan suara dua arah)

HP dan Mac masuk ke channel **Agora RTC** yang sama. HP publish mikrofon → Agora Real-Time STT → app mengirim kalimat final ke `/pm/send` → PM menjawab dengan `deskctl reply` → Mac mengucapkan jawaban itu (`say`, suara `Damayanti`) dan publish audionya ke channel → HP memutarnya. Mac hanya membuat koneksi keluar. Agora Conversational AI tidak dipakai.

Syarat di Mac: kredensial Agora (sama dengan bagian "Suara"), app DeskWidgets jalan dan dibangun dengan SDK RTC (`./fetch-agora-sdk.sh`, `./build.sh`), dan `deskctl serve --mobile` jalan.

Semua endpoint memakai `Authorization: Bearer <deviceToken>` dan juga bisa lewat relay.

### Ketersediaan

`GET /api/mobile/voice/config` ditambah field `call`:

```json
{"mode": "agora", "agoraAvailable": true,
 "usage": {"usedMinutes": 12.5, "freeMinutes": 300, "switchAtRemaining": 30, "scope": "total", "resetAt": null,
           "rtc": {"month": "2026-12", "usedMinutes": 25.0, "freeMinutes": 10000}},
 "call": {"available": true, "maxMinutes": 15}}
```

Tidak tersedia: `"call": {"available": false, "reason": "appNotRunning|noSDK|notConfigured|quota|error", "detail": "…", "maxMinutes": 15}`. Tampilkan tombol "Ngobrol" nonaktif dengan `detail`-nya.

### Mulai

`POST /api/mobile/voice/call` (tanpa badan) → 200:

```json
{"mode": "agora", "callId": "9f2c4a1b7d3e5f60", "appId": "<32 hex>", "channel": "dwc-9f2c4a1b7d3e5f60",
 "token": "007…", "uid": 1234567, "expiresAt": "2026-12-08T15:45:00Z", "maxSeconds": 900,
 "heartbeatSec": 15, "heartbeatTimeoutSec": 60,
 "stt": {"botUid": 412, "language": "id-ID", "protocol": "protobuf", "agentId": "…"},
 "voiceBot": {"uid": 90}}
```

Tidak bisa: 200 `{"mode": "device", "reason": "appNotRunning|noSDK|notConfigured|quota|error", "detail": "…"}`.

- Hanya ada **satu** panggilan; memulai yang baru menutup yang lama (`reason: "replaced"`).
- `maxSeconds` = `voice.call.maxMinutes` (default 15), dipotong ke sisa kuota STT. `token` berlaku sepanjang itu + 2 menit.

Yang dilakukan app:

1. Join `channel` dengan `uid` + `token` sebagai **host/broadcaster**, publish mikrofon, subscribe audio.
2. Uid yang ada di channel: `voiceBot.uid` (90, suara PM — satu-satunya audio yang diputar), `stt.botUid` (100–999, hanya mengirim data stream transkripsi; formatnya di "Catatan implementasi sisi Mac").
3. Bot butuh ±1–2 detik untuk masuk (`onUserJoined(90)`).
4. Kirim heartbeat tiap `heartbeatSec`.

### Giliran bicara

Kalimat final dari STT → `POST /api/mobile/pm/send`:

```json
{"text": "status PR yang kemarin gimana?", "via": "voice", "item": "12"}
```

`item` opsional (kalau panggilan dibuka dari sebuah tugas). Jawabannya seperti biasa, ditambah `"callId": "…"` kalau pesan itu dihitung sebagai giliran panggilan:

```json
{"id": "3b0e9a1c4d22", "state": "sent", "pane": "w1:p34", "label": "tab widget", "note": "", "callId": "9f2c4a1b7d3e5f60"}
```

- Hanya `via: "voice"` dari HP pemilik panggilan. PM menerimanya dengan awalan `[HP · suara]` (sesudah awalan widget, mis. `[Widget Audit #12] [HP · suara] …`); `text` di `/pm/messages` tetap tanpa awalan.
- Setiap kali `pm/send` dipanggil, satu prompt diketik ke terminal PM. **Gabungkan** potongan STT menjadi satu kalimat utuh (kirim setelah hening ±1,5 detik), jangan per potongan.
- Yang diucapkan: pesan PM **baru** sesudah giliran itu — `deskctl reply`, atau `deskctl notify` dari pane / tugas yang sama — masing-masing **satu kali**. Markdown, tabel, blok kode, URL, dan emoji dibuang; dipotong ±600 karakter dengan "Detail ada di layar." Teks lengkapnya ada di `/pm/messages` (id = `replyTo`).
- Kalau 3 detik belum ada jawaban, Mac mengucapkan "Sebentar, saya kerjakan." sekali (`kind: "filler"`; matikan: `deskctl config set voice.call.filler false`).

### `pmSpeaking`

Bot mengirim pesan **data stream RTC** (dari uid 90; app: `onStreamMessage`), JSON UTF-8, satu pesan ≤ 1 KB:

```json
{"t": "pmSpeaking", "state": "start", "id": "u-a1b2c3d4e5f6", "kind": "reply", "replyTo": "a1b2c3d4e5f6",
 "text": "Ada dua PR yang menunggu review."}
{"t": "pmSpeaking", "state": "end", "id": "u-a1b2c3d4e5f6", "kind": "reply", "replyTo": "a1b2c3d4e5f6", "interrupted": false}
```

- `kind`: `reply` atau `filler` (`replyTo` = `""`). `cut: true` = `text` dipotong supaya muat; ambil lengkapnya dari `replyTo`.
- **Gema:** pada `start`, mute mikrofon (`muteLocalAudioStream(true)`, jangan leave channel) dan tampilkan teksnya; pada `end`, tunggu ±300 ms (jitter buffer) lalu unmute. Kalau `end` tidak datang, unmute setelah 90 detik atau saat bot keluar channel (`onUserOffline(90)`).
- Di luar ucapan, bot tidak mengirim audio sama sekali; statistik "audio loss/frozen" untuk uid 90 saat itu normal, jangan dianggap gangguan.
- Cadangan untuk HP yang tersambung langsung: SSE `/api/mobile/events` mengirim `event: pmSpeaking` `{"state": "start|end", "id", "kind", "text", "replyTo", "callId"}`; lewat relay, baca `speaking` di jawaban heartbeat.

### Potong

`POST /api/mobile/voice/call/<callId>/interrupt` → Mac berhenti bicara dan membuang antrean (`pmSpeaking end` dengan `interrupted: true`). Jawabannya sama seperti heartbeat. Unmute mikrofon setelahnya.

### Heartbeat dan status

`POST /api/mobile/voice/call/<callId>/heartbeat` (atau `GET /api/mobile/voice/call/<callId>`, yang tidak memperpanjang apa pun):

```json
{"ok": true, "callId": "9f2c4a1b7d3e5f60", "state": "active", "remainingSec": 874,
 "bot": {"state": "joined", "detail": ""}, "speaking": null, "waiting": true}
```

- `bot.state`: `joining`, `joined`, `error` (alasan di `detail`), `gone` (app Mac mati). `error`/`gone` yang bertahan → tutup panggilan dan beri tahu pengguna.
- `waiting`: sudah ada giliran yang belum dijawab PM.
- `speaking`: `null` atau `{"id", "kind", "text", "replyTo", "callId"}`.
- Sudah selesai: `{"ok": true, "callId": "…", "state": "ended", "reason": "ended|timeout|limit|replaced|serverStopped", "seconds": 312.4}` → keluar channel.
- Panggilan tidak dikenal atau milik HP lain: 404 `not_found` → keluar channel.
- Tanpa heartbeat selama **60 detik** Mac menutup sendiri (`timeout`); heartbeat yang terlambat tidak menghidupkannya lagi.

### Selesai

`POST /api/mobile/voice/call/<callId>/end` → bot keluar, STT berhenti, menit dicatat. Aman diulang.

```json
{"ok": true, "callId": "9f2c4a1b7d3e5f60", "state": "ended", "reason": "ended", "seconds": 312.4,
 "usage": {"usedMinutes": 17.7, "freeMinutes": 300, "switchAtRemaining": 30, "scope": "total", "resetAt": null,
           "rtc": {"month": "2026-12", "usedMinutes": 35.4, "freeMinutes": 10000}}}
```

App memanggilnya saat pengguna menutup, saat app ke latar belakang, atau saat koneksi channel hilang; lalu leave channel. SSE juga mengirim `event: call` `{"callId", "state": "ended", "reason"}` kalau server yang menutup.

### Config Mac

| Kunci | Default | Isi |
|---|---|---|
| `voice.tts.voice` | `Damayanti` | nama suara `say -v` |
| `voice.tts.rate` | 0 (bawaan suara) | kata per menit, 80–400 |
| `voice.call.maxMinutes` | 15 | 1–60 |
| `voice.call.filler` | true | "Sebentar, saya kerjakan." |

Format audio bot: PCM 16 kHz mono 16 bit, didorong per 10 ms sebagai custom audio track (Agora yang meng-encode).

## Catatan implementasi sisi Mac (tambahan 2026-12-06, desk-widgets `feat/mobile-api`)

Bagian ini hanya memperjelas dan menambah field; bentuk di atas tidak berubah. App boleh mengabaikan field yang tidak dikenalnya.

- **Error.** Kode yang dipakai: `unauthorized` (401), `forbidden` (403, Host/Origin ditolak), `not_found` (404), `bad_request` (400), `conflict` (409), `mobile_disabled` (404, server jalan tanpa `--mobile`), `send_failed` (502, teks/tombol gagal dikirim ke terminal), `internal` (500), ditambah kode khusus di bawah.
- **Alamat lain selain 127.0.0.1** (LAN, Tailscale) hanya melayani `/api/mobile/*` dan `/api/health`; web UI dan API-nya dijawab 403.
- **Pairing.** Kode salah → 403 `wrong_code`; kode kedaluwarsa / sudah dipakai / belum dibuat → 410 `expired`; terkunci → 429 `locked`. `platform` disimpan huruf kecil.
- **Home.** `tools[]` = `{id, label, status: "installed|web|missing"}`; di profil design ditambah tautan Figma tersimpan sebagai `{id: "figma-<n>", label, status: "web"}`. `links[]` = `{id: "link-<n>", label, url}` (id ini bisa dipakai di `/tools/<id>/open`). `kpi[]` = `{id, label, current, target, unit}`. `channels[]` = rencana konten 7 hari ke depan `{id, date, title, channel, status}` (profil marketing). `ideas[]` = widget Rencana Ide (ideas.json), ide yang belum selesai/dibuang, target terdekat dulu, maks 20: `{id, title, target, targetLabel, priority, status, taskId}` (kosong kalau widget dimatikan). `running[]` jenis `agent` membawa `pane`; hanya agen yang tidak `idle` yang masuk.
- **Tasks.** Datanya daftar profil aktif: `audit.json` (developer), `tasks-marketing.json`, `tasks-design.json`. Item ditambah `priority`. `counts` berisi jumlah per status (`belum`, `berjalan`, `menunggu-pr`, `review`, `revisi`, `hold`, `selesai`, `dibatalkan`) dan ringkasan `dikerjakan` (= berjalan + revisi; `review` di ringkasan home = review + menunggu-pr). `?status=` menerima satu status atau `dikerjakan`. Ubah status: profil developer menerima `belum | berjalan | menunggu-pr | review | hold | selesai` (sama dengan `deskctl audit …`: timer dan jadwal ikut); profil marketing/design menerima `belum | berjalan | selesai`. Status lain → 400 `bad_status`.
- **Pesan tentang tugas.** `POST /pm/send` menerima `item` (id tugas di daftar profil aktif, mis. `"12"`): pesan masuk ke tab PM pemilik tugas itu selama tab-nya masih berisi sesi Claude (mengalahkan `target`), dengan awalan `[Widget Audit #12]`; kalau tab pemiliknya sudah tidak ada, aturan biasa dipakai dan `note` menjelaskan. App mengirim `item` untuk chat/suara yang dibuka dari sebuah tugas, dan saat membalas pesan PM yang punya `item`. `POST /actions/<id>/answer` juga menerima `item` untuk jawaban teks; tombol (allow/cancel) selalu ke pane yang menampilkan prompt.
- **PM.** Item pesan ditambah `pane` dan `item` (`""` kalau tidak terkait tugas). Pesan `pm` membawa `pane` sesi yang mengirim `deskctl notify` / `reply`, atau `""` kalau dikirim dari luar herdr/tmux. `state` pesan `me`: `sent` (sudah diketik ke pane PM) → `received` (sesi PM mencatat prompt-nya) → `working` (agen PM sedang bekerja) → `replied` (ada kabar/balasan PM sesudahnya). Pesan `pm` selalu `received`. `POST /pm/send` mengembalikan juga `pane` dan `label`; `target` yang bukan sesi PM tercatat → 400 `unknown_target`.
- **Aksi.** `pmQuestion` muncul untuk event `permission_prompt` sesi PM (notifikasi idle dll. tidak jadi aksi). Claude Code mengirim event itu juga untuk pertanyaan pilihan (AskUserQuestion), jadi layar pane asal dibaca: `options[].id` = `opt-<n>` untuk tiap opsi yang tampil di terminal (pertanyaan maupun izin, label + deskripsi asli) dan `cancel` (Esc); `canReply: true` = ada opsi "Type something", jawab dengan `{text}` (dipilih + diketik di pane asal). Layar tanpa dialog = sudah dijawab, aksi hilang. Layar tidak terbaca: tanpa opsi, `subtitle` diawali "Jawab di terminal" (tidak ada Enter buta). `optionId: "allow"` lama tetap diterima untuk izin yang terbaca (Enter pada opsi yang disorot). `agentPermission`: `options[].id` = `allow | deny`, jawab dengan `{decision}` (atau `{optionId}`). Jawaban → `{ok, id, sent, pane}`. Aksi sudah tidak ada → 409 `gone`. Prompt izin tidak sedang tampil di pane (dicek ulang saat itu juga), layar tidak bisa dibaca, atau pilihan "Yes" tidak sedang disorot → 409 `not_detected` dan tidak ada tombol yang dikirim.
- **Agen.** `name` = nama agen herdr, kalau tidak bernama = label tab. `/agents/<name>/screen` juga menerima id pane; jawabannya `{name, pane, status, text}`, `lines` 1–200.
- **Timer.** Jawaban: `{state: "idle|running|paused|finished", running, remainingSec, totalSec, label}`. `stop` = reset.
- **Alat.** Jawaban: `{ok, id, label}`; belum terpasang dan tidak punya versi web → 404 `not_installed`.
- **Events.** Baris pertama `event: hello`. `home` membawa `{"topics": [...]}`, `pm` membawa `{}`, `action` membawa `{id, kind, title, agent?, pane?}` (`pane` untuk `pmQuestion`, kalau diketahui), `pmSpeaking` dan `call` (lihat "Ngobrol"), `ping` tiap 15 detik.
- **Suara, mode agora.** `voice/config` dan `voice/session` (mode device) ditambah `detail` (teks penjelas). `POST /voice/session` mode agora → `{"mode": "agora", "sessionId", "appId", "channel", "token", "uid", "expiresAt", "stt": {"botUid", "language": "id-ID", "protocol": "protobuf|json", "agentId"}}`. Token berlaku 10 menit (join + publish audio + data stream). App: gabung ke `channel` sebagai host dengan `uid` + `token`, publish mikrofon, lalu baca hasil transkripsi dari pesan data stream yang dikirim `stt.botUid` (Agora Real-Time STT). Protokol `protobuf` (default) memakai `SttMessage.proto` Agora: `message Text { int64 uid = 4; int64 time = 6; repeated Word words = 10; int32 duration_ms = 12; string data_type = 13; repeated Translation trans = 14; string culture = 15; int64 text_ts = 16; int64 sentence_id = 19; }` dan `message Word { string text = 1; bool is_final = 4; }`; satu pesan bisa berisi beberapa potongan. Teks final dikirim ke Mac lewat `POST /pm/send` dengan `via: "voice"`. Sesudahnya panggil `POST /voice/session/<sessionId>/end` `{seconds}` → `{ok, seconds, sttStopped, usage}`; sesi yang tidak ditutup dihitung 10 menit.
- **Kuota.** 300 menit gratis Agora Real-Time STT adalah jatah **sekali per perusahaan**, bukan per bulan: `usage.usedMinutes` adalah total sejak awal, `scope` = `"total"`, `resetAt` = `null` (jangan tampilkan "reset tanggal …" atau "bulan ini"). `usage.rtc` = menit peserta RTC bulan ini (gratis 10.000/bulan; hanya informasi, tidak membatasi). `freeMinutes` dan `switchAtRemaining` diambil dari config Mac (`agora.freeMinutes` 300, `agora.switchAtRemaining` 30), jadi app memakai nilai dari server. Setelah Agora menolak, server tetap di mode device selama 10 menit (`reason: "error"`).
