# Infois Mobile API — v1

Kontrak API antara aplikasi HP (Flutter, folder `android/`) dan `backoffice` (Laravel).
Semua endpoint ada di bawah **`/api/v1`**, berformat JSON, pesan galat dalam Bahasa Indonesia.

- Kode: `backoffice/routes/api.php`, `app/Http/Controllers/Api/V1/*`, `app/Services/Mobile/*`.
- Tes: `backoffice/tests/Feature/Mobile/*` (Asisten AI: `MobileAiTest.php`, Laporan: `MobileReportsTest.php`, Catatan: `MobileRecordsTest.php`, Pusat Bantuan: `MobileHelpApiTest.php`); uji langsung dari sisi HP ke server sungguhan: `android/test_live/ai_live_test.dart`, `android/test_live/records_live_test.dart` (lihat komentar di atas file untuk cara menjalankan).

## 1. Aturan umum

| Hal | Aturan |
|---|---|
| Server | **Tetap sejak build**, tidak bisa diganti dari aplikasi (layar Masuk tidak punya pilihan server): `AppConfig.serverUrl` = `--dart-define=INFOIS_SERVER=…`, default `https://dashboard.infois.ai` untuk semua mode build. Pindah server = rilis baru di Play Store. Uji coba: `flutter run --dart-define=INFOIS_SERVER=http://127.0.0.1:8099` (emulator Android: `http://10.0.2.2:8000`). Saat dibuka, aplikasi menghapus alamat server ketikan versi lama; bila login/data di HP milik server lain, login dihapus (pengguna masuk lagi) dan database lokal dipindah utuh ke `databases/server_lama/…` tanpa pernah disinkron ke server ini. |
| Autentikasi | Token Sanctum per **user + HP**: `Authorization: Bearer <token>`. Token terikat ke `device_uid` (ID pemasangan aplikasi). |
| Perusahaan | Dikirim per request: header **`X-Tenant: <id atau slug>`**. Wajib untuk semua endpoint bertanda 🏢. |
| Pengecekan 🏢 | user anggota perusahaan → perusahaan boleh memakai aplikasi HP (paket berbayar aktif yang termasuk aplikasi HP, lihat §3) → HP belum dicabut → konteks tenant + team permission diaktifkan. |
| Header opsional | `X-App-Version: 1.0.0` dan `X-Platform: android` (dicatat di Tim & Akses › Perangkat; tanpa `X-Platform` web menampilkan "HP"), `X-Outbox-Count: 3` (jumlah transaksi tertunda di HP, tampil di web; HP memperbarui angka ini segera setelah outbox terkirim, sebelum request tarik data), `X-Device-Model: Samsung SM-A155F` (aplikasi ≥ 1.0.2, build 3: `Build.MANUFACTURER` + `Build.MODEL`, huruf besar wajar, mis. "SUNMI V2"; di semua request. Server menamai perangkat baru "{model} · {pengguna}"; kode kasir A1, A2, … tetap otomatis. Aplikasi tidak lagi menanyakan nama HP). |
| Hak akses | Sama persis dengan web (role & permission per perusahaan, termasuk role custom). Server selalu mengecek ulang. |
| Angka | Uang = string desimal 2 angka (`"52650.00"`), qty = 6 angka (`"1.500000"`). Kirim string, bukan float. |
| Waktu | ISO 8601. HP mengirim UTC (`…Z`); server mengonversi ke zona waktu aplikasi (WIB) sebelum menyimpan dan menjawab dengan offset (`+07:00`). `date` = `YYYY-MM-DD` (tanggal lokal HP). |

### Format galat

```json
{ "message": "Langganan perusahaan ini sedang tidak aktif. Kelola paket lewat website Infois.", "code": "langganan_tidak_aktif" }
```

| HTTP | `code` | Arti |
|---|---|---|
| 401 | `unauthenticated` | Token tidak ada/dicabut → login ulang. Pesan: "Sesi berakhir. Silakan masuk lagi." |
| 400 | `perusahaan_belum_dipilih` | Header `X-Tenant` kosong |
| 403 | `bukan_anggota` | User bukan anggota perusahaan itu (dikeluarkan, atau perusahaannya ditutup dan aplikasinya versi lama / tanpa bukti tutup). Lihat §3 "Perusahaan ditutup atau dikeluarkan" |
| 403 | `perusahaan_ditutup` | Perusahaan sudah ditutup pemiliknya ("Tutup perusahaan" / Hapus akun). Hanya untuk aplikasi `X-App-Version` ≥ `infois.mobile.closed_code_min_version` (aplikasi pertama yang menanganinya: **1.1.0**); aplikasi lebih lama mendapat `bukan_anggota`. Lihat §3 |
| 403 | `langganan_tidak_aktif` | Langganan ditangguhkan/dibatalkan (isi jawaban sama dengan `akses_hp_tidak_tersedia`, `reason: langganan_tidak_aktif`) |
| 403 | `akses_hp_tidak_tersedia` | Perusahaan tidak boleh memakai aplikasi HP: trial, tanpa paket, atau paketnya tidak termasuk aplikasi HP (lihat §3) |
| 403 | `perangkat_dicabut` | HP dicabut aksesnya di web (Tim & Akses › Perangkat) |
| 403 | `perangkat_khusus_pemilik` | Perangkat kasir **baru** hanya bisa didaftarkan akun pemilik usaha (role `owner`). Dari request mana pun: aplikasi menampilkan `message` lalu kembali ke layar Masuk (data HP tidak dihapus). Aplikasi ≥ 1.0.2 juga menolak sendiri login penuh ke perusahaan dengan `role` selain `owner`: "Perangkat kasir hanya bisa diaktifkan dengan akun pemilik (super admin). Minta pemilik masuk di perangkat ini, lalu masuk dengan PIN Anda." (server lama tanpa `role`: tidak dibatasi) |
| 403 | `perangkat_tidak_dikenal` | Token bukan token HP (tanpa `device_uid`) |
| 403 | `tidak_berhak` | Tidak punya permission untuk aksi itu |
| 422 | — | Validasi: `{ "message": "...", "errors": { "field": ["..."] } }` |
| 401 | `butuh_kode_2fa` / `kode_2fa_salah` | Login akun dengan verifikasi dua langkah tanpa kode / kode salah (lihat §3 `POST /auth/login`) |
| 429 | `kode_2fa_terlalu_sering` | Kode verifikasi salah > 5 kali (dikunci ±5 menit), atau email kode diminta terlalu cepat/terlalu sering (lihat §3 `POST /auth/login`). Selalu dengan `retry_after` (detik) + header `Retry-After`; pesan menyebut waktunya |
| 429 | — | Terlalu sering (login: 10/menit; API: 240/menit) |
| 503 | `kanal_pemeliharaan` | Aplikasi HP dimatikan sementara oleh admin Infois (Administrator › Kanal Asisten AI). Semua rute kecuali `GET /ping` dan `POST /auth/logout`; header `Retry-After: 300`; `message` dari admin atau kalimat bawaan. **Bukan** alasan keluar: aplikasi menampilkan spanduk "Aplikasi sedang pemeliharaan" + pesannya, transaksi tetap di antrean HP (tanpa menambah hitungan percobaan) dan dikirim saat kanal dibuka lagi (coba ulang tiap 5 menit / tombol Coba lagi; sinkron latar juga berhenti dengan hasil `maintenance`). |

## 2. Sistem

### `GET /ping`
Cek internet sungguhan (HP memakai batas waktu 5 detik) + versi minimum aplikasi. Tanpa token.

```json
{
  "ok": true, "server_time": "2026-12-09T10:00:00+07:00",
  "min_app_version": "1.0.15", "latest_app_version": "1.0.18",
  "update_notes": "Paket/bundling di kasir.\nJam & nama kasir di nota.",
  "store_url": "https://play.google.com/store/apps/details?id=id.infois.infois"
}
```
- `min_app_version` / `latest_app_version`: diatur di Administrator › Pengaturan › Aplikasi Android (cadangan env `INFOIS_MOBILE_MIN_VERSION` / `INFOIS_MOBILE_LATEST_VERSION`). Server menjamin min ≤ latest. Versi = angka dan titik, 1–3 bagian; dibandingkan dengan `compareVersions()` (`lib/core/config.dart`) terhadap `AppConfig.version` tanpa nomor build.
- `update_notes` (server Desember 2026): teks biasa (boleh `\n`), maks. 500 karakter, `""` bila kosong. `store_url`: selalu https; bawaan halaman Play Store Infois POS. Kunci tidak ada (server lama) = tanpa catatan, URL bawaan.
- **Aplikasi ≥ 1.0.18** (`AppUpdate.evaluate`):
  - versi < `min_app_version` → banner "Perbarui aplikasi" di atas layar utama + tombol **Perbarui** (membuka `store_url`). "Nanti" hanya menyembunyikan banner sampai aplikasi dibuka lagi.
  - `min` ≤ versi < `latest_app_version` → dialog **"Versi baru Infois POS tersedia"** (versi baru, versi di HP, catatan bila ada; Nanti / Perbarui), **sekali per `latest_app_version`** (versi yang sudah ditutup disimpan di HP). Tidak muncul di atas kunci PIN, login, layar lain di atas layar utama, atau saat keranjang berisi.
  - Selama versi HP lebih lama dari `latest_app_version`: kartu tetap di Akun "Versi baru {latest} tersedia" + Perbarui.
  - Versi ≥ `latest_app_version` → tidak ada apa-apa.

## 3. Akun

### Siapa yang boleh memakai aplikasi HP ("tolak total")
Aplikasi HP — **termasuk Kasir** — hanya untuk perusahaan yang **langganannya aktif** (`active` atau `past_due`), **punya paket**, dan **paketnya termasuk kanal aplikasi HP** (`plans.ai_channels` null = semua kanal, atau berisi `mobile`). Selain itu perusahaan ditolak dengan alasan:

| `reason` | Arti |
|---|---|
| `trial` | Masih masa trial |
| `tanpa_paket` | Belum memilih paket berbayar (tanpa langganan / tanpa paket) |
| `paket_tanpa_hp` | Paketnya tidak termasuk aplikasi HP |
| `langganan_tidak_aktif` | Langganan ditangguhkan / dibatalkan / berakhir |

Isi galat penolakan (login, `GET /me`, dan semua endpoint 🏢):
```json
{
  "code": "akses_hp_tidak_tersedia",
  "message": "Aplikasi HP Infois hanya untuk perusahaan dengan paket berbayar yang aktif dan termasuk aplikasi HP. Warung Bu Sri masih masa trial; langganan Toko Lain sudah berakhir atau dihentikan. Aplikasi HP tersedia mulai paket Starter. Kelola paket lewat website: dashboard.infois.ai › Langganan.",
  "tenants": [
    { "id": 1, "slug": "warung-bu-sri", "name": "Warung Bu Sri", "reason": "trial", "unlock_plan": "Starter" },
    { "id": 2, "slug": "toko-lain", "name": "Toko Lain", "reason": "langganan_tidak_aktif", "unlock_plan": "Starter" }
  ]
}
```
- `slug` = slug website perusahaan: tombol "Lihat paket" membuka `{server}/app/{slug}/langganan` (halaman Langganan selalu per perusahaan; `/app/langganan` tidak ada). Tanpa slug aplikasi membuka `/app`.
- `unlock_plan` = paket aktif termurah yang termasuk aplikasi HP (null bila tidak ada). Host di `message` mengikuti `APP_URL` server.
- Endpoint 🏢: perusahaan yang ditolak → 403 `akses_hp_tidak_tersedia` (langganan berhenti tetap memakai kode `langganan_tidak_aktif`, isi sama). Berlaku juga untuk token lama bila perusahaan berhenti memenuhi syarat saat sedang dipakai.
- **Aplikasi**: kedua kode diperlakukan sama — lupakan perusahaan itu di HP, kembali ke Pilih perusahaan (atau ke layar Masuk dengan `message` bila tidak ada yang tersisa). Jangan berhenti di layar buntu.
- **Masa tenggang kirim transaksi**: `POST /sync/push` masih diterima **7 hari** sejak server pertama kali melihat perusahaan tidak memenuhi syarat, supaya penjualan offline yang belum terkirim tidak hilang. Semua endpoint lain langsung ditolak. Lewat 7 hari push juga ditolak (data tetap di HP; terkirim lagi setelah paket diaktifkan). Hitungan dimulai ulang bila perusahaan memenuhi syarat lagi. Masa tenggang hanya untuk perusahaan yang **pernah** memenuhi syarat (server pernah meloloskannya, atau pernah membayar langganan); perusahaan yang belum pernah boleh (mis. trial sejak awal) langsung ditolak, termasuk push.

### `POST /auth/login`
```json
{ "email": "sari@warung.id", "password": "rahasia", "device_name": "HP Kasir Depan", "device_uid": "5b0e7c1a-…", "platform": "android", "app_version": "1.0.0" }
```
Login ulang dengan `device_uid` yang sama mengganti token lama HP itu. Aplikasi ≥ 1.0.2 mengirim model perangkat sebagai `device_name` (untuk server lama; server baru memakai `X-Device-Model`). `device_name` menjadi nama HP di web (Tim & Akses › Perangkat) saat HP pertama kali tercatat di sebuah perusahaan; setelah itu nama diatur dari web. Jawaban = token + isi `GET /me`; `tenants` **hanya** berisi perusahaan yang boleh memakai aplikasi HP (`mobile_eligible: true`), `default_tenant_id` dipilih dari daftar itu:
```json
{
  "token": "12|xYz…",
  "token_type": "Bearer",
  "user": { "id": 5, "name": "Sari", "email": "sari@warung.id", "avatar_url": null },
  "tenants": [ { "id": 1, "slug": "warung-bu-sri", "name": "Warung Bu Sri", "role": "cashier", "role_label": "Kasir", "active": true, "mobile_eligible": true, "subscription_status": "active", "permissions": ["Create:Invoice", "issue-invoice", "record-payment", "…"], "menus": { "pos": true, "void_sale": false, "shift": true, "reports": false, "ai": true, "ai_channel_locked": false, "records": true, "stock": true, "cash_journal": false, "add_customer": true, "printer": true, "edit_price": true } } ],
  "default_tenant_id": 1
}
```
Galat: 422 `login_gagal` ("Email atau kata sandi salah."), 403 `tanpa_perusahaan` (akun belum terdaftar di perusahaan mana pun), 403 `akses_hp_tidak_tersedia` (punya perusahaan tetapi tidak ada yang boleh memakai aplikasi HP; **tidak ada token yang dibuat**).

**Verifikasi dua langkah** (wajib; kode email untuk semua akun, atau aplikasi autentikator bila dipasang di web › Profil): login tanpa `code` → 401 `butuh_kode_2fa` dengan cara yang aktif; untuk cara `email`, kode 6 angka **dikirim ke email saat itu juga** (berlaku 10 menit) dan jawabannya memuat `resend_available_in` = detik sampai "Kirim ulang kode" boleh diketuk:
```json
{ "message": "Demi keamanan akun, kami mengirim kode masuk 6 angka ke email Anda. Masukkan kode itu untuk masuk.", "code": "butuh_kode_2fa", "metode_2fa": ["email"], "resend_available_in": 60 }
```
Aplikasi lalu mengulang login yang sama + `"code"`: 6 angka dari aplikasi autentikator, salah satu **kode pemulihan** (format `XXXXXXXXXX-XXXXXXXXXX`, huruf/angka, sekali pakai; hanya untuk cara `aplikasi`), atau kode email. Kode salah → 401 `kode_2fa_salah`; lebih dari 5 kali → 429 `kode_2fa_terlalu_sering` + `retry_after`.

**Kirim ulang kode** = login lagi **tanpa** `code` + `"resend": true`. Email kode dibatasi server per akun (web & aplikasi berbagi batas, kode otomatis saat login ikut dihitung): **1 email per 60 detik**, 10 per jam, dan 30 per jam per alamat IP untuk semua akun. Terlalu cepat → email **tidak** dikirim:
```json
{ "message": "Tunggu 45 detik sebelum mengirim ulang.", "code": "kode_2fa_terlalu_sering", "metode_2fa": ["email"], "retry_after": 45 }
```
(batas per jam: `"Terlalu banyak permintaan kode. Coba lagi dalam 50 menit."`, `retry_after` > 60). Login tanpa `code` dan tanpa `resend` (aplikasi lama, atau kembali ke layar masuk) dalam jeda 60 detik tidak mengirim email baru — kode sebelumnya masih berlaku — dan tetap 401 `butuh_kode_2fa` dengan sisa `resend_available_in`. Berhasil masuk membuka jedanya (login berikutnya langsung dapat kode baru). Email gagal terkirim → 503 `kode_2fa_gagal_kirim` (boleh langsung dicoba lagi).

Aplikasi (≥ 1.2.0): langkah kode dengan papan angka, petunjuk sesuai cara (`aplikasi` / `email`), tombol "Pakai kode pemulihan", "Kirim ulang kode ke email" dan "Kembali". Tombol kirim ulang nonaktif dengan hitung mundur dari server — "Kirim ulang kode ke email (59)", atau menit:detik bila lebih dari 60 detik — memakai `resend_available_in` (server lama tanpa isian ini: 60 detik), dan `retry_after` bila 429 (pesannya ditampilkan, kode yang sudah diketik tetap).

### Masuk dengan Google (aplikasi ≥ 1.0.3)
`GET /auth/google` (tanpa token) → Client ID **web** dari Administrator › Login Google (bukan rahasia):
```json
{ "enabled": true, "client_id": "1234567890-abc.apps.googleusercontent.com" }
```
`enabled: false` (dimatikan admin) atau 404 (server lama) → tombol menjawab "Masuk dengan Google belum tersedia". Aplikasi membuka lembar pilih akun Google (Credential Manager, `google_sign_in` 7.2) dengan `serverClientId` = Client ID itu, lalu:

`POST /auth/google`
```json
{ "id_token": "eyJhbGciOiJSUzI1NiIs…", "device_name": "Samsung SM-A155F", "device_uid": "5b0e7c1a-…", "platform": "android", "app_version": "1.0.3" }
```
Server memeriksa ID token (tanda tangan sertifikat Google, penerbit, `aud` = Client ID web, masa berlaku) lalu mencari akun lewat `google_id`, kemudian email — sama dengan login Google di web (akun yang emailnya belum diverifikasi diambil alih pemilik email: kata sandi & verifikasi dua langkahnya dilepas). **Tidak membuat akun baru.** Jawaban berhasil = sama dengan `POST /auth/login`; aturan perusahaan, `akses_hp_tidak_tersedia`, dan perangkat khusus pemilik juga sama. Kode email **tidak** diminta; akun dengan aplikasi autentikator → 401 `butuh_kode_2fa` + `"metode_2fa": ["aplikasi"]`, lalu diulang dengan `id_token` yang sama + `"code"` (6 angka atau kode pemulihan).

Galat: 422 `google_tidak_aktif`, 422 `google_token_tidak_sah` (token rusak / bukan untuk Infois / kedaluwarsa — ketuk tombol Google lagi), 503 `google_tidak_terhubung` (sertifikat Google tidak bisa diambil), 422 `google_tanpa_email`, 422 `google_email_belum_diverifikasi`, 422 `google_belum_terdaftar` (pesan menyebut emailnya), 403 `akun_dihapus`, 403 `tanpa_perusahaan`.

Syarat di Google Cloud (project yang sama dengan Client ID web): OAuth client jenis **Android**, package `id.infois.infois`, SHA-1 **App signing key certificate** dari Play Console (+ satu lagi untuk SHA-1 kunci unggah bila memasang APK manual). Tanpa itu lembar Google gagal ("belum bisa dipakai di aplikasi ini").

### `POST /auth/logout`
Mencabut token HP ini. `{ "ok": true }`

### `GET /me`
User, daftar perusahaan, role, permission, dan **menu** aplikasi per perusahaan (lihat contoh di atas). Penyaringan sama dengan login: perusahaan yang tidak boleh memakai aplikasi HP tidak dikirim; bila user punya perusahaan tetapi tidak ada satu pun yang boleh → 403 `akses_hp_tidak_tersedia` (token tetap berlaku; aplikasi kembali ke layar Masuk dengan pesannya). Karena semua perusahaan di daftar sudah termasuk aplikasi HP, `menus.ai_channel_locked` praktis selalu `false` (tetap dikirim untuk aplikasi lama).

Pemetaan menu (PLAN-MOBILE §7.1):

| Menu | Permission |
|---|---|
| `pos`, `shift` (Kasir, buka/tutup shift) | `issue-invoice` + `record-payment` + `Create:Invoice` |
| `void_sale` | `void-invoice` |
| `reports` | `view-reports` |
| `ai` (Asisten AI) | `use-ai-assistant` |
| `stock` | `ViewAny:ProductService` atau `ViewAny:StockOpname` |
| `cash_journal` | `post-journal` |
| `records` (Catatan) | `ViewAny:Invoice` atau `stock` atau `cash_journal` |
| `add_customer` | `Create:Customer` |
| `printer` | `pos` atau `ai` |

### Perusahaan ditutup atau dikeluarkan (aplikasi ≥ 1.1.0)
Satu perusahaan bisa hilang dari HP tanpa login ikut berakhir: pemilik menutupnya (web › Pengaturan › Tutup perusahaan, atau Hapus akun) atau user dikeluarkan dari tim. Data lokal perusahaan itu (database `infois_u{user}_t{tenant}.db`, termasuk outbox) tidak bisa lagi dikirim, jadi aplikasi **memberi tahu lalu menghapusnya setelah pengguna menekan "Mengerti, hapus dari HP"**, dan tidak pernah mencoba ulang terus-menerus.

| Kejadian | Bukti yang dipakai aplikasi | Sikap aplikasi |
|---|---|---|
| 403 `perusahaan_ditutup` dari rute 🏢 mana pun (sinkron, Laporan, Asisten AI, …) | Kode itu sendiri | Dicatat "ditutup" |
| 403 `bukan_anggota` dari sinkron (kirim/tarik) | Lalu `GET /me` berhasil dan perusahaan itu **tidak ada** di `tenants` (atau `GET /me` 403 `akses_hp_tidak_tersedia` dan perusahaan itu **tidak ada** di `tenants` daftar tolak) | Dicatat "dikeluarkan" |
| 403 `bukan_anggota`, tetapi `GET /me` masih memuat perusahaan itu / gagal / offline | Tidak cukup | Tidak ada yang dihapus; dicek lagi pada sinkron berikutnya (15 menit / dibuka lagi / setelah penjualan), tanpa timer coba ulang |
| Perusahaan hilang dari `GET /me` tanpa `bukan_anggota` | Tidak cukup (bisa karena paket tanpa aplikasi HP, data tetap disimpan) | Tidak ada perubahan |

Saat dicatat: perusahaan dilepas dari daftar dan dari perusahaan aktif (kembali ke Pilih perusahaan, atau layar Masuk bila `GET /me` tidak menyisakan perusahaan), sinkron perusahaan itu berhenti (`sync/push` tidak menaikkan `attempts` outbox dan tidak menjadwalkan coba ulang), lalu kartu pesan tampil di Pilih perusahaan dan layar Masuk: "{perusahaan} sudah ditutup" / "Anda tidak lagi menjadi anggota {perusahaan}", pesan server (bila ada), dan jumlah **transaksi belum terkirim** (outbox `pending`) serta **pesanan tersimpan** yang ikut terhapus. Catatan disimpan di HP (`SharedPreferences` kunci `gone_companies`), jadi tetap tampil setelah aplikasi ditutup-buka; bila perusahaan itu muncul lagi di `GET /me` (diundang lagi), catatan dibatalkan tanpa menghapus data. Keluar (Logout) tetap menghapus semua data user di HP, termasuk catatan ini.

Sinkron latar (WorkManager): 403 `perusahaan_ditutup` → dicatat dengan jumlah belum terkirim, perusahaan aktif dikosongkan sehingga tugas berikutnya dilewati; 403 `bukan_anggota` → tugas selesai tanpa galat (WorkManager tidak mengulang) dan aplikasi yang memastikannya lewat `GET /me` saat dibuka.

**Urutan rilis (versi):** aplikasi 1.1.0 (penanganan ini) dirilis dulu. Server baru boleh menjawab `perusahaan_ditutup` bila `X-App-Version` ≥ `config('infois.mobile.closed_code_min_version')` = `1.1.0` **dan** ada bukti tutup (cache `closed-member:{tenant}:{user}`, 30 hari); selain itu tetap `bukan_anggota`. Setelah masa adopsi, naikkan `INFOIS_MOBILE_MIN_VERSION` ke `1.1.0` supaya aplikasi lama diminta memperbarui.

> **Penomoran ulang (2026-10-18):** rilis Play pertama memakai versi **1.0.0** ("Infois POS", sudah termasuk penanganan ini). Karena itu server **wajib** memakai `INFOIS_MOBILE_CLOSED_CODE_MIN_VERSION=1.0.0` (atau ubah bawaan `closed_code_min_version` ke `1.0.0`), dan `INFOIS_MOBILE_MIN_VERSION` tidak boleh di atas `1.0.0`. Tanpa itu aplikasi 1.0.0 mendapat `bukan_anggota` (tetap tertangani lewat `GET /me`, tetapi tanpa pesan "ditutup") atau diminta memperbarui. Kode: `android/lib/state/session.dart` (`GoneCompany`, `companyGone`, `acknowledgeGone`, `refreshMe(notMemberOf:)`), `android/lib/state/sync_controller.dart`, `android/lib/services/background_sync.dart`; tes `android/test/closed_company_test.dart`.

### Asisten AI di Telegram (catatan, bukan endpoint HP)
Akun Telegram dihubungkan ke satu perusahaan dengan dua cara: (1) di bot tekan **Bagikan nomor saya** — hanya nomor milik pengirim sendiri yang diterima, nomornya harus sama dengan **Nomor HP (untuk Telegram)** di profil web (`/app/profile`, kolom `users.phone`; awalan +62/62/0, spasi, dan tanda hubung disamakan); bila user punya beberapa perusahaan yang paketnya membuka Telegram dan ia punya akses Asisten AI, bot menampilkan tombol pilih perusahaan; nomor yang dipakai lebih dari satu akun ditolak; (2) kode sekali pakai dari Asisten AI web › Saluran Telegram › Hubungkan. Hak akses di Telegram = role user itu di perusahaan tersebut (sama dengan web). Aplikasi HP cukup mengarahkan pengguna ke cara ini bila ditanya; tidak ada endpoint API-nya.

### Tablet kasir bersama: PIN 🏢 (aplikasi ≥ 1.0.1, build 2)
Tablet login penuh sekali (pemilik login tablet = "host"). Kasir lain membuka aplikasi dengan **pilih nama + PIN 6 angka** (per anggota per perusahaan, kolom `pin_*` di `tenant_user`). PIN diatur sendiri (`PUT /pin` di aplikasi, atau web Profil › PIN aplikasi HP) atau oleh pengelola anggota di web (Tim & Akses › Anggota › PIN aplikasi; PIN Owner hanya oleh Owner). Aturan PIN: 6 angka, bukan angka sama semua / berurutan.

| Endpoint | Isi |
|---|---|
| `GET /pin/users?include_without_pin=1` | `{ "users": [ { "id", "name", "role", "role_label", "avatar_url", "has_pin" } ], "has_pin": bool, "pin_length": 6 }` — dengan `include_without_pin=1` (aplikasi ≥ 1.0.2): **semua** anggota aktif; yang `has_pin: false` tampil redup di "Pilih Karyawan" ("PIN belum dibuat. Pemilik bisa membuatnya di web (Tim & Akses)."). Server lama mengabaikan parameter dan hanya mengirim anggota ber-PIN tanpa `has_pin` (dianggap `true`). `has_pin` di luar = pengguna token ini (pemilik login perangkat) sudah punya PIN. Disimpan HP untuk offline |
| `POST /pin/unlock` `{user_id, pin}` | Dipanggil dengan **token host** (throttle 20/menit + 30 percobaan/10 menit per tablet). Benar → `{ "token": "…", "user", "tenants": [perusahaan tablet saja], "pin_session": true }`; untuk host sendiri `token: null` (tetap memakai token login penuh). Salah → 422 `pin_salah` (`Sisa N kali…`); 5× salah → PIN anggota itu dikunci 15 menit. Bukan anggota → 422 `pin_bukan_anggota` |
| `PUT /pin` `{pin, current_pin?}` | Buat/ganti PIN sendiri; `current_pin` wajib bila sudah punya (salah → 422 `pin_salah`, `errors.current_pin`). Token PIN orang itu di tablet lain dicabut; sesi yang sedang dipakai tetap |
| `DELETE /pin` `{current_pin}` | Hapus PIN sendiri (bukan dari sesi PIN: 403 `tidak_berhak`) |

Token hasil PIN terikat ke **satu perusahaan** (`personal_access_tokens.tenant_id`) dan **satu tablet** (`device_id` = perangkat host; kode kasir & blok nomor sama). X-Tenant lain → 403 `sesi_pin_perusahaan_lain`; `GET /me` hanya berisi perusahaan itu + `pin_session: true`. Token PIN dicabut bila PIN diganti/dihapus pengelola, dan semua token PIN di tablet dicabut saat **host keluar** (`POST /auth/logout` dengan token host). `GET /me` & login: tiap perusahaan punya `has_pin`.

Di aplikasi: satu database lokal per tablet (`infois_u{host}_t{tenant}.db`) dipakai semua kasir; outbox dikirim dengan token yang sedang aktif dan setiap item membawa `cashier_user_id` (lihat §4 `POST /sync/push`). Tanpa internet, kasir yang pernah membuka tablet ini dengan PIN bisa membuka lagi lewat pencocok PIN di HP (garam + hash; 5× salah → harus online). Akun › "Kunci dengan PIN" (hanya host) + "Kunci otomatis" (0/1/5/15/30 menit tidak disentuh atau ditinggal).

**Aplikasi ≥ 1.0.2 (seperti Majoo):** login penuh (email + kata sandi + kode) hanya untuk akun **pemilik** (`role: "owner"` di daftar perusahaan). Setelah pemilik masuk, layar PIN **selalu** tampil untuk semua orang termasuk pemilik ("Pilih Karyawan" + PIN 6 angka); "Kunci dengan PIN" jadi otomatis (tetap ada "Kunci otomatis" dan "Ganti pengguna"). Pemilik yang belum punya PIN (`has_pin: false` di `GET /pin/users`, atau `has_pin` perusahaan di login) diminta "Buat PIN 6 angka untuk Anda" dulu lewat `PUT /pin`. Perangkat yang login sebelum versi ini dengan akun selain pemilik tetap seperti dulu (kunci PIN pilihan).

## 4. Sinkron 🏢

### `GET /sync/pull?since=<cursor>`
Tanpa `since` = tarikan penuh. Dengan `since` = barang/pelanggan yang berubah sejak cursor (barang juga dianggap berubah bila satuan, harga grosir, komposisi, atau stok di gudang HP berubah). Daftar **`ids`** selalu lengkap → HP menghapus data yang sudah dihapus di server. Data nonaktif tetap dikirim (`is_active: false`). HP melakukan tarikan penuh minimal sekali sehari.

```json
{
  "cursor": "2026-10-07T10:00:00.123456+07:00",
  "full": false,
  "server_time": "2026-10-07T10:00:05+07:00",
  "tenant": { "id": 1, "name": "Warung Bu Sri", "prices_include_tax": false, "sales_tax_name": "PPN", "sales_tax_rate": "11.00", "auto_stock_adjustment": true, "payment_terms_days": 14, "pos_dining": true, "qris": { "enabled": false, "print_on_bill": false } },
  "receipt": {
    "width": 58, "font_size": "normal", "show_logo": true, "show_address": true, "show_phone": true, "show_cashier": true,
    "show_customer": true, "show_tax": true, "show_payment": true, "show_qr": true,
    "header_text": null, "footer_text": "Terima kasih atas kunjungan Anda",
    "company": { "name": "Warung Bu Sri", "address": "Jl. Melati 5", "phone": "0812…", "website": null },
    "logo_url": "https://app.infois.id/api/v1/branding/logo", "logo_version": "3f2a9c1d0b7e",
    "verify_base_url": "https://app.infois.id/verify",
    "qr_mode": "verify", "qr_link": null, "qr_caption": null
  },
  "device": { "id": 3, "code": "K1", "name": "HP Kasir Depan", "warehouse_id": 1, "warehouse_name": "Gudang Utama", "warehouse_source": "default", "revoked": false },
  "products_full": false,
  "user": { "id": 5, "name": "Sari" },
  "permissions": ["…"],
  "menus": { "pos": true, "pos_settings": false, "…": "…" },
  "products": {
    "items": [
      {
        "id": 10, "sku": "KOP-01", "barcode": "8991234567890", "name": "Kopi bubuk", "type": "product", "unit": "pcs", "price": "25000.00", "tax_rate": "11.00",
        "category_id": 3, "category": { "id": 3, "name": "Minuman" },
        "has_photo": true, "photo_version": "9c1e2a7b4d30",
        "photo_url": "https://dashboard.infois.ai/api/v1/products/10/photo", "photo_thumb_url": "https://dashboard.infois.ai/api/v1/products/10/photo?size=thumb",
        "track_inventory": true, "stock_quantity": "12.000000", "stock_source": "own", "minimum_stock": "5.000000", "has_composition": false, "is_active": true,
        "units": [ { "name": "karton", "factor": "24.000000", "price": "550000.00" } ],
        "tiers": [ { "unit": "pcs", "min_quantity": "10.000000", "price": "23000.00" } ],
        "level_tiers": [ { "level_id": 1, "level": "Reseller", "unit": "pcs", "min_quantity": "1.000000", "price": "22000.00" } ],
        "updated_at": "2026-10-07T09:58:00+07:00"
      }
    ],
    "ids": [10, 11, 12]
  },
  "categories": { "items": [ { "id": 3, "name": "Minuman", "sort": 1 }, { "id": 4, "name": "Makanan", "sort": 2 } ], "ids": [3, 4] },
  "customers": { "items": [ { "id": 7, "name": "Bu Ani", "phone": "0812", "email": null, "address": "Jl. Kenanga 12", "client_uuid": null, "is_walk_in": false, "level_id": 1, "level": "Reseller" } ], "ids": [7, 8] },
  "accounts": { "items": [ { "id": 21, "code": "1-1100", "name": "Kas", "kind": "cash" }, { "id": 22, "code": "1-1200", "name": "Bank", "kind": "bank" } ], "ids": [21, 22], "default_cash_id": 21, "default_transfer_id": 22 },
  "warehouses": { "items": [ { "id": 1, "code": "UTAMA", "name": "Gudang Utama", "is_default": true, "is_active": true } ], "ids": [1] },
  "number_blocks": [ { "id": 4, "format": "POS-K1/{SEQ:6}", "start": 1, "end": 500, "last_used": 37 } ],
  "open_shift": null
}
```
- `accounts.default_cash_id` = akun kas tempat penjualan tunai HP dicatat: akun laci yang dipilih di web (Pengaturan Kasir › "Uang tunai kasir" › akun kas laci, `drawer_account_id`), atau akun kas bawaan bila belum dipilih. Bila perusahaan punya lebih dari satu akun `kind: "cash"`, layar Bayar menampilkan "Uang tunai masuk ke: {nama akun}" untuk Tunai & Campur.
- `stock_quantity` = stok di gudang HP; `null` untuk barang tanpa stok.
- **Gudang stok kasir** (server Desember 2026, aplikasi ≥ 1.0.18): `device.warehouse_id` = gudang yang **dipakai** HP ini, urutannya: gudang HP sendiri (web Tim & Akses › Perangkat › Atur) bila aktif → "Gudang stok kasir" perusahaan (Pengaturan Kasir, juga dari HP lewat `PUT /pos/settings`) bila aktif → gudang utama. `device.warehouse_name` = namanya, `device.warehouse_source` = `"device"` | `"company"` | `"default"`. Penjualan tidak mengirim gudang: server memakai aturan yang sama, jadi stok yang berkurang = stok yang tampil. HP menampilkan "Stok diambil dari {warehouse_name}" di Akun › Status sinkron.
- `products_full` (bool): `true` = `products.items` berisi semua barang kasir (tarikan penuh, atau gudang yang dipakai mungkin berubah). Upsert + `ids` lengkap sudah menanganinya; aplikasi tidak perlu perlakuan khusus.
- `stock_source`: `"own"` = stok barang itu sendiri; `"recipe"` = produk resep tanpa stok sendiri (menu/paket, "Kelola stok" mati) — `stock_quantity` dihitung dari stok bahan di gudang HP (porsi yang bisa dibuat, dibulatkan ke bawah; `0` bila salah satu bahan habis) dan `track_inventory` dikirim `true` supaya lencana stok & redup "Habis" tampil; `null` = tidak dikelola stok. Saat dijual, server tetap mengurangi bahannya, bukan produk resepnya. Tarikan `since` ikut mengirim ulang produk resep yang stok/data salah satu bahannya berubah.
- Hanya barang dengan **Tampilkan di POS** aktif yang dikirim (`items` dan `ids`). Barang yang dimatikan (mis. bahan baku) tidak ada di `ids`, sehingga HP menghapusnya di tarikan berikutnya; bila dinyalakan lagi, barang terkirim lagi karena `updated_at`-nya berubah. Penjualan dari HP lama yang masih memuat barang itu tetap diterima.
- `type` hanya `product` | `service` (yang dikenal aplikasi lama). **Bahan baku** dikirim sebagai `type: "product"` (barang berstok, stok selalu dikelola) dengan jenis aslinya di **`kind`** (`product` | `service` | `raw_material`) dan **`kind_label`** ("Barang" | "Jasa" | "Bahan baku"). Bawaannya bahan baku tidak "Tampilkan di POS" sehingga tidak dikirim; yang dicentang tampil di kasir dengan label "Bahan baku" (aplikasi ≥ 1.0.1, build 2).
- `receipt.qr_mode` (server ≥ 2026-11-26): `verify` = QR cek keaslian (seperti di bawah), `link` = QR berisi `qr_link` (tautan sendiri, mis. Google Maps / Instagram; tanpa `verify_base_url`). `qr_caption` = tulisan di bawah QR (kosong: "Pindai untuk cek keaslian nota" untuk `verify`, tanpa tulisan untuk `link`). Aplikasi lama mengabaikannya.
- `receipt.show_qr` sudah memperhitungkan modul Verify dan pengaturan branding. QR offline = `verify_base_url + "/" + client_uuid` (server memakai `client_uuid` sebagai UID verifikasi saat nota diterbitkan).
- `logo_url` diunduh dengan header yang sama (token + `X-Tenant`).
- **Katalog kasir (aplikasi ≥ 1.0.0 "Infois POS"; field aditif, aplikasi lama mengabaikannya):**
  - `barcode` (atau `null`): kode hasil scan kamera / scanner dicocokkan ke **barcode dulu, lalu SKU** (huruf besar/kecil tidak dibedakan) — sama dengan pencocokan server untuk `items[].code` di `sync/push`.
  - `category_id` + `category` (`{id, name}` atau `null`): kategori barang di Katalog web. `categories` = **semua** kategori perusahaan (selalu lengkap, urut `sort` lalu nama). HP menampilkan chip "Semua" + kategori yang punya barang di kasir + "Lainnya" (barang tanpa kategori). Kategori diganti nama/dihapus → barangnya ikut terkirim ulang di tarikan `since`.
  - `has_photo` + `photo_version` (12 karakter, berubah setiap foto diganti; `null` tanpa foto) = **kunci cache** foto di HP. Foto diunduh dari `GET /products/{id}/photo` (asli) atau `?size=thumb` (persegi 256 px) dengan token + `X-Tenant`; HP selalu memakai rute relatif ke server aplikasi (token tidak dikirim ke host lain) dan menambahkan `&v=<photo_version>`. `photo_url` / `photo_thumb_url` hanya informasi. Foto disimpan di HP per perusahaan (`{id}_{versi}_{t|f}`), jadi tetap tampil offline setelah pertama dimuat; versi lama dihapus.

- **`tenant.pos_tables`** (aplikasi ≥ 1.0.2, build 3): daftar nama meja dari Pengaturan Kasir web, mis. `["Meja 1", "Meja 2", "VIP 2"]`. Isian **Meja** di kasir (saat `pos_dining`) jadi pilihan nama-nama itu + "Tanpa meja" (tanpa ketik bebas). Kosong / tidak ada (server lama) = isian bebas seperti dulu dengan petunjuk "Atur daftar meja di web: Pengaturan Kasir."
- **`tenant.pos_table_label`** (aplikasi ≥ 1.0.10, build 12): sebutan "meja" dari Pengaturan Kasir web, mis. `"Meja"` (bawaan), `"Kamar"` (hotel), `"Unit"` (rental), `"Lapangan"`. Maks. 20 karakter. Kasir HP memakainya di isian & pilihan meja ("Pilih kamar", "Tanpa kamar", "Cari kamar") dan nama bawaan pesanan tersimpan (`000012-Tanpa kamar`). Tidak ada / kosong (server lama) = "Meja".
- **`tenant.qris`** (aplikasi ≥ 1.0.2, build 3): `{enabled, print_on_bill}`. `enabled` = QRIS dinamis (akun DOKU perusahaan) dinyalakan di web → layar Bayar menampilkan pilihan **QRIS** (online saja, lihat `/pos/qris`). `print_on_bill` = tombol "Cetak QR" (tagihan + QR) saat QR menunggu dibayar. Kunci tidak ada (server lama) = QRIS mati.
- **`menus.debts` · `menus.catalog` · `menus.stock_opname` · `menus.purchase_orders`** (bool, server Desember 2026, aplikasi ≥ 1.0.13): bagian Catatan **Hutang & Piutang** (lihat invoice/tagihan/Kas & Bank), **Katalog** (`ViewAny:ProductService`), **Stok opname** (`ViewAny:StockOpname`), **Pesanan pembelian** (`ViewAny:Bill`). Server lama tidak mengirimnya → bagian tidak tampil. Tombol tambah di menu "Catat" juga memeriksa hak `Create:*` dari `permissions`; server tetap memeriksa ulang.
- **`menus.reconciliation`** (bool, server Desember 2026, aplikasi ≥ 1.0.15): **Rekonsiliasi Kas & Bank** di menu Catat dan di daftar Kas & Bank (hak posting jurnal, sama dengan web). Server lama tidak mengirimnya → tidak tampil.
- **`menus.intercompany_stock`** (bool, server Desember 2026, aplikasi ≥ 1.0.18): **Kirim antar perusahaan** di Catatan dan "Kirim stok ke perusahaan lain" di menu Catat (lihat 9h). `true` bila `ViewAny:StockOpname` **dan** Akun Usaha perusahaan ini punya perusahaan lain yang masih buka (atau sudah ada riwayat kiriman). Server lama tidak mengirimnya → tidak tampil.
- **`menus.pos_settings`** (bool, aplikasi ≥ 1.0.2, build 3): `true` untuk pengguna yang boleh mengelola perusahaan (dan memakai kasir) → Akun › Pengaturan kasir menampilkan bagian "Untuk semua kasir di usaha ini" (lihat `PUT /pos/settings`). Lainnya hanya melihat printer di perangkat ini.
- **`customers.items[].address`**: alamat pelanggan (atau `null`), dipakai sebagai isian awal Alamat pengiriman di kasir.
- **`tenant.locked_features`** (server 2026-11-28, aplikasi ≥ 1.0.9): fitur kasir yang dikunci paket langganan (Administrator › Paket Langganan / Trial), mis. `{"pos_dining": {"label": "Fitur rumah makan", "message": "Fitur rumah makan tidak tersedia pada paket ini. Tersedia di paket Pro."}}`. Kunci: `pos_dining`, `pos_qris`, `pos_ai_input`. Bila terkunci, server juga mengirim `pos_dining: false` / `qris.enabled: false` dan menolak Input AI (`403 fitur_terkunci`); aplikasi menampilkan baris Meja, pilihan QRIS, dan tombol Input AI bergembok yang diketuk menampilkan `message`. Kosong / tidak ada = tidak ada yang dikunci.
- **`booking`** (kunci level atas, server 2026-11-30, aplikasi ≥ 1.0.11): `{enabled, locked_message, can_create, can_update, can_deposit, can_checkout}`. `enabled` = paket mengizinkan dan pengguna boleh melihat booking → tombol kalender "Booking {Sebutan}" di bilah kasir; `locked_message` terisi = tombol bergembok yang diketuk menampilkan pesan itu; selain itu (atau kunci tidak ada, server lama) tombol tidak tampil. Disimpan per penarik data seperti `menus` (tablet bersama: pengguna lain hanya memakai kuncinya sampai menarik datanya sendiri).
- **`tenant.pos_dining`** (bool, aplikasi ≥ 1.0.2, build 3): fitur rumah makan / kafe di kasir (web: Pengaturan Kasir › "Fitur rumah makan / kafe"; bawaannya nyala hanya untuk usaha F&B). `false` = HP menyembunyikan jenis pesanan (Makan di tempat / Bawa pulang / Pesan antar), dan isian Meja / antrian (tombol "Cetak list" tetap ada, juga untuk toko eceran), dan penjualan dikirim **tanpa** `order_type` / `order_label` walau keranjang atau pesanan tersimpan lama masih membawanya. Kunci tidak ada / `null` (server lama) = `true` (perilaku lama).
- **Pesanan tersimpan dibuka lagi** (HP ≥ 1.0.2): pelanggan diambil ulang dari data pelanggan di HP (cocok `id`, atau `client_uuid` untuk pelanggan buatan HP) supaya perubahan level terbawa, data barang diganti dengan katalog HP terbaru, lalu harga otomatis dihitung ulang dengan aturan di bawah; harga manual tetap. Sama dengan kasir web.
- **Harga bertingkat & level pelanggan (aplikasi ≥ 1.0.2, build 3; field aditif, aplikasi lama mengabaikannya):**
  - `tiers` = harga bertingkat **umum** (untuk semua pelanggan) saja: `[{unit, min_quantity, price}]`, bentuknya tidak berubah.
  - `level_tiers` = harga bertingkat khusus **level pelanggan** (Member, Reseller, Agen, …): `[{level_id, level, unit, min_quantity, price}]`. `unit` selalu terisi (nama satuan dasar bila untuk satuan dasar). Kunci terpisah supaya aplikasi lama yang hanya membaca `tiers` tidak memberi harga level ke semua pembeli.
  - Pelanggan di `customers.items[]`: `level_id` (int atau `null`) + `level` (nama level atau `null`). Pelanggan yang dibuat di HP (offline) tanpa level sampai tarikan berikutnya membawa datanya. Level pelanggan diubah (mis. ganti nama) → barang yang punya harga level itu dan pelanggan level itu ikut terkirim ulang di tarikan `since`.
  - **Aturan harga** (sama persis dengan `ProductService::priceFor($unit, $qty, $levelId)` dan kasir web; dicek oleh `test/fixtures/cart_parity.json` › `level_prices`): satuan dicocokkan tanpa beda huruf besar/kecil dan spasi di ujung. Harga umum = tingkat `tiers` satuan itu dengan `min_quantity` tertinggi yang ≤ jumlah, atau harga satuan bila tidak ada. Bila pelanggan keranjang punya `level_id`, tingkat `level_tiers` level itu (satuan sama, `min_quantity` tertinggi yang ≤ jumlah) dipakai **hanya bila lebih murah** dari harga umum — pelanggan level tidak pernah membayar lebih mahal dari pembeli umum. Harga dihitung ulang saat barang ditambah, jumlah/satuan diubah, dan saat pelanggan dipilih/diganti/dihapus; baris dengan harga manual tidak diubah. HP mengirim `unit_price` hasil hitungan ini di `sync/push`.
  - `addons` (server 2026-11-28, aplikasi ≥ 1.0.8) = add-on yang bisa dipilih kasir: `[{id, name, unit, quantity}]` (`id` = barang add-on, `quantity` = qty add-on dalam satuan dasarnya per 1 satuan dasar barang ini). Add-on tidak menambah harga. Barang ikut terkirim ulang bila add-on-nya diubah atau barang add-on-nya berubah (mis. diganti nama). Kosong/tidak ada = tanpa add-on.
  - **`is_bundle` + `bundle_items`** (server Desember 2026, aplikasi ≥ 1.0.18): paket / bundling. `bundle_items` = `[{product_id, name, quantity, unit, category_id}]` (kosong bila bukan paket; menu resep biasa selalu `[]`, bahannya tidak dicetak). `quantity` = jumlah per 1 satuan **dasar** paket, sudah dalam `unit` yang tampil. `category_id` = kategori barang isi, untuk printer produksi per kategori. Paket ikut terkirim ulang bila isinya / barang isinya berubah. Aturan cetak HP: lihat "List dapur: paket" di §5.
  - Database HP versi 4 (aplikasi 1.0.2) menghapus cursor sinkron sekali, jadi tarikan pertama setelah pembaruan selalu penuh dan mengisi `level_tiers` / `level_id` yang belum tersimpan. Database HP versi 5 (aplikasi 1.0.18) melakukan hal yang sama sekali lagi supaya `is_bundle` / `bundle_items` dan nama gudang terisi.

### `GET /products/{id}/photo?size=thumb`
Foto barang (JPG/PNG/WebP; `size=thumb` = JPEG persegi kecil). Barang perusahaan lain / tanpa foto = 404. Header `ETag` = versi foto, `Cache-Control: private, max-age=86400`.

### `POST /sync/push`
Kirim isi outbox **berurutan**, maksimal **50** item. Setiap item punya `client_uuid` (UUID v4 dari HP) → idempoten.
Server memproses berurutan; gagal di satu item tidak menghentikan item lain. HP dengan akses dicabut masih boleh mengirim penjualan yang **dibuat sebelum** dicabut (`created_at` < waktu cabut).

`cashier_user_id` (di item atau di `data`, aplikasi ≥ 1.0.1, build 2) = kasir yang membuat data itu di tablet bersama. Dipakai (penjualan tercatat atas namanya, hak aksesnya yang dicek) bila orang itu masih anggota perusahaan dan memakai tablet ini (host, atau pernah membukanya dengan PIN — tabel `device_operators`); selain itu tercatat atas nama pemilik token pengirim.

```json
{ "items": [ { "type": "customer", "client_uuid": "…", "data": { … } }, { "type": "sale", "client_uuid": "…", "data": { … } } ] }
```

Jawaban:
```json
{ "results": [ { "client_uuid": "…", "type": "sale", "status": "ok", "invoice_id": 812, "number": "POS-K1/000038", "invoice_status": "paid", "total": "52650.00", "amount_paid": "52650.00", "verification_url": "https://app.infois.id/verify/0d4c…", "warnings": [] } ], "server_time": "…" }
```

| `status` | Arti | Tindakan HP |
|---|---|---|
| `ok` | Tercatat | Hapus dari antrean, simpan `number` final |
| `duplikat` | `client_uuid` sudah pernah diterima; tidak dicatat ulang (berisi data yang sudah ada; `needs_review: true` bila masih ditinjau) | Hapus dari antrean |
| `perlu_ditinjau` | Penjualan **diterima** (draft + masuk "Perlu Ditinjau" di web, pemilik diberi notifikasi) tetapi belum dibukukan: stok kurang tanpa stok otomatis, periode sudah tutup buku, total HP ≠ hitungan server, akun pembayaran tidak ada | Hapus dari antrean, tandai "Perlu ditinjau" |
| `ditolak` | Tidak dicatat: data tidak valid, tidak berhak, bon tanpa pelanggan, HP dicabut sebelum transaksi dibuat. `retry: true` = galat server sementara | Tampilkan pesan; `retry: true` → coba lagi nanti |

#### Item `sale` (penjualan kasir)
```json
{
  "client_uuid": "0d4c6a8e-…",
  "number": "POS-K1/000038", "number_seq": 38,
  "date": "2026-10-07", "created_at": "2026-10-07T03:12:44Z",
  "shift_client_uuid": "a1b2…",
  "customer_id": null, "customer_client_uuid": null,
  "notes": "Antar ke lantai 2",
  "order_type": "take_away", "order_label": "Meja 5",
  "delivery_address": null,
  "total": "52650.00",
  "items": [
    { "product_id": 1, "description": "Kopi susu", "quantity": "2.000000", "unit": "gelas", "unit_price": "18000.00", "discount_percent": "0.00", "tax_rate": "0.00", "note": "tanpa gula" },
    { "product_id": 2, "description": "Roti bakar", "quantity": "1.000000", "unit": "pcs", "unit_price": "15000.00", "discount_percent": "0.00", "tax_rate": "11.00" },
    { "product_id": null, "description": "Ongkos kirim", "quantity": "1.000000", "unit": null, "unit_price": "10000.00", "discount_percent": "0.00", "tax_rate": "0.00", "charge": true }
  ],
  "payments": [
    { "client_uuid": "9f1e…", "method": "cash", "amount": "52650.00", "account_id": 21, "tendered": "60000.00" }
  ]
}
```
- Tanpa pelanggan → "Pelanggan Umum". `customer_client_uuid` = pelanggan baru dari HP (item `customer` dikirim lebih dulu di antrean yang sama).
- **Data pesanan** (opsional): `notes` = catatan pesanan (maks. 1000), `order_type` = `dine_in` | `take_away` | `delivery` (lainnya → `ditolak`), `order_label` = meja (maks. 40; aplikasi ≥ 1.0.2 memilihnya dari `tenant.pos_tables` bila ada), `queue_number` = nomor antrian (string ≤ 10, aplikasi ≥ 1.0.2: 6 angka "000012", per HP, mulai lagi dari 000001 setiap tengah malam waktu HP; diberi sekali per pesanan saat Simpan, Cetak list, atau bayar, hanya saat `tenant.pos_dining`; tercetak "ANTRIAN 000012" besar di list dan "Antrian 000012" di struk & tagihan), `items[].note` = catatan barang (maks. 200), `items[].addons` = add-on pilihan kasir (maks. 20): `[{product_id, name, quantity}]` (server 2026-11-28; `quantity` boleh kosong = dari pengaturan add-on barang, lalu 1). Server mengurangi stok add-on seperti komposisi (qty baris × satuan × `quantity`; add-on resep diurai ke bahannya), HPP-nya ikut, harga baris tetap. Add-on yang tidak ada lagi di katalog tetap tercatat namanya dengan peringatan, tanpa mengurangi stok. Disimpan di `invoice_items.addons`, tercetak `+ Sambal hijau, Saus` di bawah barang, dan di catatan invoice `- Box nasi ayam: pedas · Add-on: Sambal hijau, Saus`. Disimpan di `invoices.order_type`, `invoices.order_label`, `invoice_items.note`; `invoices.notes` berisi ringkasan yang tampil di web/PDF dan di `records/sales/{id}(/receipt).notes`: `Pesanan: Bawa pulang · Meja 5` ⏎ `Catatan: Antar ke lantai 2` ⏎ `- Kopi susu: tanpa gula` (tanpa jenis/meja: hanya catatan apa adanya).
- **Alamat pengiriman** (aplikasi ≥ 1.0.2, build 3): `delivery_address` (maks. 500, dirapikan; `null`/tidak dikirim bila kosong) hanya dikirim bila barang dikirim — jenis pesanan `delivery` (Pesan antar, hanya saat `tenant.pos_dining`) atau ada biaya tambahan yang namanya cocok `/kirim|antar|ongkir|ekspedisi/i` (sama dengan `needsDelivery` kasir web). Server menyimpannya di nota. Di HP tersimpan di keranjang & pesanan tersimpan (`delivery_address`); isian awal = alamat pelanggan (`customers.items[].address` dari `sync/pull`). Struk, tagihan, dan List pesanan mencetak blok `Kirim ke:` + alamat setelah jenis pesanan / baris pelanggan.
- **Booking** (aplikasi ≥ 1.0.11): `booking_id` (int) bila nota dibuat lewat "Bayar di kasir". Server menautkan nota, menandai booking Selesai, dan memakai DP booking bila pelanggan nota = pelanggan DP; HP mengirim `payments` = total − DP (sisa 0 → `payments: []`). Pelanggan diganti di HP = DP tidak dikurangkan, `booking_id` tetap dikirim. Tanpa booking: kunci tidak dikirim.
- **Bon**: `payments: []` (wajib pelanggan). **Campuran**: dua pembayaran `cash` + `transfer`. `method` = `cash` | `transfer` | `qris`. **QRIS** (aplikasi ≥ 1.0.2, build 3, online saja): satu pembayaran `{ "client_uuid", "method": "qris", "amount": <total>, "account_id": <default_cash_id>, "qris_payment_id": <id dari /pos/qris> }`; server memakai akun Kas QRIS dari pengaturan QRIS (bukan `account_id`) dan **menolak** (`ditolak`) bila QR belum dibayar, nominalnya beda, atau QR sudah dipakai nota lain. HP mengirim penjualan QRIS langsung setelah QR dibayar (menunggu jawaban paling lama 15 detik); ditolak = keranjang & QR yang sudah dibayar tetap di layar Bayar dengan pesan server, "Simpan penjualan" mengirim ulang penjualan yang sama (`client_uuid` sama).
- `discount_percent` = diskon efektif per baris (diskon barang digabung diskon nota di HP, 2 desimal). `total` dipakai untuk cek paritas; beda → `perlu_ditinjau`.
- **Biaya tambahan** (aplikasi ≥ 1.0.2, build 3): ongkos kirim, biaya layanan, dll. dikirim setelah baris barang sebagai `items[]` dengan `"charge": true`, `product_id: null`, `unit: null`, `quantity: "1.000000"`, `unit_price` = nominal, `discount_percent: "0.00"`, `tax_rate: "0.00"` (diskon nota tidak berlaku untuk biaya). Server membukukan baris `charge` ke Pendapatan Jasa; server lama mengabaikan tandanya (baris tanpa barang biasa). `total` = barang (dengan diskon nota & pajak) + biaya. Di HP biaya disimpan di keranjang & pesanan tersimpan sebagai `charges: [{key, name, amount}]` (JSON lama tanpa kunci = tanpa biaya). Struk lunas menampilkan biaya sebagai baris biasa; **List pesanan** (dulu "Pesanan dapur") tidak memuat biaya.
- **Cetak sebelum dibayar** (HP, offline, printer Bluetooth): **Cetak tagihan** (tampilan struk berjudul TAGIHAN, "Bukan bukti pembayaran", No = nama pesanan tersimpan atau `-`, Sisa tagihan = total, cap BELUM DIBAYAR) dan **Cetak list** (list pesanan tanpa harga & biaya, No = nama pesanan tersimpan atau "Belum dibayar"). Tidak ada yang dicatat atau dikirim ke server.
- Harga di struk yang dipakai (harga server yang berubah saat offline tidak menimpa). Barang nonaktif/terhapus tetap diterima dengan `warnings`.
- Nomor: dipakai bila `number_seq` ada di jatah HP dan belum terpakai; bila tidak, server memberi nomor baru (+ `warnings`). `number_blocks[].last_used` di `sync/pull` adalah nomor terakhir yang sudah dipakai menurut server; HP memajukan penghitung lokalnya ke angka ini (pasang ulang aplikasi tidak mengulang nomor).
- `warnings` (array string, bisa kosong) ikut di jawaban `ok`: barang nonaktif/terhapus, nomor diganti server, tanggal HP di masa depan. HP menampilkannya sebagai catatan nota.
- Server: draft invoice (`source = pos`, `device_id`, `pos_shift_id`, `client_uuid`) → `InvoiceService::issue()` (stok, HPP, komposisi, stok otomatis, jurnal, verifikasi) → `recordPayment()` per pembayaran. Tidak ada baris buku besar yang ditulis langsung.
- Permission: `Create:Invoice` + `issue-invoice`; dengan pembayaran juga `record-payment`.

#### Item `customer`
```json
{ "client_uuid": "c7…", "name": "Pak Budi", "phone": "0812…", "email": null, "address": null }
```
→ `{ "status": "ok", "customer_id": 99 }`. Permission `Create:Customer`.

#### Item `shift_open` / `shift_close`
```json
{ "client_uuid": "a1b2…", "opened_at": "2026-10-07T01:00:00Z", "opening_cash": "100000" }
{ "shift_client_uuid": "a1b2…", "closed_at": "2026-10-07T10:00:00Z", "closing_cash": "119000", "notes": "Laci diserahkan ke Bu Sari" }
```
`notes` opsional (maks. 500 huruf, aplikasi ≥ 1.0.5): catatan tutup kasir, disimpan di shift dan tercetak di laporan.
`shift_close` → `{ "status": "ok", "shift": { "id": 4, "expected_cash": "120000.00", "difference": "-1000.00", "summary": { "sales_count": 2, "sales_total": "40000.00", "cash_total": "20000.00", "transfer_total": "20000.00", "unpaid_total": "0.00", "opening_cash": "100000.00", "expected_cash": "120000.00" } } }`.
Uang seharusnya = uang awal + pembayaran tunai penjualan shift itu yang sudah sampai di server.

## 5. Kasir 🏢

### `POST /pos/qris` · `GET /pos/qris/{id}` · `DELETE /pos/qris/{id}` (online saja)
QRIS dinamis untuk total nota (hanya bila `tenant.qris.enabled`; permission `issue-invoice`).
- `POST /pos/qris` `{ "amount": "18000.00" }` → 201 `{ "qris": {…} }`. Galat: 422 `qris_gagal` + `message` (QRIS mati, total bersen, galat DOKU), 403 `tidak_berhak`.
- `GET /pos/qris/{id}` → `{ "qris": {…} }`. Server mengecek DOKU paling sering tiap 3 detik; HP menanyakan tiap 3 detik selama layar Bayar terbuka di pilihan QRIS dan status `pending`.
- `DELETE /pos/qris/{id}` → `{ "qris": {…} }` membatalkan QR yang belum dibayar (HP: "Batalkan QR", pindah cara bayar, atau keluar dari layar Bayar; tanpa menunggu jawaban).
- QR tidak ditemukan → 404 `tidak_ditemukan`.
```json
{ "qris": { "id": 31, "status": "pending", "status_label": "Menunggu pembayaran", "amount": "18000.00",
  "qr_content": "000201010212…", "qr_image": "data:image/png;base64,…", "expires_at": "2026-11-24T07:35:00Z",
  "paid_at": null, "issuer": null, "reference": null, "invoice_id": null } }
```
- `status` = `pending` | `paid` | `expired` | `failed` | `canceled`. `qr_content` & `qr_image` hanya ada selama `pending` (HP menyimpan yang terakhir). `issuer` = bank / e-wallet pembayar ("Pembayaran diterima · GoPay").
- "Cetak QR" (bila `print_on_bill`): tagihan sebelum dibayar + blok "Bayar dengan QRIS" dengan perintah QR ESC/POS (GS ( k, panjang data dua byte) dari `qr_content`, dan "Scan dengan aplikasi bank / e-wallet". Tidak dicatat.
- Laporan shift: `summary.qris_total` (server baru; tidak ada = 0) dan ringkasan shift di HP menampilkan baris "QRIS" bila > 0.

### Booking: `GET/POST /pos/bookings`, `PUT /pos/bookings/{id}`, `POST /pos/bookings/{id}/{check-in|complete|no-show|cancel|deposit|checkout}` (online saja)
Jadwal booking unit (meja, kamar, lapangan, ...) per tanggal (`?date=YYYY-MM-DD` → `{date, today, now, label, units, bookings, access}`), buat/ubah booking (`unit, starts_at, ends_at` "YYYY-MM-DD HH:MM", `customer_id` atau `guest_name` + `guest_phone`, `guests`, `product_service_id`, `quantity`, `notes`; HP selalu mengirim semua kunci, kosong = `null`), ubah status, terima DP (`{amount, method: cash|transfer, account_id?, shift_client_uuid?}`), dan checkout (`{cart, booking}` untuk "Bayar di kasir"). Waktu = jam lokal usaha tanpa zona. 422 isian → pesan di bawah isian (bentrok di `errors.starts_at`); 422 `booking_gagal`, 403 `fitur_terkunci` / `tidak_berhak` → pesan server. DP tunai dengan `shift_client_uuid` kasir yang terbuka juga dicatat di shift HP (`booking_deposits`) dan ikut "Seharusnya di laci" (`booking_deposit_cash` di ringkasan shift HP). Struk dari server bisa memuat pembayaran `method: "deposit"` = "DP booking".

### `GET /pos/settings` (online saja; server Desember 2026, aplikasi ≥ 1.0.18)
Hak sama dengan `PUT` (`menus.pos_settings`); lainnya 403 `tidak_berhak`.
```json
{
  "settings": { "shift_required": true, "dining": false, "drawer_account_id": null, "auto_cash_transfer": false,
                "company_cash_account_id": null, "tables": [], "table_label": "Meja", "stock_warehouse_id": 12 },
  "warehouses": [ { "id": 1, "code": "UTAMA", "name": "Gudang Utama", "is_default": true },
                  { "id": 12, "code": "TOKO", "name": "Gudang Toko", "is_default": false } ],
  "stock_warehouse": { "id": 12, "code": "TOKO", "name": "Gudang Toko", "source": "company" },
  "device_warehouse": { "id": 12, "code": "TOKO", "name": "Gudang Toko", "source": "company" }
}
```
- `settings.stock_warehouse_id`: `null` = gudang utama (gudang tersimpan yang sudah nonaktif juga dilaporkan `null`). `warehouses` = gudang **aktif** saja, gudang utama dulu.
- `stock_warehouse` = gudang kasir perusahaan yang berlaku (`source` `company` | `default`); `device_warehouse` = yang benar-benar dipakai HP ini (`device` | `company` | `default`).
- Aplikasi ≥ 1.0.18 (Akun › Pengaturan kasir, bagian "Untuk semua kasir"): pilihan **Gudang stok kasir** hanya bila gudang aktif ≥ 2; pilihan pertama "Gudang utama ({nama})" = `null`. Teks bantuan: "Stok gudang ini yang tampil di kasir (web & HP), dan penjualan kasir mengurangi stok gudang ini. Bila satu HP perlu gudang lain, atur di web: Tim & Akses › Perangkat › Atur." Bila `device_warehouse.source == "device"`: catatan "HP ini diatur memakai {nama} di Tim & Akses › Perangkat (lebih diutamakan)." 403/404/405 (server lama) atau offline → bagian ini tidak tampil.

### `PUT /pos/settings` (online saja)
Pengaturan kasir untuk **semua kasir** usaha ini, dari Akun › Pengaturan kasir di HP. Hanya bila `menus.pos_settings` (`sync/pull`) = `true` (boleh mengelola perusahaan dan memakai kasir). Body JSON, semua opsional (tidak dikirim = tidak berubah): `{ "dining": false, "shift_required": true, "stock_warehouse_id": 12 }`.
```json
{ "settings": { "shift_required": false, "dining": false, "stock_warehouse_id": 12 }, "warehouses": [ … ], "stock_warehouse": { … }, "device_warehouse": { … } }
```
- Tidak berhak → 403 `tidak_berhak` ("Anda tidak punya hak mengubah pengaturan kasir."). HP menampilkan pesan server apa adanya; offline → "Butuh internet untuk mengubah pengaturan ini. …"; nilai lama tetap.
- `stock_warehouse_id` (server Desember 2026): `null` = gudang utama; bukan gudang aktif perusahaan ini → 422 `errors.stock_warehouse_id` ("Pilih gudang yang aktif di perusahaan ini."), HP menampilkan pesannya. Respons berbentuk sama dengan `GET` (aplikasi lama hanya membaca `settings`).
- Berhasil: HP langsung mengganti `tenant.pos_dining` di data tersimpan (tanpa menunggu sinkron); kasir lain mendapatkannya di tarikan berikutnya. Setelah gudang stok kasir diubah, HP ≥ 1.0.18 langsung menarik data (`products_full: true` membawa stok dari gudang baru). Aplikasi tidak punya pilihan shift wajib.

### List dapur: paket (aplikasi ≥ 1.0.18; cetakan HP, bukan endpoint)
- Di bawah baris paket dicetak isinya, satu per baris: `   - {qty} {unit} {nama}`. `qty` = `bundle_items[].quantity` × jumlah baris × faktor satuan baris (1 dus berfaktor 2 = 2 paket), format angka Indonesia tanpa nol di belakang (`2`, `0,5`). Isi dicetak sebelum add-on (`+ …`) dan catatan (`>> …`).
- Printer produksi per kategori: tiap isi ke printer kategori **isinya** (`bundle_items[].category_id`), di bawah nama paket. Printer yang tidak kebagian isi tidak mencetak paket itu. Isi yang tidak punya printer disebut "Es teh (Paket Hemat)". Paket yang isinya belum ada di HP (data lama) ikut kategori paketnya sendiri.
- Isi diambil dari katalog HP saat mencetak (pesanan tersimpan, draf, dan cetak ulang sama). Struk tidak pernah memuat isi paket.

### `POST /pos/number-blocks`
Jatah nomor nota offline untuk HP ini (permission `issue-invoice`). Body opsional `{ "size": 500 }` (maks. 2000; bawaan env `INFOIS_MOBILE_NUMBER_BLOCK`=500).
```json
{ "block": { "id": 5, "format": "POS-K1/{SEQ:6}", "start": 501, "end": 1000, "last_used": null } }
```
- `{DEVICE}` = kode kasir unik per perusahaan (K1, K2, …). Format diatur di web: Dokumen & Nota › Penomoran › "Nota kasir HP" (wajib `{DEVICE}` + `{SEQ}`; boleh `{YYYY} {YY} {MM} {DD}`, diisi HP dari tanggal penjualan). Bawaan `POS-{DEVICE}/{SEQ:6}`.
- Nomor urut per HP tidak pernah diulang; HP meminta jatah baru saat sisa < 100.

### `POST /pos/shifts`
Buka shift saat online (offline: item `shift_open` di outbox). Idempoten per `client_uuid`.
```json
{ "client_uuid": "a1b2…", "opening_cash": 100000, "opened_at": "2026-10-07T01:00:00Z" }
```
→ 201 `{ "shift": { "id": 4, "client_uuid": "a1b2…", "opened_at": "…", "closed_at": null, "opening_cash": "100000.00", … }, "status": "ok" }` (200 + `"duplikat"` bila sudah ada).

### `PATCH /pos/shifts/{id}/close`
```json
{ "closing_cash": 119000, "closed_at": "2026-10-07T10:00:00Z" }
```
→ `{ "shift": { …, "expected_cash": "120000.00", "difference": "-1000.00", "summary": { … } }, "status": "ok" }`. Shift harus milik HP ini.

**`cash_transfers` pada data shift** (jawaban `POST /pos/shifts`, `PATCH /pos/shifts/{id}/close`, hasil `shift_open` / `shift_close` di `sync/push`, dan `sync/pull.open_shift`; aplikasi ≥ 1.0.2, build 3). Diisi bila Pengaturan Kasir › "Uang tunai kasir" › "Catat uang awal & setoran otomatis" nyala: buka kasir mencatat pindah uang kas usaha → laci senilai uang awal, tutup kasir mencatat setoran laci → kas usaha senilai uang yang dihitung.
```json
"cash_transfers": {
  "float":   { "number": "TRF/2026/0001", "amount": "200000.00", "from": "Kas", "to": "Kas Kasir", "status": "Tercatat" },
  "deposit": { "number": "TRF/2026/0002", "amount": "240000.00", "from": "Kas Kasir", "to": "Kas", "status": "Menunggu persetujuan" },
  "note": "Setoran belum tercatat otomatis: … Catat lewat Kas & Bank › Pindah Uang."
}
```
- `float` / `deposit` / `note` boleh `null`. `status` = "Tercatat" | "Menunggu persetujuan" | "Dibatalkan".
- HP menyimpan data shift server di shift lokal (`server`). Tutup kasir menyimpan di HP lalu menunggu sinkron sebentar (paling lama 8 detik bila online) supaya baris "Uang awal Rp …: Kas → Kas Kasir (TRF/…, tercatat)" / "Setoran Rp …" dan `note` (warna peringatan) tampil dan tercetak di laporan tutup kasir ("Uang awal ke {to}", "Setoran ke {to}" setelah Selisih). Offline / server lama tanpa kunci: tidak ada baris itu.

### `POST /pos/ai-input` (multipart/form-data, online saja)
Input AI kasir: pesanan diketik, diucapkan, atau difoto → barang kasir. Hak sama dengan menu Kasir
(`menus.pos`); setiap pemakaian memakai koin perusahaan (perkiraan ≈0,2–0,5 teks, ≈1 suara, ≈4 foto).
Maks. 10 per menit per pengguna + HP.

| Field | Isi |
|---|---|
| `mode` | `text` \| `voice` \| `photo` |
| `text` | pesanan (mode `text`, maks. 500 huruf), mis. `kopsus 2, nasduk 1` |
| `file` | rekaman (`voice`, m4a/aac/ogg/webm, maks. 2 menit) atau foto (`photo`, JPG/PNG/WEBP) |
| `seconds` | durasi rekaman (petunjuk koin audio) |

→ 200
```json
{
  "items": [{ "product_id": 1, "name": "Kopi Susu", "quantity": "2.000000", "unit": "gelas", "note": "tanpa gula", "said": "kopsus 2 tanpa gula" }],
  "unmatched": [{ "said": "martabak 1", "quantity": "1.000000", "unit": null, "note": null, "suggestions": [{ "id": 7, "name": "Martabak Manis", "unit": "pcs" }] }],
  "heard": "transkrip suara / baris foto, atau null",
  "message": null,
  "coins_used": "0.165", "coins_used_label": "0,2", "coins_left": "49,8"
}
```
`items` hanya barang **aktif** "Tampilkan di POS" dengan nama satuan persis seperti katalog; HP
memasukkannya dengan aturan tambah barang yang sama (harga satuan/grosir). Barang yang tidak ada /
nonaktif di katalog HP diperlakukan sebagai `unmatched`. Galat: 422 `koin_habis`, 429
`terlalu_sering`, 503 `ai_tidak_tersedia`, 422 `tidak_valid`/`katalog_kosong`, 403 `tidak_berhak`.

### `GET /branding/logo`
File logo perusahaan (untuk dicetak hitam-putih di struk). 404 bila tidak ada.

## 6. Asisten AI 🏢

Semua endpoint butuh permission `use-ai-assistant` (menu `ai` di `GET /me`); tanpa itu → 403 `tidak_berhak` ("Anda tidak punya akses Asisten AI di {perusahaan}. Hubungi pemilik usaha."). Aturan sama dengan web: koin ditahan per proses (maks. 25 koin) lalu dipotong sesuai pemakaian, usulan dijalankan lewat `ProposalExecutor` dengan permission pengguna (kasir tidak bisa menyetujui yang tidak boleh ia lakukan di web). Pesan dari HP tercatat dengan `channel: "mobile"`. Pengguna hanya melihat percakapan miliknya sendiri.

| HTTP | `code` | Arti |
|---|---|---|
| 503 | `ai_tidak_tersedia` | AI dimatikan admin / belum dikonfigurasi. `GET /ai/overview` tetap 200 dengan `enabled: false` |
| 403 | `kanal_tidak_termasuk_paket` | Paket perusahaan belum membuka Asisten AI lewat HP (trial selalu web saja; paket berbayar mengikuti pengaturan admin). `message` menyebut paket termurah yang membukanya. Berlaku untuk `POST /ai/messages`, `POST /ai/conversations`, dan `POST /ai/proposals/{id}/approve|reject` (Setujui/Tolak dari web tetap bisa); riwayat (`GET /ai/conversations`, `GET /ai/conversations/{id}`, `GET /ai/runs/{id}`, lampiran), hapus percakapan, dan `PATCH /ai/settings` tetap terbuka. `GET /ai/overview` tetap 200 dengan `enabled: false`, `reason` = kode ini, dan `channels.message` → tampilkan penjelasan, bukan chat |
| 422 | `koin_habis` | Koin tidak cukup ("Koin tidak cukup (tersisa 0 koin). Isi ulang koin di menu Services › Dompet Koin.") → tawarkan buka web |
| 429 | `sedang_diproses` | Masih ada 3 permintaan AI aktif di perusahaan; coba lagi |
| 422 | `file_tidak_didukung` / `file_terlalu_besar` | Lampiran ditolak (pesan menyebut nama file) |
| 422 | `ditolak` | Usulan tidak bisa dicatat (aturan pembukuan / hak akses). Usulan **tetap menunggu**, `proposal.error` berisi alasannya |
| 409 | `sudah_diproses` | Usulan sudah disetujui/ditolak sebelumnya (`proposal` ikut dikirim) |
| 409 | `sedang_diproses` | Hapus percakapan saat ada proses aktif |
| 404 | `tidak_ditemukan` | Percakapan / proses / usulan / lampiran bukan milik pengguna ini |

### `GET /ai/overview`
```json
{
  "enabled": true,
  "reason": null,
  "channels": { "web": true, "telegram": true, "mobile": true, "unlock_plan": null, "message": null },
  "fast_mode": false,
  "teams": [
    { "key": "sales", "name": "Tim Penjualan", "role": "Kasir, pesanan, pengiriman, dan data pelanggan", "tone": "sky", "icon": "shopping-bag", "example": "Kopi susu 3, roti bakar 2, bayar tunai", "locked": false, "unlock_plan": null },
    { "key": "analyst", "name": "Tim Analis", "role": "Laporan, …", "tone": "violet", "icon": "chart-bar", "example": "Berapa untung bulan ini dibanding bulan lalu?", "locked": true, "unlock_plan": "Growth" }
  ],
  "coins": { "used": "4.260", "available": "45.740", "percent": 9, "resets_at": "2026-04-01T00:00:00+07:00" },
  "suggestions": ["Kopi susu 3, roti bakar 2, bayar tunai", "Beli 2 karung gula 350rb dari Toko Makmur, bayar nanti"],
  "pending_proposals": 1,
  "limits": { "max_attachments": 5, "max_upload_kb": 10240, "max_text": 4000 }
}
```
- `teams` = tim yang bisa bekerja untuk pengguna ini (sesuai hak akses, sama dengan web). `tone` ∈ sky, amber, emerald, indigo, violet, rose, teal, orange; `icon` = nama Heroicon outline tanpa awalan. Tim `locked` (belum termasuk paket) tetap ditampilkan dengan gembok + `unlock_plan`.
- `coins`: koin string 3 desimal; `percent` = terpakai ÷ (terpakai + tersedia) untuk bilah pemakaian; `used` = pemakaian bulan ini.
- `suggestions` = contoh perintah tim yang terbuka (chip di layar awal).
- `reason` (saat `enabled: false`): `ai_tidak_tersedia` | `kanal_tidak_termasuk_paket`. `channels` = kanal Asisten AI yang dibuka paket (web selalu `true`); bila `mobile: false`, `unlock_plan` + `message` menjelaskan paket yang membukanya, mis. "Asisten AI lewat aplikasi HP belum termasuk paket trial. Tersedia di paket berbayar mulai paket Starter. Sementara ini, Asisten AI tetap bisa dipakai lewat web." `GET /me` juga mengirim `menus.ai_channel_locked` (menu `ai` tetap mengikuti hak akses).

### `PATCH /ai/settings`
`{ "fast_mode": true }` → `{ "fast_mode": true }`. Mode cepat: penjualan yang barangnya ada di Katalog dan harganya jelas langsung tercatat tanpa Setujui (sama dengan web).

### `GET /ai/conversations?cursor=`
Terbaru dulu, 20 per halaman (cursor pagination).
```json
{
  "data": [ { "id": 12, "title": "jual 2 kopi susu ke pak budi", "channel": "mobile", "preview": "Saya siapkan penjualan 2 kopi susu…", "pending_proposals": 1, "working": false, "last_message_at": "2026-03-10T09:00:05+07:00", "created_at": "…", "updated_at": "…" } ],
  "next_cursor": "eyJsYXN0X21lc3NhZ2VfYXQiOi…"
}
```
`preview` = pesan terakhir (maks. 120 huruf). `working: true` = masih ada proses aktif (tampilkan indikator). `next_cursor: null` = habis. Percakapan web & Telegram pengguna yang sama ikut tampil (`channel`: `web` | `telegram` | `mobile`).

### `POST /ai/conversations`
Membuat percakapan kosong (judul "Percakapan baru"; judul diganti dari pesan pertama). → 201 `{ "conversation": { …ringkasan seperti di daftar… } }`. Opsional: `POST /ai/messages` tanpa `conversation_id` juga membuat percakapan baru.

### `GET /ai/conversations/{id}?after=<message_id>`
Seluruh pesan (tanpa `after`) atau hanya pesan dengan id > `after` (untuk menambah pesan baru setelah polling).
```json
{
  "conversation": { "id": 12, "title": "…", "channel": "mobile", "preview": "…", "pending_proposals": 1, "working": false, "last_message_at": "…", "created_at": "…", "updated_at": "…" },
  "working": false,
  "active_run_id": null,
  "messages": [
    { "id": 40, "conversation_id": 12, "run_id": 7, "role": "user", "content": "jual 2 kopi susu ke pak budi", "failed": false, "coins": null, "teams": [], "run_status": "completed", "created_at": "…",
      "attachments": [ { "index": 0, "name": "nota.jpg", "mime": "image/jpeg", "size": 48213, "kind": "image", "seconds": null, "transcript": null, "url": "https://…/api/v1/ai/attachments/40/0" } ],
      "proposals": [] },
    { "id": 41, "conversation_id": 12, "run_id": 7, "role": "assistant", "content": "Saya siapkan penjualan…", "failed": false, "coins": "4.260",
      "teams": [ { "key": "sales", "name": "Tim Penjualan", "tone": "sky" } ], "run_status": "completed", "created_at": "…",
      "attachments": [], "proposals": [ { …lihat Usulan… } ] }
  ]
}
```
- `attachments[].kind`: `image` | `audio` (voice note, `seconds` + `transcript` hasil transkripsi) | `pdf` | `sheet` (xlsx/csv; file `text/plain` juga dianggap CSV) | `report` (file laporan buatan AI, mis. PDF/Excel laba rugi). `url` diunduh dengan header yang sama (token + `X-Tenant`); hanya pemilik percakapan (anggota lain 404). HP memakai bagian setelah `/api/v1/` dari `url` relatif terhadap server yang dipakainya, jadi `APP_URL` yang berbeda tidak masalah. Gambar/PDF/audio dikirim `inline`, lainnya `attachment`.
- `teams` = tim yang menjawab (untuk avatar & nama di bubble). `failed: true` = proses gagal, koin tidak terpakai.
- `content` pesan asisten = Markdown sederhana (**tebal**, _miring_, daftar `- `, judul `#`); render dengan `flutter_markdown` atau sejenisnya.
- `run_status`: `queued` | `running` | `completed` | `failed` (dari proses pesan itu; juga terisi pada `assistant_message` di `GET /ai/runs/{id}`).

### `DELETE /ai/conversations/{id}`
→ `{ "ok": true }` (pesan, proses, usulan, **dan file lampiran di disk** — foto nota, voice note, PDF/Excel, laporan — ikut terhapus; dokumen yang sudah tercatat tetap ada). 409 `sedang_diproses` bila ada proses aktif.

### `POST /ai/messages` (multipart/form-data)
| Field | Aturan |
|---|---|
| `conversation_id` | opsional; kosong = percakapan baru (judul dari teks / nama lampiran) |
| `text` | opsional, maks. 4000; **wajib bila tanpa lampiran** |
| `attachments[]` | opsional, maks. **5** file, masing-masing maks. `limits.max_upload_kb` (bawaan 10 MB → 422 `file_terlalu_besar`). Foto `jpg/png/webp`, voice note `m4a/aac/ogg/mp3/wav/webm`, `pdf`, `xlsx/csv`. Jenis dicek dari **isi** file; nama `.csv`/`.xlsx` hanya menolong bila isinya memang teks/arsip zip (file biner lain → 422 `file_tidak_didukung`). Semua file diperiksa dan koin dicek **sebelum** ada yang disimpan: permintaan yang ditolak tidak meninggalkan file. |
| `durations[i]` | opsional, detik (1–600) untuk lampiran ke-`i` yang berupa voice note. Hanya **petunjuk**: server menagih koin audio minimal `ceil(ukuran_file / 32000)` detik (±256 kbps), jadi durasi yang terlalu pendek tidak mengurangi tagihan; tanpa durasi dipakai perkiraan `ukuran / 16000`. |

→ 201
```json
{ "conversation_id": 12, "message_id": 40, "run_id": 7, "status": "queued" }
```
Proses berjalan di antrean server; HP **polling `GET /ai/runs/{run_id}` tiap ~2 detik** sampai `done: true`, lalu tambahkan `assistant_message` ke layar (atau tarik `GET /ai/conversations/{id}?after=<id pesan terakhir>`). Galat: 422 validasi (`errors.text`, `errors.attachments`), 422 `koin_habis`, 429 `sedang_diproses`, 503 `ai_tidak_tersedia`, 404 `tidak_ditemukan` (conversation_id bukan milik pengguna).

### `GET /ai/runs/{id}`
```json
{
  "id": 7, "conversation_id": 12, "status": "completed", "done": true, "error": null, "coins_charged": "4.260",
  "assistant_message": { …pesan asisten seperti di atas, proposals disematkan… },
  "proposals": [ { …Usulan… } ],
  "started_at": "…", "finished_at": "…"
}
```
`status`: `queued` → `running` → `completed` | `failed`. Saat `failed`, `error` berisi alasan teknis dan `assistant_message.content` berisi pesan ramah untuk pengguna (koin tidak dipotong). Proses yang menggantung > 10 menit otomatis gagal ("Koin Anda tidak terpakai. Silakan kirim ulang.").

### Usulan (`proposals[]`)
```json
{
  "id": 3, "conversation_id": 12, "run_id": 7, "type": "sale", "title": "Penjualan ke Pak Budi · Rp 30.000",
  "status": "pending", "status_label": "Menunggu persetujuan",
  "editable": true, "editable_fields": ["contact", "date", "items", "paid", "payment_method", "cash_account_id"],
  "payload": { "customer_id": 5, "customer_name": null, "date": "2026-03-10", "paid": false, "payment_method": null, "cash_account_id": null, "due_days": 14,
               "items": [ { "product_id": 10, "description": "Kopi susu", "quantity": "2.000000", "unit": "pcs", "unit_factor": "1.000000", "unit_price": "15000.00", "discount_percent": "0.00", "tax_rate": "0.00", "total": "30000.00" } ] },
  "preview": { "contact": "Pak Budi", "new_contact": false, "lines": [ { …sama dengan items… } ], "totals": { "subtotal": "30000.00", "tax_total": "0.00", "total": "30000.00" }, "payment": "Belum dibayar, ditagih ke pelanggan nanti", "warnings": [] },
  "proof_files": ["nota.jpg"], "mockup_files": [],
  "error": null, "result_label": null, "result_message": null, "result_details": [], "result_url": null, "print_links": [],
  "decided_at": null, "created_at": "…"
}
```
- `proof_files` (hanya saat `pending`): nama foto/PDF dari chat yang **akan dilampirkan** sebagai bukti transaksi saat disetujui → aplikasi menampilkan "Bukti: nota.jpg akan dilampirkan". `mockup_files` (hanya `sales_order` yang `pending`): desain yang **akan ditambahkan** sebagai mockup pesanan → "Mockup: desain.png akan ditambahkan".
- `result_message` + `result_details` (setelah diputuskan; `null`/`[]` saat `pending`): kalimat hasil dan rinciannya, sama dengan balasan Setujui/Tolak (mis. "Penjualan INV-0012 untuk Toko A berhasil dicatat sebesar Rp 1.500.000 · lunas." + `["Kas bertambah Rp 1.500.000 · saldo Rp 7.250.000", "📎 2 bukti transaksi dilampirkan"]`). Aplikasi menampilkannya di kartu usulan yang sudah tercatat/ditolak.
- `status`: `pending` (Menunggu persetujuan) | `executed` (Tercatat) | `rejected` (Ditolak) | `failed` (Gagal). Setelah `executed`: `result_label` ("INV-0001 · Rp 30.000, lunas"), `result_url` (halaman web dokumen, bisa null), `print_links` `[ { "label": "Cetak invoice", "url": "…" }, { "label": "Cetak nota termal", "url": "…" } ]` untuk invoice yang sudah terbit.
- `type` dan isi `preview` yang perlu ditampilkan (sama dengan kartu di web):

| `type` | Tampilkan dari `preview` |
|---|---|
| `sale`, `sales_order`, `purchase` | `contact` (+ badge "baru" bila `new_contact`), `payload.date`, tabel `lines[]` (`description`, `quantity`, `unit`, `unit_price`, `total`, `account_label` untuk pembelian), `totals.tax_total`, `totals.total`, `payment` |
| `payment` | `document`, `contact`, `balance_before`, `amount`, `payment`, `currency` |
| `journal` (`payload.kind = cash` = uang masuk/keluar) | `journal[]` (`account`, `debit`, `credit`) — cukup judul + nominal untuk orang awam |
| `products` | `count`, `new` + `payload.items[]` (`name`, `type`, `unit`, `sale_price`, `cost_price`, `opening_stock`) |
| `delivery` | `order`, `contact`, `payload.lines[]` (`sales_order_item_id`, `description`, `remaining`, `unit`, `quantity`) |
| `production` | `materials[]` (`name`, `quantity`, `unit`, `stock`), `costs[]` |
| lainnya (`product_update`, `settings`, `void`, `collection`, `stock_opname`, …) | daftar `changes[]` |
| semua | `warnings[]` (kuning), `error` (merah, bila gagal dicatat) |

### `POST /ai/proposals/{id}/approve`
Body opsional `{ "edits": { … } }` — isian formulir yang diubah pengguna, hanya key di `editable_fields` (sama persis dengan formulir web; kosong = pakai usulan AI apa adanya):

| Jenis | `edits` |
|---|---|
| `sale`, `purchase` | `contact` (nama pelanggan/pemasok, teks), `date` (`YYYY-MM-DD`), `items[]` (`product_id`, `description`, `quantity`, `unit`, `unit_price`, `discount_percent`, `tax_rate`; pembelian: `account_id`), `paid` (`"1"`/`"0"`), `payment_method` (`cash` \| `qris` \| `transfer`; pembelian tanpa `qris`), `cash_account_id` (akun kas/bank dari `sync/pull.accounts`) |
| `sales_order` | `contact`, `date`, `delivery_date`, `items[]` |
| `payment` | `amount`, `cash_account_id`, `date` |
| `journal` (kas) | `amount`, `description`, `date`, `cash_account_id` |
| `products` | `items[]` (`name`, `type` `product`\|`service`, `unit`, `sku`, `sale_price`, `cost_price`, `opening_stock`, `units[]`, `recipe[]`, `tiers[]`) |
| `delivery` | `lines[]` (`sales_order_item_id`, `quantity`) |

→ 200 `{ "proposal": { …status executed… }, "message": "Penjualan INV-0001 untuk Pak Budi berhasil dicatat sebesar Rp 30.000 · lunas.", "details": ["Kas bertambah Rp 30.000 · saldo Rp 1.230.000", "📎 2 bukti transaksi dilampirkan"] }` — `message` = kalimat utama, `details` = baris rincian (dampak kas/bank, bukti/mockup yang dilampirkan). Aplikasi menampilkan keduanya di snackbar dan di kartu usulan.
Gagal dicatat → 422 `{ "message": "Gagal dicatat: Harga \"Kopi susu\" belum diisi.", "reason": "Harga \"Kopi susu\" belum diisi.", "details": [], "code": "ditolak", "proposal": { …tetap pending, error = reason… } }`.
Penjualan wajib memakai barang Katalog (`items[].product_id`); tanpa itu → 422 `ditolak` "… belum ada di Katalog Barang". 422 `ditolak` juga untuk hak akses ("Anda tidak punya hak menginput tagihan pemasok."), harga/nominal kosong, stok kurang, periode tutup buku — usulan tetap `pending` dengan `proposal.error` supaya pengguna memperbaiki lalu mencoba lagi. 409 `sudah_diproses` bila sudah diputuskan.

### `POST /ai/proposals/{id}/reject`
→ `{ "proposal": { …status rejected… }, "message": "…", "details": [] }`. Usulan `failed` juga boleh ditolak (= "Abaikan").

### `GET /ai/attachments/{message_id}/{index}`
File lampiran pesan (lihat `attachments[].url`). Header token + `X-Tenant`; 404 bila bukan pemilik percakapan. `Cache-Control: private, max-age=86400`.

## 7. Laporan 🏢

Semua endpoint butuh permission `view-reports` (menu `reports` di `GET /me`); tanpa itu → 403 `tidak_berhak` ("Anda tidak punya akses laporan di {perusahaan}. Hubungi pemilik usaha."). Kasir dari template "Kasir" **tidak** punya hak ini. Setiap angka dihitung oleh service laporan web (`SalesReportService`, `ReportService`, cache `ReportCache`), jadi **sama persis dengan laporan web untuk periode yang sama**: invoice terbit saja (draft & batal tidak dihitung), per tanggal invoice, Rupiah, HPP dari mutasi stok. Kode: `ReportController`, `app/Services/Mobile/MobileReportPeriod.php`, `MobileSalesReportService.php`, `MobileReportService.php`; tes `tests/Feature/Mobile/MobileReportsTest.php`.

**Periode** (query, semua laporan berperiode; default `bulan_ini`):

| `period` | Rentang |
|---|---|
| `hari_ini`, `kemarin` | satu hari |
| `minggu_ini` | Senin s.d. Minggu pekan ini |
| `bulan_ini` (default), `bulan_lalu` | bulan kalender penuh (sama dengan preset web) |
| `30_hari` | 30 hari terakhir termasuk hari ini |
| `custom` + `from`,`to` (`YYYY-MM-DD`) | maks. **366 hari** (termasuk kedua ujung); `from`+`to` tanpa `period` juga dianggap custom; `from` tanpa `to` (atau sebaliknya) → 422 `errors.to`/`errors.from` |

Jawaban selalu membawa `"period": { "preset": "bulan_ini", "from": "2026-10-01", "to": "2026-10-31", "days": 31, "label": "Bulan ini" }` (label custom: `"1 Okt 2026 – 9 Okt 2026"`).

**Filter opsional** (laporan penjualan): `warehouse_id`, `device_id` (HP kasir), `user_id` (pembuat nota/kasir). Dikembalikan apa adanya di `"filters": { "warehouse_id": null, "device_id": 2, "user_id": null }`. Id asing → angka nol, bukan galat.

**Daftar peringkat** (`by-product`, `by-customer`, `by-cashier`, `by-device`, `receivables`, `payables`): `limit` (default 20, maks. 100) + `cursor` (dari `next_cursor`; `null` = habis), plus `total_rows`/`totals.parties` = jumlah seluruh baris. Persen (`share`, `margin`, `gross_margin`) = string 1 desimal dengan titik, mis. `"42.5"` (web menampilkan koma).

**PDF** (`format=pdf`, semua endpoint laporan termasuk `overview` dan `shifts/{id}`): jawaban `application/pdf` (`Content-Disposition: attachment`) berformat resmi seperti unduhan PDF di menu Laporan web (kop perusahaan, judul, periode, filter, nomor halaman), dengan periode/filter/`as_of` yang sama dan **semua baris** (tanpa `limit`/`cursor`; shift maks. 500). Laba rugi, arus kas, dan umur piutang/hutang memakai dokumen laporan web; laporan penjualan & shift dari `MobileReportDocuments`. Hak akses & validasi sama dengan JSON-nya. HP: tombol PDF di bilah atas setiap laporan rinci dan di tab Laporan (ringkasan penjualan & ringkasan usaha), diunduh lewat `downloadAndOffer` (Download + Buka/Bagikan). Server lama tanpa dukungan ini menjawab JSON (file tidak bisa dibuka) — rilis HP setelah server di-deploy.

| HTTP | `code` | Arti |
|---|---|---|
| 422 | — | Validasi (`errors.period`, `errors.from`, `errors.to`, `errors.limit`, `errors.as_of`, `errors.device_id`, …) |
| 422 | `periode_terlalu_panjang` | Rentang custom > 366 hari ("Rentang tanggal maksimal 366 hari. Persempit periodenya.") |
| 422 | `cursor_tidak_valid` | `cursor` rusak/diubah (juga `GET /reports/shifts`) → muat ulang dari awal |
| 404 | `tidak_ditemukan` | Shift bukan milik perusahaan ini |

### `GET /reports/overview`
Ubin beranda Laporan dalam satu panggilan (tanpa parameter).
```json
{
  "today":     { "date": "2026-10-09", "count": 63, "total": "8342382.50", "net": "7716950.00", "average": "132418.77", "gross_profit": "4674551.73", "margin": "60.5", "paid": "6639245.00", "outstanding": "1703137.50" },
  "yesterday": { "date": "2026-10-08", "count": 0, "total": "0.00", "net": "0.00", "average": "0.00", "gross_profit": "0.00", "margin": "0", "paid": "0.00", "outstanding": "0.00" },
  "month":     { "from": "2026-10-01", "to": "2026-10-31", "label": "Oktober 2026", "count": 84, "total": "142023242.50", "net": "…", "average": "…", "gross_profit": "…", "margin": "65.9", "paid": "…", "outstanding": "…" },
  "cash_balance": "1341050148.00",
  "receivables": { "outstanding_total": "62157067.50", "outstanding_count": 25, "overdue_total": "13677420.00", "overdue_count": 3 },
  "payables":    { "outstanding_total": "57526299.00", "outstanding_count": 9, "overdue_total": "3273150.00", "overdue_count": 1 },
  "stock": { "low_count": 5, "empty_count": 1 },
  "sparkline": [ { "date": "2026-09-26", "total": "0.00", "count": 0 }, "… 14 hari, terakhir = hari ini" ],
  "generated_at": "2026-10-09T15:02:11+07:00"
}
```
- `total` = omzet (total ditagih termasuk PPN), `net` = penjualan bersih (DPP), `average` = rata-rata per nota, `gross_profit` = laba kotor (net − HPP), `margin` = laba kotor ÷ net.
- `cash_balance` = saldo semua akun kas & bank dari buku besar per hari ini. `receivables`/`payables` = invoice/tagihan pemasok terbuka; `overdue_*` = lewat jatuh tempo. `stock.low_count` = barang stok > 0 tapi ≤ stok minimum (sama dengan widget web "Stok menipis"); `empty_count` = stok ≤ 0. `low_count + empty_count` = isi daftar `GET /records/stock?low=1` (ubin HP "Stok menipis/habis").
- Perusahaan baru/kosong menjawab 200 dengan angka nol.

### `GET /reports/sales/summary?period=&from=&to=&warehouse_id=&device_id=&user_id=`
```json
{
  "period": { "preset": "hari_ini", "from": "2026-10-09", "to": "2026-10-09", "days": 1, "label": "Hari ini" },
  "filters": { "warehouse_id": null, "device_id": null, "user_id": null },
  "totals": { "count": 63, "gross": "7811000.00", "discount": "94050.00", "net": "7716950.00", "tax": "625432.50", "total": "8342382.50", "paid": "6639245.00", "outstanding": "1703137.50", "cogs": "3042398.27", "gross_profit": "4674551.73", "margin": "60.5", "average": "132418.77", "customers": 8, "returns": "0.00", "unpaid_count": 9 },
  "series": { "unit": "hour", "points": [ { "key": "00", "label": "00:00", "count": 0, "net": "0.00", "total": "0.00" }, "… 24 jam" ] },
  "payments": [
    { "method": "cash", "label": "Tunai", "count": 50, "total": "5200145.00" },
    { "method": "transfer", "label": "Transfer bank", "count": 9, "total": "1439100.00" },
    { "method": "bon", "label": "Belum dibayar", "count": 9, "total": "1703137.50" }
  ]
}
```
- `totals` = `SalesReportService::summary` (`gross` sebelum diskon, `returns` = retur/nota kredit periode itu). `unpaid_count` = nota yang masih punya sisa.
- `series.unit` = `"hour"` (24 titik, `key` `"00"`–`"23"`) bila periodenya satu hari, selain itu `"day"` (satu titik per tanggal, `key` `YYYY-MM-DD`, `label` `"9 Okt"`); titik kosong tetap dikirim. Jam = waktu terbit di server (penjualan offline mengikuti jam sinkron).
- `payments` = uang yang diterima untuk nota periode ini per metode (`cash`, `transfer` selalu ada; `qris`, `giro`, `other` hanya bila terpakai), ditutup baris `bon` = sisa belum dibayar (`totals.outstanding`). `count` = jumlah **nota** yang dibayar (sebagian/penuh) dengan metode itu (satu nota bisa terhitung di dua metode); untuk `bon` = `unpaid_count`.

### `GET /reports/sales/by-product`, `/by-customer`, `/by-cashier`, `/by-device` (+ periode, filter, `limit`, `cursor`)
Peringkat berdasarkan penjualan bersih (`net`) terbesar. Bentuk umum:
```json
{ "period": {…}, "filters": {…}, "totals": { "count": 84, "net": "…", "tax": "…", "total": "…", "discount": "…", "cogs": "…", "gross_profit": "…", "margin": "65.9", … }, "total_rows": 21, "data": [ … ], "next_cursor": "eyJvZmZzZXQiOjIwfQ" }
```
`totals` per laporan: `by-customer`/`by-cashier`/`by-device` = kunci total web (`count`, `gross`, `discount`, `net`, `tax`, `total`, `paid`, `outstanding`, `cogs`, `gross_profit`, `margin`). `by-product` hanya `{ "net", "tax", "total", "discount", "cogs", "gross_profit", "margin" }` (`margin` = laba kotor ÷ net, ditambahkan API; web tidak menampilkannya di laporan per barang).
| Laporan | Baris `data[]` |
|---|---|
| `by-product` | `{ "id": 67, "name": "Kopi Susu Senja", "sku": "MNU-KSS", "type": "Barang", "unit": "gelas", "quantity": "900.000000", "lines": 15, "gross", "discount", "net", "tax", "total", "cogs", "average_price": "29000.00", "gross_profit", "share": "18.8" }` — `id` null & `type` "Tanpa katalog" untuk baris bebas; `quantity` dalam satuan dasar |
| `by-customer` | `{ "id": 17, "name": "Pelanggan Umum · Outlet Kemang", "count": 8, "gross", "discount", "net", "tax", "total", "paid", "outstanding", "cogs", "gross_profit", "margin": "69.7", "share": "43.1" }` — `outstanding` = piutang dari nota periode ini |
| `by-cashier` | sama dengan by-customer, `id` = user id pembuat nota, `name` = nama pengguna ("Tanpa pengguna" bila kosong) |
| `by-device` | sama + `code` (kode kasir, mis. `"K2"`); `name` = `"K2 · HP Rani"`; nota dari web dikumpulkan di satu baris `{ "id": null, "code": null, "name": "Web / tanpa HP" }` |

### `GET /reports/sales/by-hour` (+ periode, filter)
Selalu 24 baris urut jam 0–23 (bukan peringkat; `next_cursor` selalu `null`) untuk melihat jam ramai.
```json
{ "period": {…}, "filters": {…}, "totals": {…}, "peak_hour": 21, "data": [ { "hour": 0, "label": "00:00", "count": 0, "gross": "0.00", "discount": "0.00", "net": "0.00", "tax": "0.00", "total": "0.00", "paid": "0.00", "outstanding": "0.00", "cogs": "0.00", "gross_profit": "0.00", "margin": "0", "share": "0.0" }, "…" ], "next_cursor": null }
```
`peak_hour` = jam dengan `net` terbesar (`null` bila tidak ada penjualan).

### `GET /reports/receivables?as_of=&limit=&cursor=` dan `GET /reports/payables?…`
Umur piutang (invoice pelanggan) / hutang (tagihan pemasok) per tanggal `as_of` (default hari ini), dari `ReportService::receivablesAging` / `payablesAging`. Pihak diurutkan dari saldo terbesar.
```json
{
  "as_of": "2026-10-09",
  "buckets": [ { "key": "current", "label": "Belum jatuh tempo", "total": "48479647.50" }, { "key": "d1_30", "label": "1-30 hari", "total": "13677420.00" }, { "key": "d31_60", "label": "31-60 hari", "total": "0.00" }, { "key": "d61_90", "label": "61-90 hari", "total": "0.00" }, { "key": "over_90", "label": "> 90 hari", "total": "0.00" } ],
  "totals": { "current": "48479647.50", "d1_30": "13677420.00", "d31_60": "0.00", "d61_90": "0.00", "over_90": "0.00", "total": "62157067.50", "overdue": "13677420.00", "parties": 12 },
  "data": [ { "party_id": 23, "party": "Hotel Taman Cendana", "document_count": 6, "current": "11583597.50", "d1_30": "10347420.00", "d31_60": "0.00", "d61_90": "0.00", "over_90": "0.00", "total": "21931017.50", "overdue": "10347420.00" } ],
  "next_cursor": null
}
```
`overdue` = `total − current`. `party_id` = id pelanggan (receivables) / pemasok (payables).

### `GET /reports/profit-loss?period=…` dan `GET /reports/cash-flow?period=…`
Dari buku besar (`ReportService::profitAndLoss` / `cashFlow`), tanpa filter HP/kasir.
```json
{ "period": {…}, "revenue": "138765950.00", "cogs": "47258061.36", "gross_profit": "91507888.64", "gross_margin": "65.9", "operating_expense": "11356500.00", "operating_income": "80151388.64", "other_revenue": "0.00", "other_expense": "0.00", "total_revenue": "138765950.00", "total_expense": "58614561.36", "net_income": "80151388.64", "net_margin": "57.7",
  "sections": [ { "key": "operating_revenue", "label": "Pendapatan Usaha", "total": "138765950.00", "rows": [ { "code": "4-1000", "name": "Penjualan Menu Outlet", "amount": "109154200.00" } ] }, { "key": "cogs", … }, { "key": "operating_expense", … }, { "key": "other_revenue", … }, { "key": "other_expense", … } ] }
```
```json
{ "period": {…}, "opening": "1268150609.00", "net_change": "72899539.00", "closing": "1341050148.00",
  "categories": [ { "key": "operating", "label": "Aktivitas Operasi", "total": "72899539.00", "rows": [ { "code": "1-1300", "name": "Piutang Usaha", "amount": "135134185.00" } ] }, { "key": "investing", "label": "Aktivitas Investasi", "total": "0.00", "rows": [] }, { "key": "financing", "label": "Aktivitas Pendanaan", "total": "0.00", "rows": [] } ] }
```
Arus kas: `amount` negatif = kas keluar; `opening`/`closing` = saldo kas & bank awal/akhir periode.

### `GET /reports/simple?period=&from=&to=&user_id=&shift_id=&shift_uuid=&list=&limit=` (aplikasi ≥ 1.0.13)
Laporan simpel (sama dengan web › Laporan Simpel, `SimpleCashReportService`): uang masuk/keluar kas & bank. Periode bawaan **`hari_ini`** (bukan bulan ini). `user_id` = orang yang mencatat, `shift_id` = shift kasir; `limit` transaksi maks. 200 (bawaan 100). `format=pdf` → PDF dengan filter yang sama.
```json
{ "period": { "preset": "hari_ini", "from": "2026-12-03", "to": "2026-12-03", "days": 1, "label": "Hari ini" },
  "inflow": "500000.00", "outflow": "150000.00", "net": "350000.00", "opening": "1000000.00", "closing": "1350000.00",
  "income": [ { "label": "Pendapatan Penjualan", "amount": "500000.00", "count": 1 } ],
  "expense": [ { "label": "Beban Listrik", "amount": "150000.00", "count": 1 } ],
  "transactions": [ { "id": 2, "date": "2026-12-03", "time": "14:05", "number": "JU-0002", "description": "Bayar listrik", "inflow": "0.00", "outflow": "150000.00", "category": "Beban Listrik", "user": "Sari" } ],
  "transaction_count": 2,
  "filters": { "user_id": null, "shift_id": null, "users": [ { "id": 5, "name": "Rani Kasir" } ], "shifts": [ { "id": 13, "label": "Shift #13 · Rani Kasir" } ] } }
```
`opening`/`closing` = saldo kas & bank awal/akhir; `null` bila disaring per pengguna/shift.

Server Desember 2026 (aplikasi ≥ 1.0.15, **cetak mutasi kas**):
- `shift_uuid` = `client_uuid` shift dari HP (shift yang belum sinkron → 404 `belum_sinkron`), dipakai Tutup kasir / Rekap kasir.
- `list=out` → `transactions[]` hanya uang keluar (biaya, bayar tagihan pemasok, …); `transaction_count` ikut. Bawaan `all`.
- `transactions[].time` = jam dicatat ("HH:mm", zona waktu aplikasi).
- Tanpa hak lihat laporan: boleh, tetapi **hanya miliknya** — shift sendiri atau `user_id` dirinya (tanpa filter → otomatis dirinya); orang/shift lain → 403. `filters.users/shifts` hanya berisi dirinya. Dengan hak lihat laporan (`menus.reports`) semua orang/shift.

### `GET /reports/shifts?period=&from=&to=&device_id=&user_id=&limit=&cursor=`
Shift kasir yang **sudah ditutup**, terbaru dulu (cursor pagination seperti `/ai/conversations`). Tanpa `period` = semua; dengan `period` = disaring per tanggal tutup. `"period"` di jawaban `null` bila tidak disaring.
```json
{ "period": null, "data": [ {
  "id": 13, "client_uuid": "ef9c0bca-…", "opened_at": "2026-10-09T14:55:38+07:00", "closed_at": "2026-10-09T18:30:00+07:00", "status": "closed",
  "opening_cash": "100000.00", "closing_cash": "300000.00", "expected_cash": "440975.00", "difference": "-140975.00",
  "summary": { "sales_count": 6, "sales_total": "456975.00", "cash_total": "340975.00", "transfer_total": "50000.00", "unpaid_total": "66000.00", "opening_cash": "100000.00", "expected_cash": "440975.00" },
  "device": { "id": 21, "code": "K21", "name": "HP Rani" }, "cashier": { "id": 13, "name": "Rani Kusumawardani" },
  "duration_minutes": 214, "sales_count": 6, "sales_total": "456975.00", "cash_total": "340975.00", "transfer_total": "50000.00", "notes": null
} ], "next_cursor": null }
```
`summary` (dan `expected_cash`/`difference`) = yang dihitung saat shift ditutup. `difference` = uang fisik − seharusnya (negatif = kurang).

### `GET /reports/shifts/{id}`
Rincian satu shift (boleh yang masih buka, `status: "open"`), untuk layar laporan shift / cetak ulang Z-report.
```json
{ "shift": { "…sama dengan baris daftar…" },
  "summary": { "sales_count": 6, "sales_total": "456975.00", "cash_total": "340975.00", "transfer_total": "50000.00", "unpaid_total": "66000.00", "opening_cash": "100000.00", "expected_cash": "440975.00" },
  "sales": [ { "id": 1356, "number": "POS-K21/000001", "time": "2026-10-09T14:55:39+07:00", "customer": "Pelanggan Umum", "total": "74000.00", "paid": "74000.00", "balance": "0.00", "status": "paid", "status_label": "Lunas", "methods": ["cash"] } ] }
```
`summary` di sini **dihitung ulang** dari penjualan yang sudah sampai di server (penjualan yang disinkron setelah shift ditutup ikut terhitung; bandingkan dengan `shift.summary`). `sales` maks. 500 nota, urut nomor; `status` ∈ `draft` (perlu ditinjau), `issued`, `partially_paid`, `paid`, `void`; `methods` = metode bayar yang dipakai.

## 8. Catatan 🏢

Baca dokumen perusahaan dari HP (PLAN-MOBILE §4.2 & §5.4). Kode: `app/Http/Controllers/Api/V1/Records/*`, `app/Http/Resources/Api/V1/Records/*`, `app/Services/Mobile/CashJournalService.php`, `app/Services/Mobile/RecordAttachments.php`; tes: `tests/Feature/Mobile/MobileRecordsTest.php`; uji langsung: `android/test_live/records_live_test.dart`.

**Aturan umum**

| Hal | Aturan |
|---|---|
| Hak akses | Sama dengan policy web per resource (tabel di bawah). Tidak berhak → 403 `tidak_berhak` ("Anda tidak punya akses catatan pembelian di {perusahaan}. Hubungi pemilik usaha."). Menu `records` di `GET /me` = `ViewAny:Invoice` **atau** stok **atau** `post-journal`; server tetap mengecek per bagian. |
| Isolasi | Hanya dokumen perusahaan `X-Tenant`. Id milik perusahaan lain → 404 `tidak_ditemukan` (bukan 403), termasuk lampiran, struk, PDF, dan void. |
| Daftar | `data[]` terbaru dulu (tanggal turun, lalu id turun) + `next_cursor` (string buram; `null` di halaman terakhir). Parameter umum: `cursor`, `limit` (1–50, default 25), `q` (cari, maks. 100 huruf, tidak peka kapital; `%`, `_`, `\` dicari apa adanya, bukan wildcard; bukan UTF-8 → 422 `errors.q`), `from` / `to` (`YYYY-MM-DD`, inklusif, `to ≥ from`). Salah isi → 422 validasi. `cursor` rusak/diubah → 422 `cursor_tidak_valid` ("Halaman tidak dikenali. Muat ulang daftar dari awal.") di semua daftar. |
| Rincian | Objek penuh di satu kunci (`sale`, `purchase`, `payment`, `customer`, `supplier`). |
| Angka | Uang `"12345.00"`, qty `"1.500000"`, tanggal `YYYY-MM-DD`, waktu ISO 8601 `+07:00`. |
| Lampiran | `attachments[]` = `{index, name, kind: image|pdf|file, url}`; `url` = `GET /records/attachments/{type}/{id}/{index}` (token + `X-Tenant`). |

| Bagian | Permission (sama dengan web) | Kasir bawaan | Viewer |
|---|---|---|---|
| `sales/*`, `payments` (masuk) | `ViewAny:Invoice` / `View:Invoice` | ✅ | 👁 |
| `sales/{id}/void` | `void-invoice` + aturan web (`menus.void_sale`) | — | — |
| `purchases/*`, `payments` (keluar) | `ViewAny:Bill` / `View:Bill` | — | 👁 |
| `cash` | `ViewAny:JournalEntry` **dan** (`view-reports` atau `post-journal`) | — | 👁 |
| `cash/accounts` | `ViewAny:Account` **dan** (`view-reports` atau `post-journal`) | — | 👁 |
| `stock`, `stock-movements` | `ViewAny:ProductService` | ✅ | 👁 |
| `customers/*` | `ViewAny:Customer` / `View:Customer` | ✅ | 👁 |
| `suppliers/*` | `ViewAny:Supplier` / `View:Supplier` | — | 👁 |

Saldo kas & bank (saldo awal/akhir, saldo berjalan, saldo akun) di web hanya terlihat dengan `view-reports` (Buku Besar, "Kas & bank saat ini"); di HP juga boleh dengan `post-journal` (menu `cash_journal`, PLAN-MOBILE §7.1 "Uang masuk/keluar"). Kasir dan admin gudang bawaan mendapat 403 walau boleh membuka jurnal/akun di web.

### `GET /records/sales`
Filter: `status` = `draft|issued|partially_paid|paid|void|outstanding` (`outstanding` = terbit atau dibayar sebagian), `source` = `web|pos|ai|telegram` (`web` juga mencakup data lama tanpa sumber), `customer_id`, `shift_id` (id shift kasir), `mine=1` (dibuat/diterbitkan pengguna ini), `q` (nomor nota, nama pelanggan, atau `client_uuid` utuh), `from`/`to` (tanggal nota).
```json
{
  "data": [{
    "id": 1365, "number": "POS-K22/000002", "client_uuid": "15eafd03-…", "date": "2026-10-09", "due_date": "2026-10-09",
    "status": "paid", "status_label": "Lunas", "source": "pos",
    "customer": { "id": 29, "name": "Pelanggan Umum", "phone": null },
    "currency": "IDR", "total": "26000.00", "amount_paid": "26000.00", "balance_due": "0.00", "items_count": 1,
    "cashier": "Rani Kusumawardani", "device": { "id": 22, "code": "K22", "name": "HP Kasir 1" }, "pos_shift_id": 4,
    "has_attachments": false, "issued_at": "2026-10-09T14:57:18+07:00", "created_at": "…", "updated_at": "…"
  }],
  "next_cursor": "eyJpc3N1ZV9kYXRlIjoi…"
}
```
`number` draft = `DRAFT-{id}`. `customer` `null` hanya untuk draft tanpa pelanggan; `cashier`/`device` `null` untuk invoice web tanpa HP. `status_label` = Draft · Terbit · Dibayar Sebagian · Lunas · Dibatalkan.
- Server Desember 2026: `cashier` = pengguna yang **menginput** penjualan (kasir / kasir PIN), cadangan penerbit (dulu penerbit, jadi untuk penjualan "Perlu ditinjau" tercatat peninjaunya). Baru **`sold_at`** (ISO | `null`) = waktu transaksi sebenarnya (penjualan offline = jam HP); `null` = jam tidak diketahui → tampilkan tanggal saja. `issued_at` / `created_at` tidak berubah. Aplikasi ≥ 1.0.18 menampilkan `sold_at` (tanggal + jam) di daftar penjualan Catatan dan rincian, plus baris `Kasir: …` di teks WhatsApp.

### `GET /records/sales/{id}`
`{ "sale": { …ringkasan di atas…, "is_opening", "prices_include_tax", "tax_name", "subtotal", "discount_total", "tax_total", "notes", "terms", "warehouse": {id, code, name}|null, "items": [...], "payments": [...], "credit_notes": [...], "verification": {...}|null, "void_reason", "voided_at", "attachments": [...], "links": {...}, "can": {...} } }`

- `items[]`: `{id, product_id, sku, description, quantity, unit, unit_price, discount_percent, tax_rate, discount_amount, net_amount, tax_amount, line_total}`
- `payments[]`: objek pembayaran (lihat `GET /records/payments`, selalu `kind: "in"`).
- `credit_notes[]` (retur yang dibuat di web): `{id, number, date, reason, restock, total}`
- `verification`: `{ "url": "https://infois.ai/verify/{uid}", "status": "valid|void" }` — tautan publik cek keaslian untuk tombol **Bagikan / Kirim WhatsApp**; `null` untuk draft atau bila verifikasi tidak ada.
- `links`: `{ "receipt": ".../records/sales/{id}/receipt", "pdf": ".../records/sales/{id}/pdf" }`
- `can`: `{ "void": bool, "return": false, "edit": bool, "edit_price": bool, "edit_blocker": string|null, "delete": bool, "delete_blocker": string|null }` — `void` mengikuti `InvoicePolicy::void` web (hak `void-invoice`, status terbit/sebagian/lunas, **belum ada pembayaran**). `return` selalu `false` (lihat di bawah). Server Desember 2026: `edit` = boleh **Ubah penjualan** (hak `issue-invoice`, bukan draft/dibatalkan), `edit_price` = boleh ubah harga & diskon (`edit-pos-price`), `delete` = boleh **Batalkan transaksi** (dulu "Hapus penjualan"; `void-invoice`, + `record-payment` bila sudah ada pembayaran; draft: hapus draft). `*_blocker` = alasan sedang tidak bisa (mis. sudah tutup buku, ada retur), tampilkan dan matikan tombolnya. Aplikasi ≥ 1.0.13 memakai Ubah/Hapus bila kunci `edit`/`delete` ada, selain itu tombol Batalkan lama. Server Desember 2026 (aplikasi ≥ 1.0.17) menambah `delete_problem` (string|null: kenapa pengguna ini belum bisa membatalkan — hak kurang atau penghalang; null untuk draft/dibatalkan) dan `delete_consequence` (string|null bila `delete` & tanpa penghalang: kalimat konfirmasi, mis. "Barang kembali ke stok dan omset berkurang. Uang Rp 26.000 dikembalikan ke pelanggan (keluar dari kas/bank hari ini). … Uang QRIS … tidak kembali otomatis: kembalikan sendiri ke pelanggan. Nomor … tetap tercatat sebagai Dibatalkan.").

### `POST /records/sales/{id}/preview` · `PUT /records/sales/{id}` (aplikasi ≥ 1.0.13)
Ubah penjualan seperti "Ubah invoice" di web (`InvoiceCorrection`): body `{ "lines": [ { "id": 14071, "quantity": "2", "unit_price": "26000.00", "discount_percent": "0" } ] }` (`id` = `items[].id`; harga/diskon hanya untuk `can.edit_price`, selain itu ditolak `ditolak`). `preview` tidak menyimpan → `{ "preview": { "total_before", "total_after", "paid", "refund", "due_after", "changed" } }`. `PUT` menyimpan (jurnal ditarik & dibuat ulang, stok disesuaikan, pembayaran berlebih dikurangi mulai yang terakhir → `refund`) → `{ "sale": {…rincian…}, "message": "Penjualan diperbarui" }`. 422 `ditolak` untuk tutup buku, tidak ada yang berubah, retur, dsb.

### `POST /records/sales/{id}/delete` (aplikasi ≥ 1.0.13)
**Batalkan transaksi** seperti di web & Kasir web (`SaleCancellation`): semua pembayarannya dibatalkan (dibalik hari ini, uang kembali; DP kembali ke uang muka), lalu penjualan dibatalkan (void): barang kembali ke stok, omset berkurang; draft dihapus. Body `{ "reason": "…" }` (maks. 200; server Desember 2026: boleh kosong → "Transaksi dibatalkan"; server lama: wajib, jadi aplikasi ≥ 1.0.17 mengirim "Transaksi dibatalkan" bila kasir tidak mengisi). → `{ "sale": {…}|null, "message": "Transaksi POS-K1/000012 dibatalkan: barang kembali ke stok, uang Rp 26.000 dikembalikan." | "Draft penjualan dihapus." }` (server lama: "Penjualan dihapus (dibatalkan)"). 403 `tidak_berhak` tanpa hak; 422 `ditolak` setelah tutup buku / ada retur. Riwayat nota HP mencari `{id}` dari `invoice_id` jawaban `sync/push` (disimpan sejak 1.0.17) atau `GET /records/sales?q={client_uuid}`.

### `POST /records/sales/{id}/void`
Body `{ "reason": "Salah input" }` (wajib, maks. 200 huruf — sama dengan web). Memakai `InvoiceService::void` yang sama dengan web: jurnal dibalik, stok kembali, verifikasi publik ditandai batal. Jawab `200 { "sale": {…rincian…}, "message": "Penjualan dibatalkan" }`.

| HTTP | `code` | Arti |
|---|---|---|
| 403 | `tidak_berhak` | Tidak punya `void-invoice` (`menus.void_sale` = false) |
| 422 | `tidak_bisa_dibatalkan` | Status bukan terbit/sebagian/lunas (draft atau sudah dibatalkan) |
| 422 | `sudah_dibayar` | Sudah ada pembayaran → "Penjualan ini sudah menerima pembayaran. Batalkan pembayarannya lewat website terlebih dahulu." (aturan web yang sama) |
| 422 | `ditolak` | Ditolak pembukuan (mis. periode sudah ditutup); `message` dari service |
| 422 | — | `reason` kosong → validasi |

**Retur (`POST …/return`) tidak tersedia di HP**: nota kredit butuh pilih baris, qty, dan opsi stok kembali — dibuat lewat website (`CreditNoteService`). Aplikasi menampilkan "Retur dilakukan lewat website".

### `GET /records/sales/{id}/receipt`
Data struk untuk cetak ulang ESC/POS; `sale` berbentuk **sama dengan penjualan lokal HP** (`PosService` → `ReceiptBuilder.sale`), angka apa adanya dari server; pengaturan struk tetap dari `sync/pull.receipt`.
```json
{
  "sale": {
    "id": 1365, "client_uuid": "…", "number": "POS-K22/000002", "status": "paid", "source": "pos",
    "date": "2026-10-09", "created_at": "2026-10-09T14:57:18+07:00", "customer_id": 29, "customer_name": "Pelanggan Umum", "notes": null,
    "items": [{ "product_id": 68, "description": "Americano", "quantity": "1.000000", "unit": "gelas", "unit_price": "26000.00", "discount_percent": "0.00", "tax_rate": "0.00", "discount_amount": "0.00", "line_total": "26000.00" }],
    "payments": [{ "client_uuid": "…", "method": "cash", "amount": "26000.00", "tendered": null, "account_id": 127, "date": "2026-10-09" }],
    "subtotal": "26000.00", "discount_total": "0.00", "tax_total": "0.00", "total": "26000.00", "paid": "26000.00", "change": "0.00",
    "cashier": "Rani Kusumawardani", "tax_name": "PPN", "prices_include_tax": false, "verification_url": "https://infois.ai/verify/…"
  },
  "reprint": true
}
```
`tendered`/`change` tidak tersimpan di server (selalu `null`/`"0.00"`); `verification_url` `null` bila draft/tidak ada verifikasi. HP mencetak dengan label `-- CETAK ULANG --`.
- Server Desember 2026: `created_at` = waktu transaksi sebenarnya (atau awal hari `date` bila jamnya tidak diketahui), baru **`sold_at`** (ISO | `null`, `null` = cetak tanggal saja), `cashier` = penginput (lihat di atas), baru **`voided_at`** dan **`void_reason`** (hanya bila `status == "void"`).
- **Cetak nota aplikasi ≥ 1.0.18** (`ReceiptBuilder`): `Tanggal dd/MM/yyyy HH:mm` dari `sold_at`; bila kunci `sold_at` ada tetapi `null` → `dd/MM/yyyy` dari `date` saja; penjualan lokal HP memakai `created_at` HP. `Kasir` mengikuti `receipt.show_cashier`. Penjualan dibatalkan: cap `DIBATALKAN` (di tengah, seperti LUNAS), lalu `Dibatalkan dd/MM/yyyy HH:mm` (dari `voided_at`) dan `Alasan: …` bila ada; tanpa "Sisa tagihan". Teks bagikan: `Kasir: …` sesudah Tanggal (ikut `show_cashier`) dan baris pembatalan yang sama. Layar Selesai bayar dan Riwayat nota menampilkan jam + nama kasir; rincian nota batal: "Dibatalkan {tanggal jam} · {alasan}". Pembatalan dari HP menyimpan `voided_at` di nota lokal.

### `GET /records/sales/{id}/pdf`
Byte PDF A4 (`Content-Type: application/pdf`, `Content-Disposition: attachment; filename="pos-k22000002.pdf"`), sama dengan tombol unduh di web (PDF tersimpan bila ada, kalau tidak dirender ulang). Untuk dibagikan ke WhatsApp/AirPrint.

### `GET /records/payments`
Gabungan **uang masuk** (pembayaran invoice, butuh `ViewAny:Invoice`) dan **uang keluar** (pembayaran tagihan, butuh `ViewAny:Bill`); jenis yang tidak berhak otomatis tidak ikut, bila tidak berhak keduanya → 403. Filter: `kind` = `in|out` (meminta jenis yang tidak berhak → 403), `method`, `account_id`, `document_id` (id invoice/tagihan, pakai bersama `kind`), `q` (referensi, nomor dokumen, nama pelanggan/pemasok), `from`/`to`. Urutan: tanggal turun → masuk sebelum keluar → id turun; `next_cursor` khusus endpoint ini (jangan dirakit sendiri).
```json
{ "data": [{
  "id": 2235, "kind": "in", "date": "2026-10-09", "amount": "26000.00", "base_amount": "26000.00", "currency": "IDR",
  "method": "cash", "method_label": "Tunai", "via": "payment", "reference": "Kasir HP K22",
  "account": { "id": 127, "code": "1-1100", "name": "Kas Outlet" },
  "document": { "type": "sale", "id": 1365, "number": "POS-K22/000002", "status": "paid" },
  "party": { "type": "customer", "id": 29, "name": "Pelanggan Umum" },
  "withholding_amount": "0.00", "has_attachments": false, "created_at": "…"
}], "next_cursor": null }
```
`via` = `payment` (uang sungguhan) · `deposit` (pakai uang muka) · `credit_note` / `debit_note` (pelunasan lewat nota kredit/debit). `method_label`: Tunai · Transfer bank · Giro/Cek · QRIS · Kartu · Lainnya (atau Uang muka / Nota kredit / Nota debit (retur) sesuai `via`). `document.type` = `sale|purchase`; `party.type` = `customer|supplier`.

### `GET /records/payments/{kind}/{id}`
`kind` = `in|out`. Hak = `View` dokumen induknya. `{ "payment": { …di atas…, "exchange_rate": "1.000000", "withholding_type", "journal": {id, number}|null, "deposit": {id, number}|null, "client_uuid" (hanya masuk), "attachments": [...] } }`

### `GET /records/purchases`
Filter: `status` = `draft|open|partially_paid|paid|void|outstanding`, `supplier_id`, `q` (nomor, nomor nota pemasok, nama pemasok), `from`/`to` (tanggal tagihan).
```json
{ "data": [{
  "id": 536, "number": "BILL/2026/10/0007", "supplier_reference": "SR-071026-0388", "date": "2026-10-07", "due_date": "2026-10-07",
  "status": "paid", "status_label": "Lunas", "supplier": { "id": 35, "name": "Toko Sumber Rejeki", "phone": "021-718-0455" },
  "currency": "IDR", "total": "299500.00", "amount_paid": "299500.00", "balance_due": "0.00", "overdue_days": 0, "items_count": 3,
  "has_attachments": false, "posted_at": "…", "created_at": "…", "updated_at": "…"
}], "next_cursor": null }
```
`status_label` = Draft · Belum Dibayar · Dibayar Sebagian · Lunas · Dibatalkan. `overdue_days` > 0 hanya untuk tagihan belum lunas yang lewat jatuh tempo.

### `GET /records/purchases/{id}`
`{ "purchase": { …ringkasan…, "is_opening", "subtotal", "tax_total", "notes", "warehouse", "items": [{id, product_id, sku, account: {id, code, name}|null, description, quantity, unit, unit_price, tax_rate, net_amount, tax_amount, line_total}], "payments": [...kind "out"...], "debit_notes": [{id, number, date, reason, total}], "void_reason", "voided_at", "attachments": [...] } }` — baca saja.

### `GET /records/cash`
Buku kas & bank: baris jurnal pada akun kas/bank dengan saldo berjalan per akun (saldo awal & arah saldo = Buku Besar web, `LedgerBalanceService`). Parameter: `from`/`to` (default 30 hari terakhir; lebih dari 366 hari termasuk kedua ujung → 422 `rentang_terlalu_panjang`; `from` setelah `to`/hari ini → 422 `errors.from`), `account_id` (satu akun; tidak ada → 404), `direction` = `in|out`, `q` (nomor jurnal, referensi, keterangan, lawan akun), `limit`, `cursor` (posisi di dalam periode — ganti periode/filter = mulai dari awal).
```json
{
  "data": [{
    "id": 16399, "entry_id": 5379, "date": "2026-10-09", "number": "JU/2026/03317", "reference": "Kasir HP K22",
    "description": "Terima pembayaran POS-K22/000002", "direction": "in", "amount": "26000.00",
    "account": { "id": 127, "code": "1-1100", "name": "Kas Outlet" }, "counterpart": "Piutang Usaha",
    "source": { "type": "payment_in", "label": "Pembayaran penjualan", "id": 2235 }, "balance": "26430645.00"
  }],
  "next_cursor": null,
  "period": { "from": "2026-09-10", "to": "2026-10-09" },
  "accounts": [{ "id": 127, "code": "1-1100", "name": "Kas Outlet", "kind": "cash", "opening": "26404645.00", "closing": "26430645.00" }],
  "totals": { "in": "26000.00", "out": "0.00", "opening": "…", "closing": "…" }
}
```
`source.type` = `sale` · `payment_in` · `purchase` · `payment_out` · `deposit` · `credit_note` · `debit_note` · `opname` · `revaluation` · `manual` · `other`; `source.id` = id dokumen (buka lewat `records/sales/{id}`, `records/payments/in/{id}`, dst.). `balance` = saldo akun itu **setelah** baris ini; `counterpart` = nama lawan akun di jurnal yang sama.

### `GET /records/cash/accounts`
`{ "as_of": "2026-10-09", "accounts": [{ "id", "code", "name", "kind": "cash|bank", "balance": "26430645.00" }], "total": "…" }` — saldo hari ini semua akun kas/bank aktif.

### `GET /records/stock-movements`
Kartu stok. Filter: `product_id`, `warehouse_id`, `type` (satu atau beberapa dipisah koma: `purchase, purchase_void, sale, sale_void, adjustment, sale_return, purchase_return, transfer_out, transfer_in, production_out, production_in`; tidak dikenal → 422), `q` (nama/SKU barang, keterangan), `from`/`to`.
```json
{ "data": [{
  "id": 16958, "date": "2026-10-09", "type": "sale", "type_label": "Penjualan", "direction": "out", "quantity": "-1.000000", "unit": "pcs",
  "product": { "id": 58, "sku": "KMS-C16", "name": "Cup Plastik 16 oz + Tutup" }, "warehouse": { "id": 6, "code": "GR", "name": "Gudang Roastery" },
  "unit_cost": "1169.94", "total_cost": "1169.94", "balance_quantity": "1790.000000", "warehouse_balance_quantity": "1653.000000", "average_cost": "1169.94",
  "reference": { "type": "sale", "id": 1365, "number": "POS-K22/000002" }, "description": "Penjualan POS-K22/000002", "created_at": "…"
}], "next_cursor": "…" }
```
`quantity` bertanda (+ masuk, − keluar); `total_cost` selalu positif. `type_label` = Pembelian · Batal pembelian · Penjualan · Batal penjualan · Stok opname · Retur penjualan · Retur pembelian · Transfer keluar/masuk · Bahan produksi · Hasil produksi. `reference.type` = `sale|purchase|opname|transfer|production|credit_note|debit_note|other`, `null` bila tanpa dokumen.

### `GET /records/stock`
Stok saat ini barang yang dilacak stoknya (aktif saja kecuali `include_inactive=1`), urut nama (`sort=quantity` → paling sedikit dulu). Filter: `q` (nama/SKU), `low=1` (menipis **atau habis**: ≤ stok minimum, atau stok ≤ 0 walau tanpa minimum — sama dengan `low_count + empty_count` di `GET /reports/overview`), `warehouse_id` (punya stok > 0 di gudang itu).
```json
{ "data": [{
  "id": 64, "sku": "RST-GAYO", "name": "Arabika Gayo Single Origin", "unit": "kg", "quantity": "1.175000", "minimum_stock": "3.000000",
  "low": true, "empty": false, "average_cost": "170372.30", "stock_value": "200187.45", "price": "330000.00",
  "warehouses": [{ "id": 7, "code": "KMG", "name": "Outlet Kemang", "quantity": "0.325000" }], "updated_at": "…"
}], "next_cursor": null, "low_count": 3 }
```
`low_count` = jumlah barang menipis/habis (definisi `low=1`, tanpa filter lain), untuk badge. Tanda per baris: `low` = ≤ stok minimum, `empty` = stok ≤ 0.

### `GET /records/customers`
Urut nama. Filter: `q` (nama, telepon, email, kontak), `has_receivable=1`, `overdue=1`, `to_collect=1` (sama dengan filter "Perlu ditagih" web: belum lunas & jatuh tempo lewat/dekat sesuai Otomatisasi › Penagihan).
```json
{ "data": [{
  "id": 30, "client_uuid": "…", "name": "Bu Verif Tester", "contact_person": null, "phone": "0812…", "email": null, "address": null, "npwp": null, "currency": "IDR",
  "invoices_count": 3, "outstanding_count": 3, "overdue_count": 0, "receivable": "1150900.00", "needs_collection": false, "created_at": "…", "updated_at": "…"
}], "next_cursor": null }
```
`receivable` = sisa piutang Rupiah (sama dengan kolom Piutang web); `invoices_count` tidak menghitung draft/batal. Tambah pelanggan tetap lewat `POST /sync/push` item `customer`.

### `GET /records/customers/{id}`
`{ "customer": { …di atas…, "notes", "outstanding_invoices": [...ringkasan penjualan, jatuh tempo terdekat dulu...], "last_payment": {…objek pembayaran…}|null, "deposits_available": "0.00" } }` — tombol **Kirim tagihan** memakai `outstanding_invoices[].id` → `records/sales/{id}` → `verification.url`.

### `GET /records/suppliers` · `GET /records/suppliers/{id}`
Sama dengan pelanggan untuk hutang: `bills_count`, `outstanding_count`, `overdue_count`, `payable`, `bank_info`; filter `q`, `has_payable=1`, `overdue=1`. Rincian: `outstanding_bills[]` (ringkasan pembelian), `last_payment`, `deposits_available`, `notes`.

### `GET /records/attachments/{type}/{id}/{index}`
File lampiran (inline, `Cache-Control: private, max-age=86400`). `type` = `invoice|bill|invoice-payment|bill-payment|journal|deposit|credit-note|debit-note|stock-opname|stock-transfer|sales-order|purchase-order|bank-reconciliation|fixed-asset` (sama dengan web). Hak = `View` dokumen induk (pembayaran mengikuti invoice/tagihannya); tidak berhak → 403 `tidak_berhak`; dokumen perusahaan lain / indeks salah / jenis tidak dikenal → 404 `tidak_ditemukan`.

### Aplikasi HP: tab Laporan & Catatan (implementasi klien)
Kode: `lib/data/reports_api.dart`, `lib/data/records_api.dart`, model `lib/domain/report_models.dart` / `record_models.dart` (parsing toleran: kunci yang hilang = nol/null), state `lib/state/reports_state.dart` / `records_state.dart`, layar `lib/ui/screens/laporan_screen.dart`, `report_screens.dart`, `catatan_screen.dart`, `record_detail_screens.dart`; tes `test/reports_flow_test.dart`, `test/records_flow_test.dart`, uji langsung `test_live/reports_records_live_test.dart`.

| Hal | Perilaku HP |
|---|---|
| Pemanggilan | Tab Laporan/Catatan baru memanggil server saat pertama dibuka (`LazyTab`, berkunci per bagian); tiap bagian Catatan juga malas. Tarik ke bawah = muat ulang (juga di daftar kosong/pendek); gulir ke bawah = `cursor` berikutnya. Daftar dibangun malas (hanya baris yang terlihat). Halaman lanjutan yang gagal menampilkan "Gagal memuat lanjutan · Coba lagi" di kaki daftar (tidak diulang otomatis saat menggulir); halaman lanjutan dari muatan lama (periode/filter sudah diganti atau ditarik ulang) dibuang. |
| Periode | Satu pilihan periode (`reportPeriodProvider`, default `bulan_ini`) dipakai beranda Laporan dan semua laporan rinci; "Pilih tanggal" = `period=custom&from&to` (HP menolak > 366 hari termasuk kedua ujung sebelum memanggil; buku Kas & Bank juga). Selama angka periode baru dimuat, angka lama diredupkan + garis muat. Ubin Sekilas (`/reports/overview`) tidak bergantung periode. |
| Hak akses Catatan | Bagian ditentukan dari `tenants[].permissions` di login/`GET /me` (`ViewAny:Invoice` → Penjualan & uang masuk, `ViewAny:Bill` → Pembelian & uang keluar, `ViewAny:JournalEntry` + menu `cash_journal` atau `reports` → Kas & Bank, `ViewAny:ProductService` → Stok, `ViewAny:Customer`, `ViewAny:Supplier`); sesi lama tanpa daftar permission memakai `menus` (`records`, `stock`, `cash_journal`). Bila menu dari sinkron berubah (atau sesi belum punya daftar permission), HP memanggil `GET /me` di belakang. Server tetap mengecek ulang (403 `tidak_berhak` ditampilkan sebagai "Belum punya akses"). Galat lain tampil sebagai kalimat biasa ("Data dari server belum bisa dibaca…"), bukan teks teknis. |
| Cetak ulang struk | `GET /records/sales/{id}/receipt` → `ReceiptBuilder.sale(..., reprint: true)` ke printer Bluetooth yang sama dengan kasir; pengaturan struk dari `sync/pull.receipt`. Laporan shift: `GET /reports/shifts/{id}` → `ReceiptBuilder.shiftReport` dengan ringkasan yang dihitung ulang. |
| Kirim WhatsApp / Bagikan | HP membuka `https://wa.me/<nomor 62…>?text=…` (url_launcher) dengan teks siap kirim (nota + `verification.url`, atau tagihan pelanggan dari `outstanding_invoices`); nomor pelanggan bila ada, kalau tidak WhatsApp meminta pilih kontak. Ringkasan laporan lewat menu Bagikan HP (share_plus). Bila WhatsApp/browser tidak ada, teks disalin ke papan klip sebagai cadangan. |
| PDF & lampiran | `GET /records/sales/{id}/pdf`, lampiran non-foto, dan file Asisten AI (`GET /ai/attachments/...`) diunduh dengan token + `X-Tenant` (progres tampil), disimpan ke folder **Download** HP (Android 10+: MediaStore tanpa izin; Android 9 ke bawah: izin penyimpanan) dan salinan di folder aplikasi, lalu pesan "Tersimpan di Download" dengan tombol **Buka** (open_filex) dan **Bagikan** (share_plus). Foto lampiran ditampilkan langsung (`GET /records/attachments/...` dengan token). |
| Batal / retur | Tombol **Batalkan penjualan** hanya bila `can.void` true (alasan wajib); retur selalu diarahkan ke website. |
| Offline | Laporan & Catatan menampilkan "… butuh internet"; data terakhir yang sudah tampil tetap terlihat sampai dimuat ulang. |

## 8b. Pusat Bantuan

Panduan pemakaian Infois (isi milik platform, ditulis superadmin di Administrator; sama untuk semua perusahaan). **Cukup token** (`auth:sanctum`) — **tanpa** `X-Tenant`, tidak dicek paket/perusahaan, sehingga tetap terbuka walau perusahaan aktif belum dipilih. Ikut saklar pemeliharaan (503 `kanal_pemeliharaan`). Hanya artikel **terbit** (status terbit, tanggal terbit sudah lewat) dari kategori **aktif**. Kode: `HelpController`, `HelpCenterQueries` (query yang sama dengan halaman web Services › Pusat Bantuan), `HelpAppContent`.

**Kebijakan Google Play** (`HelpAppContent`): kategori berikon `heroicon-o-credit-card` ("Langganan & pembayaran") atau bernama langganan/koin, dan artikel yang judul/slug/kata kuncinya menyebut langganan, dompet koin, isi/beli/top up koin, upgrade, ganti/pilih/harga paket, midtrans, **tidak dikirim** (404 bila dibuka langsung). Di HTML artikel, tautan ke halaman pembelian (`/langganan`, `/dompet-koin`, `/billing`, `checkout`, `upgrade`, `harga`, `pricing`, midtrans, situs infois.ai selain halaman hukum) dan ke panel dashboard (`/app/...` selain Hapus akun, beranda dashboard) diganti teks biasa. Tautan artikel bantuan (`/bantuan/{slug}`, `/app/{perusahaan}/pusat-bantuan/artikel/{slug}`) diberi `data-help-article="{slug}"`. Aplikasi juga menyembunyikan paragraf/butir yang mengajak membeli paket/koin.

### `GET /help`
```json
{
  "categories": [ { "id": 1, "name": "Penjualan", "slug": "penjualan", "description": "Invoice & kasir", "icon": "heroicon-o-shopping-cart", "article_count": 4 } ],
  "featured": [ { "id": 7, "slug": "cara-membuat-invoice", "title": "Cara membuat invoice", "summary": "Panduan singkat untuk pemula.", "category": { "id": 1, "name": "Penjualan", "slug": "penjualan", "icon": "heroicon-o-shopping-cart" }, "reading_minutes": 2, "is_featured": true, "cover_url": "https://dashboard.infois.ai/api/v1/help/media/covers/sampul.png", "updated_at": "…" } ],
  "popular": [ …kartu artikel, paling sering dibaca di luar artikel pilihan… ],
  "min_search_length": 2
}
```
- `icon` = nama Heroicon pilihan admin (`heroicon-o-book-open`, `rocket-launch`, `document-text`, `shopping-cart`, `shopping-bag`, `archive-box`, `banknotes`, `calculator`, `chart-bar`, `receipt-percent`, `sparkles`, `device-phone-mobile`, `credit-card`, `users`, `cog-6-tooth`, `shield-check`, `question-mark-circle`, `wrench-screwdriver`); aplikasi memetakan ke ikon Material (`helpCategoryIcon`), lainnya = buku.
- `article_count` = artikel yang tampil di aplikasi; kategori tanpa artikel tidak dikirim. `summary` = ringkasan admin atau potongan isi (160 huruf). `cover_url` null bila tanpa sampul.

### `GET /help/search?q=`
Sama dengan pencarian web: setiap kata (≥ 2 huruf, maks. 6 kata) harus ada di judul, ringkasan, kata kunci, atau isi (tanpa beda huruf besar/kecil); kata di judul dulu, lalu artikel pilihan dan paling sering dibaca; maks. 30. `q` < 2 huruf → `results: []`, `too_short: true`.
```json
{ "query": "stok", "too_short": false, "results": [ …kartu artikel… ] }
```

### `GET /help/categories/{slug}`
`{ "category": { …kategori… }, "articles": [ …kartu artikel (pilihan dulu, lalu urutan admin, judul)… ] }`. Kategori nonaktif / tidak ada → 404 `tidak_ditemukan`.

### `GET /help/articles/{slug}`
```json
{
  "article": {
    …kartu artikel…,
    "published_at": "…", "view_count": 12, "my_vote": null,
    "html": "<h2 id=\"bagian-langkah-1\">Langkah 1</h2><p>…</p><p><img loading=\"lazy\" src=\"https://dashboard.infois.ai/api/v1/help/media/images/langkah-1.png\" alt=\"…\"></p><figure class=\"help-media help-media-video\"><a class=\"help-video\" data-video=\"upload\" href=\"https://dashboard.infois.ai/api/v1/help/media/videos/demo.mp4\">Putar video</a><figcaption>Demo invoice</figcaption></figure><aside class=\"help-callout help-callout-warning\"><p class=\"help-callout-title\">Penting</p><p>…</p></aside>",
    "headings": [ { "id": "bagian-langkah-1", "text": "Langkah 1", "level": 2 } ],
    "videos": [ { "kind": "upload", "url": "https://dashboard.infois.ai/api/v1/help/media/videos/demo.mp4", "caption": "Demo invoice" }, { "kind": "youtube", "url": "https://www.youtube.com/watch?v=dQw4w9WgXcQ", "caption": null } ]
  },
  "related": [ …kartu artikel lain di kategori yang sama (maks. 5)… ]
}
```
- `html` = render yang sama dengan web (`HelpContent::render`, sudah disanitasi: tanpa skrip/atribut event/`javascript:`), dengan perbedaan untuk aplikasi: gambar & sampul lewat `GET /help/media/...` (perlu token), dan **video diganti kartu tautan** `<a class="help-video" data-video="upload|youtube|vimeo" href="…">` (tanpa `<video>`/`<iframe>`); YouTube/Vimeo memakai alamat tonton biasa (`youtube.com/watch?v=`, `vimeo.com/{id}`). Daftar yang sama ada di `videos`.
- Unsur HTML yang dipakai: `h2`/`h3` (dengan `id` untuk daftar isi = `headings`), `p`, `strong`/`em`/`u`/`s`/`code`, `a`, `ul`/`ol`/`li`, `blockquote`, `pre`, `hr`, `img`, `figure`/`figcaption`, `table`, `aside.help-callout-{tip|info|warning}` (kotak tips; judul di `p.help-callout-title`).
- `view_count` bertambah **sekali per pengguna per artikel per hari** (`HelpArticleStats::recordUserView`, penanda di cache sampai akhir hari; API tanpa sesi, jadi bukan "sekali per sesi" seperti web). Membuka ulang di HP lain pada hari yang sama tidak menambah hitungan. Penghitung tidak mengubah `updated_at`.
- `my_vote`: `true` (membantu) | `false` | `null` (belum menjawab).

### `POST /help/articles/{slug}/feedback`
Body `{ "helpful": true }` → `{ "my_vote": true, "message": "Terima kasih! Senang bisa membantu." }` (`false` → "Terima kasih atas masukannya, kami akan memperbaiki artikel ini."). Satu jawaban per pengguna (boleh diganti; penghitung ya/tidak disesuaikan), sama dengan web. 422 bila `helpful` kosong.

### `GET /help/media/{path}`
Gambar/video artikel dengan token (`path` relatif di folder Pusat Bantuan, mis. `images/langkah-1.png`, `videos/demo.mp4`, `covers/sampul.png`). Aturannya sama dengan route web `/bantuan/media/{path}` (`HelpMediaResponse::published`): hanya file yang dipakai artikel terbit, path aneh (`..`) → 404. Mendukung **HTTP Range** (`Range: bytes=0-1023` → 206 + `Content-Range`, di luar ukuran → 416) supaya video bisa digeser; `Cache-Control: private, max-age=3600`, `X-Content-Type-Options: nosniff`.

### Aplikasi (≥ 1.2.0)
- **Akun › Pusat Bantuan** (juga ikon ? di laci Riwayat Asisten AI): kotak cari (jeda 350 ms), kategori, artikel pilihan & paling sering dibaca, "Belum menemukan jawaban? Tanya Asisten AI" (bila Asisten AI terbuka).
- Pembaca artikel: HTML diurai sendiri (paket `html`) menjadi widget; daftar isi (ikon di bilah atas + "Daftar isi" di atas artikel) melompat ke bagian; gambar diunduh dengan token (ketuk untuk memperbesar); video unggahan diunduh sekali dengan token lalu diputar pemutar video HP; YouTube/Vimeo dibuka di luar aplikasi setelah konfirmasi; "Apakah artikel ini membantu? Ya / Tidak"; artikel terkait.
- Tautan bantuan dari jawaban Asisten AI (`https://dashboard…/bantuan/{slug}` atau `/app/{perusahaan}/pusat-bantuan/artikel/{slug}`) dibuka di layar artikel aplikasi; halaman panel lain tetap tidak dibuka.

## 9. Web terkait
- **Tim & Akses › Perangkat** (`/app/{tenant}/tim/perangkat`, permission `manage-members`): daftar HP, kode kasir, pengguna, gudang, terakhir sinkron, transaksi tertunda di HP, **Cabut akses / Izinkan lagi**, atur nama & gudang.
- **Tim & Akses › Perlu Ditinjau (Kasir HP)** (`/tim/perlu-ditinjau`, permission `issue-invoice`): penjualan `perlu_ditinjau` → **Proses ulang** (boleh ganti tanggal, mis. periode tutup buku) atau **Tandai selesai**.

## 9b. Operasional harian 🏢 (aplikasi ≥ 1.0.1, build 2)
Biaya, tagihan pemasok, Kas & Bank, dan pembayaran dari aplikasi, lewat service yang sama dengan web (`App\Http\Controllers\Api\V1\OperationsController`, tes `backoffice/tests/Feature/Mobile/MobileOperationsTest.php`). Galat aturan pembukuan → 422 `ditolak_pembukuan` dengan pesan sehari-hari; tidak berhak → 403 `tidak_berhak`. Menu tampil bila `menus.operations` (boleh catat Kas & Bank / tagihan, bayar tagihan, atau terima pembayaran).

Setiap dokumen yang dibuka membawa `actions: {edit, delete, pay}` + `locked_reason` (cut off / tahun tutup buku, disetujui lewat Persetujuan, sudah ada pembayaran / retur / aset tetap, direkonsiliasi bank, barang sudah terjual, menunggu persetujuan). Ubah dokumen yang sudah diposting = dibuka kembali dengan **nomor yang sama** (jurnal lama ke arsip Jurnal terhapus, stok ditarik) lalu diposting lagi; hapus = sama lalu dihapus. Hak ubah/hapus = hak posting dokumen itu. `GET /records/purchases/{id}` juga berisi `actions` + `locked_reason`; `GET /records/sales/{id}` berisi `can.receive_payment`.

| Endpoint | Isi |
|---|---|
| `GET /ops/options` | `expense_categories[]`, `cash_accounts[]`, `income_accounts[]` / `spending_accounts[]` (akun lawan uang masuk/keluar), `suppliers[]` (`{id, name, group?}`), `tax {name, rate}`, `can {expense_paid, expense_unpaid, bill, post_bill, pay_bill, cash, post_cash, receive_payment, add_supplier, add_expense_category}` (`add_expense_category` server Desember 2026 = hak tambah akun) |
| `GET /ops/expenses?from&to&q&cursor` | Baris menu Biaya (`source` cash/bill, `id`, `number`, `date`, `status`, `category`, `amount`) |
| `POST /ops/expenses` | Isian sama dengan form Biaya web: `mode` paid/unpaid, `date`, `lines[{account_id, description?, quantity?, unit_price?, amount?}]`, paid: `account_id` (kas/bank), `contact_name?`; unpaid: `supplier_id`, `due_date?`; `has_tax`, `tax_rate`, `description?` → 201 `{result}` |
| `POST /ops/expense-categories` (aplikasi ≥ 1.0.15) | Jenis biaya baru dari form Biaya / Tagihan pemasok, sama dengan "Tambah jenis biaya" web (`ExpenseService::createCategory`, akun beban baru di Bagan Akun): `name` (≤ 120), `subtype?` `operating_expense` (bawaan, "Biaya usaha") \| `other_expense` ("Biaya lain-lain (di luar usaha utama)") → 201 `{category: {id, name, group}, message: "Jenis biaya \"…\" siap dipakai."}`; nama yang sudah ada dipakai lagi → 200. Tanpa hak tambah akun → 403 `tidak_berhak` |
| `GET/PUT/DELETE /ops/expenses/{cash|bill}/{id}` | Isian untuk diubah (`expense.form` + actions); tagihan berisi barang stok → `{expense: null, redirect: {type: "bill", id}}` |
| `POST /ops/bills` | `supplier_id` atau `supplier_name` (baru, perlu hak tambah pemasok), `date`, `due_date?`/`due_days?`, `supplier_reference?`, `notes?`, `items[{product_id (barang stok) | account_id (jenis biaya), description?, quantity, unit?, unit_factor?, unit_price, tax_rate?}]`, `post?` (default true bila berhak; perlu persetujuan → diajukan), `paid?: {account_id, amount?, method?}` (kosong = lunas) |
| `GET/PUT/DELETE /ops/bills/{id}` | Isian (`bill.form`) + actions; tagihan mata uang asing hanya lewat web |
| `POST /ops/bills/{id}/payments` · `DELETE …/payments/{payment}` | Bayar `{date, amount, account_id, method?}` / batalkan pembayaran (jurnal dibalik) |
| `GET /ops/cash?type=in|out|transfer&q&cursor` · `GET /ops/cash/{id}` | Daftar & rincian Kas & Bank (`lines[]`, actions) |
| `POST /ops/cash` · `PUT/DELETE /ops/cash/{id}` | `type`, `date`, `account_id`, masuk/keluar: `lines[{account_id, amount, description?}]`, `contact_name?`; transfer: `to_account_id`, `amount`, `fee_amount?`. Jenis tidak bisa diganti saat diubah |
| `POST /ops/invoices/{id}/payments` · `DELETE …/payments/{payment}` | Terima / batalkan pembayaran pelanggan |

Hasil simpan: `{ "result": { "type": "cash|bill", "id", "number", "status", "total", "balance_due", "pending_approval", "message", "payment_id?" } }`.

## 9c. Hutang & Piutang 🏢 (aplikasi ≥ 1.0.13)
Piutang (kasbon karyawan, uang yang dipinjamkan, penjualan bayar nanti) dan hutang (pinjaman yang diterima, tagihan pemasok) dari aplikasi, lewat service yang sama dengan menu Piutang/Hutang web (`App\Http\Controllers\Api\V1\DebtController`, `LoanService`, `ReceivableService`, `EmployeeDirectory`; tes `backoffice/tests/Feature/Mobile/MobileDebtsTest.php`). Galat aturan pembukuan → 422 `ditolak_pembukuan` dengan pesan sehari-hari (mis. bayar lebih dari sisa, hapus pinjaman yang sudah dibayar); tidak berhak → 403 `tidak_berhak`; `direction` salah/kosong → 422 validasi. Menu tampil bila `menus.debts` (Catatan › Hutang & Piutang, dan tombol "Catat"). Semua online saja.

| Endpoint | Isi |
|---|---|
| `GET /ops/debts/options?direction=receivable\|payable` | `loan_accounts[{id, code, name, employee}]` (jenis piutang/hutang; kosong tanpa hak catat; akun bawaan disiapkan otomatis; `employee: true` = piutang karyawan/kasbon), `employees[]` (nama karyawan aktif, string; hanya piutang), `cash_accounts[{id, code, name}]`, `income_accounts[{id, name, group}]` + `default_income_account_id` (hanya piutang), `customers[{id, name}]` (maks. 500, butuh lihat pelanggan), `tax {name, rate}`, `can {view_documents, view_loans, record_loan, pay_loan, record_document, pay_document, add_employee, add_customer}` |
| `GET /ops/debts?direction&status=open\|paid\|all&source=document\|loan&q&cursor&limit` | Daftar gabungan terbaru dulu (`status` bawaan `open` = belum lunas/sebagian/jatuh tempo; `q` = nomor atau nama pihak). Baris: `{source, id, number, kind_label, date, due_date, party_name, description, total, balance, status (unpaid\|partial\|overdue\|paid\|draft\|void), status_label, last_paid_on}`; `id` = id invoice/tagihan (`document`) atau pinjaman (`loan`). + `next_cursor` + `summary {open_balance, overdue_balance, open_count}` (ikut `q`/`source`, tanpa filter status). Tanpa hak lihat nota/tagihan → hanya pinjaman, dan sebaliknya; tanpa keduanya → 403 |
| `POST /ops/debts/loans` | `direction`, `loan_account_id`, `party_name` (≤150; akun karyawan: nama baru otomatis jadi karyawan), `date`, `due_date?` (≥ `date`), `amount` (> 0), `account_id` (kas/bank; tidak dikirim bila `is_opening`), `is_opening?` (saldo yang sudah ada: tanpa uang keluar/masuk & tanpa jurnal baru), `reference?` (≤100), `notes?` (≤1000) → 201 `{loan, message: "Pinjaman {nomor} tercatat"}` |
| `GET /ops/debts/loans/{id}` | `{loan: {id, number, direction, party_name, party_kind (employee\|other\|bank), account {id, code, name}, kind_label, date, due_date, amount, paid, balance, is_opening, notes, cash_account {id, name}\|null, disbursement_status, created_by, history[{type: disbursement\|payment\|journal, label, cash_id, number, date, status, principal, interest}], can {pay, delete, delete_blocker}}}`. `delete_blocker` = alasan tidak bisa dihapus (sudah ada pembayaran, dipotong lewat jurnal, menunggu persetujuan, …) |
| `POST /ops/debts/loans/{id}/payments` | `date`, `account_id` (kas/bank), `amount` (pokok, ≥ 0, ≤ sisa), `interest?` (bunga/biaya: pendapatan/biaya bunga, tidak mengurangi sisa), `reference?` → 201 `{loan, message: "Pembayaran diterima · KM/…"}` (hutang: "Cicilan dibayar · …") |
| `DELETE /ops/debts/loans/{id}` | → `{ok, message: "Pinjaman {nomor} dihapus"}`; ada `delete_blocker` → 422 `ditolak_pembukuan` |
| `POST /ops/debts/sales` | Penjualan bayar nanti (invoice belum lunas tanpa barang katalog): `customer_id`, `date`, `due_date?` (bawaan +14 hari, ≥ `date`), `lines[{account_id (jenis pemasukan), description?, amount}]` (1–50), `has_tax?` (tarif = `tax.rate` perusahaan; `tax_rate` tidak diterima dari HP), `notes?` → 201 `{sale: {id, number, status: issued\|draft, total, due_date}, message}` (tanpa hak terbitkan invoice → draf + pesan). Pembayarannya lewat `POST /ops/invoices/{id}/payments` |
| `POST /ops/employees` | Tambah karyawan dari form kasbon: `name` (≤120), `position?`, `phone?` → 201 `{employee: {id, name}, created: true}`; nama yang sama (tidak peka kapital) dipakai lagi → 200 `created: false`. Butuh hak catat Kas & Bank |

**Aplikasi HP** (`lib/ui/screens/debt_screens.dart`, `lib/data/debts_api.dart`, `lib/state/debts_state.dart`, tes `test/debts_flow_test.dart`):
- Catatan › Hutang & Piutang: saklar Piutang | Hutang, kartu ringkasan (belum lunas, lewat jatuh tempo, jumlah catatan), chip Belum lunas / Lunas / Semua, cari (jeda ketik), daftar berkursor. Ketuk pinjaman → rincian pinjaman; nota → rincian penjualan (Terima pembayaran); tagihan → rincian pembelian (Bayar tagihan). Daftar dimuat ulang setelah form/pembayaran.
- Kasbon karyawan: pilih dari `employees`, tambah karyawan baru (`POST /ops/employees`, bila `can.add_employee`), atau ketik nama bebas.
- Pelanggan baru di "Penjualan bayar nanti" (bila `can.add_customer`): dikirim dulu sebagai item `customer` di `POST /sync/push` (satu item, `client_uuid` tetap bila simpan diulang) → `customer_id`, lalu `POST /ops/debts/sales`.

## 9d. Stok opname & penyesuaian stok 🏢 (aplikasi ≥ 1.0.13)
Hitung fisik, barang rusak/kedaluwarsa/hilang, dan pemakaian bahan dari HP, lewat stok opname yang sama dengan web (`InventoryService::postOpname`). Kode: `App\Http\Controllers\Api\V1\InventoryOpsController`; tes: `backoffice/tests/Feature/Mobile/MobileStockAndPurchaseOrderTest.php`; aplikasi: `lib/data/stock_ops_api.dart`, `lib/ui/screens/stock_ops_screens.dart` (Catatan › Stok opname, menu Catat › Stok opname & penyesuaian). Menu tampil bila `menus.stock_opname` (`ViewAny:StockOpname`).

| Endpoint | Isi |
|---|---|
| `GET /ops/stock/options` | `warehouses[{id, code, name, is_default}]`, `default_warehouse_id`, `reasons[{value: hitung|rusak|pemakaian, label}]`, `locked` (`{stock: {label, message}}` bila paket tanpa fitur stok; `[]` bila tidak dikunci), `can {create, post}` (`post` = hak `post-stock-opname`) |
| `GET /ops/stock/products?q=&warehouse_id=` | Barang yang bisa dihitung (barang & bahan baku aktif, bukan jasa/menu resep, **termasuk yang tidak tampil di kasir**), maks. 500, urut nama: `{id, name, sku, kind (product\|raw_material), kind_label ("Barang"/"Bahan baku", server Desember 2026), unit (satuan dasar), tracks_stock, stock (qty gudang, satuan dasar), unit_cost (HPP rata-rata / harga modal per satuan dasar), units[{name, factor}]}`. `units[0]` = satuan dasar (factor 1) + satuan barang + satuan baku yang **lebih besar** (kg untuk gram, lusin untuk pcs). `warehouse_id` kosong = gudang utama |
| `GET /ops/stock/opnames?cursor=&limit=` | `data[]` terbaru dulu + `next_cursor`; baris = `{id, number ("Draft #12" bila draf), date, status: draft|posted|void, status_label: Draf|Diposting|Dibatalkan, warehouse, notes, items_count, total_adjustment, created_by}` |
| `POST /ops/stock/opnames` | `reason`, `date`, `warehouse_id?`, `notes?` (maks. 500), `items[{product_id (unik), counted? | change?, unit?, unit_cost?, notes?}]` (1–300). `hitung` → `counted` (jumlah fisik ≥ 0); `rusak`/`pemakaian` → `change` negatif (aplikasi mengisi jumlah positif, mengirim minus). `unit` dari `units[]` (kosong = satuan dasar); `counted`/`change`/`unit_cost` dalam satuan itu. `unit_cost` hanya berarti untuk stok yang bertambah. Berhak posting → langsung diposting; tanpa hak → draf. Jawab `201 {opname, message}` |
| `GET /ops/stock/opnames/{id}` | `{opname: {…baris daftar…, items[{product_id, name, unit (satuan saat dihitung), base_unit, system_quantity, counted_quantity, difference, adjustment_value, notes}], can {post, void, delete}}}`. Qty di `items[]` dalam **satuan dasar** |
| `POST /ops/stock/opnames/{id}/post` | Posting draf (stok sistem dihitung ulang saat posting) → `{opname, message: "Stok opname … diposting"}` |
| `POST /ops/stock/opnames/{id}/void` | `{reason}` (wajib, maks. 200) → stok kembali; `{opname, message}` |
| `DELETE /ops/stock/opnames/{id}` | Hapus draf → `{ok, message: "Draf stok opname dihapus"}` |

`message` simpan: hitung "Stok opname {no} diposting · selisih Rp …", rusak "Barang rusak tercatat ({no}) · kerugian Rp …", pemakaian "Pemakaian bahan tercatat ({no}) · Rp …", draf "Disimpan sebagai draf. Minta pengguna dengan hak posting stok opname untuk mempostingnya."

Akun lawan: hitung & rusak → Penyesuaian Persediaan; pemakaian → HPP. `notes` tersimpan diawali "Hitung fisik / Barang rusak/kedaluwarsa/hilang / Pemakaian bahan (aplikasi HP) · {catatan}" — daftar & rincian **tidak** mengirim `reason`; aplikasi membaca jenisnya dari awalan `notes` (opname dari web = hitung).

| HTTP | `code` | Arti |
|---|---|---|
| 403 | `fitur_terkunci` | Simpan saat paket tanpa fitur stok (`options.locked.stock`); aplikasi menampilkan "Fitur tidak tersedia pada paket ini" + pesannya, bukan galat |
| 403 | `tidak_berhak` | Tanpa hak lihat/catat/posting/batal/hapus opname |
| 422 | `ditolak_pembukuan` | Aturan pembukuan, mis. "Stok Tepung hanya 2 kg, tidak bisa dikurangi sebanyak itu.", "Satuan "gram" tidak dikenal untuk Tepung.", periode ditutup |
| 422 | `tidak_ditemukan` | `warehouse_id` tidak ada |

## 9e. Pesanan pembelian (PO) 🏢 (aplikasi ≥ 1.0.13)
Buat & kirim PO ke pemasok, terima barang (sebagian), tutup PO, lewat `PurchaseOrderService` yang sama dengan web; persetujuan bertingkat tetap berlaku. Kode: `App\Http\Controllers\Api\V1\PurchaseOrderController`; tes: `MobileStockAndPurchaseOrderTest.php`; aplikasi: Catatan › Pesanan pembelian, menu Catat › Pesanan pembelian (PO). Menu tampil bila `menus.purchase_orders` (`ViewAny:Bill`); hak mengikuti tagihan pemasok (buat & terima = `Create:Bill`, kirim & tutup = `Update:Bill`, hapus draf = `Delete:Bill`). Semua endpoint menjawab 403 `fitur_terkunci` bila paket tanpa fitur PO.

| Endpoint | Isi |
|---|---|
| `GET /ops/purchase-orders?status=&q=&cursor=&limit=` | `status`: `open` (dikirim/diterima sebagian) · `draft` · `done` (sudah diterima/ditutup) · `all` (bawaan server; aplikasi membuka `open`). `q` = nomor PO atau nama pemasok. Baris = `{id, number ("Draft PO #5" bila draf), date, expected_date, status: draft|ordered|partially_billed|billed|closed, status_label: Draft|Menunggu barang|Diterima sebagian|Sudah diterima|Ditutup, supplier, total, items_count, received_percent}` + `next_cursor` |
| `POST /ops/purchase-orders` | `supplier_id` **atau** `supplier_name` (nama yang sudah ada, tanpa beda huruf besar/kecil, memakai pemasok itu; nama baru dibuat bila berhak `Create:Supplier`, kalau tidak 403 `tidak_berhak`), `date`, `expected_date?` (≥ `date`), `warehouse_id?`, `notes?` (maks. 1000), `lines[{product_id, quantity (> 0), unit?, unit_price (≥ 0), tax_rate? (0–100)}]` (1–100). Harga tanpa pajak (`line_total` = qty × harga + pajak). Langsung dikirim ke pemasok bila berhak dan tanpa persetujuan; selain itu draf. Jawab `201 {order, message}` |
| `GET /ops/purchase-orders/{id}` | `{order: {…baris daftar…, supplier_id, warehouse, notes, subtotal, tax_total, pending_approval, close_reason, items[{id, product_id, description, unit, quantity, received_quantity, remaining_quantity, unit_price, tax_rate, line_total}], bills[{id, number, date, status, total}], can {order, receive, close, delete}}}` |
| `POST /ops/purchase-orders/{id}/order` | Kirim draf ke pemasok (nomor PO dibuat) → `{order, message}` |
| `POST /ops/purchase-orders/{id}/receive` | `lines[{id (baris PO), quantity (≥ 0, ≤ sisa)}]` (kosong = semua sisa), `supplier_reference?` (no. surat jalan/nota, maks. 100). Tagihan pemasok dibuat (tanggal **hari ini**, jatuh tempo 30 hari; tidak ada isian tanggal) lalu diposting bila berhak (stok bertambah) atau diajukan persetujuan. Jawab `201 {order, bill {id, number, status, total}, message}` — "Barang diterima · tagihan {no} · stok bertambah" / "Tagihan penerimaan menunggu persetujuan atasan" / "Tagihan penerimaan tersimpan sebagai draf · stok bertambah setelah diposting atasan" |
| `POST /ops/purchase-orders/{id}/close` | `{reason}` (wajib, maks. 200): sisa dianggap tidak jadi dikirim → `{order, message: "PO ditutup"}` |
| `DELETE /ops/purchase-orders/{id}` | Hapus draf → `{ok, message: "Draf PO dihapus"}` |

Pilihan form PO di aplikasi: pemasok dari `GET /ops/options` (`suppliers[]`), barang dari `GET /ops/stock/products` (hanya `tracks_stock`; harga beli awal = `unit_cost` × isi satuan). `ops/stock/products` boleh dibuka oleh yang berhak lihat stok opname, membuat PO, **atau** (server Desember 2026) membuat tagihan pemasok — form Tagihan pemasok aplikasi ≥ 1.0.15 memakai daftar ini juga (sebelumnya katalog kasir di HP, yang hanya berisi barang "Tampilkan di POS"); bila tetap ditolak (server lama), aplikasi memakai barang stok tersimpan di HP. Rincian tagihan penerimaan dibuka di `/ops/tagihan/{id}` (`GET /ops/bills/{id}`).

| HTTP | `code` | Arti |
|---|---|---|
| 403 | `fitur_terkunci` | Paket tanpa fitur PO (aplikasi menampilkan "Fitur tidak tersedia pada paket ini" + pesannya) |
| 403 | `tidak_berhak` | Tanpa hak lihat/buat/kirim/terima/tutup/hapus PO |
| 404 | `tidak_ditemukan` | PO tidak ada / milik perusahaan lain |
| 422 | `ditolak_pembukuan` | Mis. "Qty Biji kopi melebihi sisa PO yang belum ditagih (6).", "Satuan "x" tidak dikenal untuk …", "Tidak ada sisa PO yang bisa ditagih.", "PO ini sudah dikirim ke pemasok." |

## 9f. Katalog 🏢 (aplikasi ≥ 1.0.13)
Kelola barang, bahan baku, jasa, kategori, foto (unggah/AI), satuan lain, harga bertingkat, komposisi/resep, dan add-on/topping dari aplikasi, dengan aturan yang sama dengan form Katalog web (`App\Http\Controllers\Api\V1\CatalogController`, `App\Services\Mobile\MobileCatalogService`, tes `backoffice/tests/Feature/Mobile/MobileCatalogTest.php`). Klien: `android/lib/data/catalog_api.dart`, `lib/state/catalog_state.dart`, `lib/ui/screens/catalog_screens.dart` (Catatan › Katalog, `/katalog/baru/:type`, `/katalog/barang/:id`, `/katalog/kategori`). Hak = policy web `ProductService` / `ProductCategory`; tidak berhak → 403 `tidak_berhak`. Menu tampil bila `menus.catalog`. Kasir HP menerima perubahan lewat sinkron biasa (aplikasi memicu sinkron setelah simpan/hapus/foto/kategori).

| Endpoint | Isi |
|---|---|
| `GET /catalog/options` | `types[] {value: product\|raw_material\|service, label, goods, show_in_pos}`, `categories[] {id, name, sort, products_count}`, `units[]` (satuan yang dipakai + bawaan), `customer_levels[] {id, name}`, `pickable[]` (barang aktif untuk komposisi/add-on, maks. 2000: `{id, name, sku, type, goods, unit, price, units[{name, factor}]}`, `units[0]` = satuan dasar, juga satuan lain & satuan baku sedimensi mis. `ml` untuk bahan per liter), `tax {name, rate}`, `locked {price_tiers?, recipes?, addons?, ai_product_photos?: {label, message}}` (`{}` bila tidak ada), `ai_photo {available, coins: "15", styles[{value, label}]}`, `can {create, update, delete, manage_categories}` |
| `GET /catalog/products?type&category_id&status=active\|inactive\|all&q&cursor&limit` | Urut nama (default semua status, `limit` 1–100, default 50). Baris: `id, name, sku, type, kind_label, category {id, name}\|null, unit, price, stock` (semua gudang; `null` bila stok tidak dikelola), `is_active, show_in_pos, has_composition, addons_count, has_photo, photo_url, photo_thumb_url, photo_version, updated_at` + `next_cursor` |
| `GET /catalog/products/{id}` | `product` = baris + `category_id, barcode, uses_company_tax, tax_rate, cost_price, track_inventory, minimum_stock, description, recipe_stock, type_locked, track_inventory_locked, units[{name, factor, price, purchase_price}], price_tiers[{unit, customer_level_id, level, min_quantity, price}], components[{component_id, name, base_unit, unit, unit_factor, quantity, stock_formula}], addons[{addon_id, name, base_unit, unit, unit_factor, quantity, price}], can {update, delete, delete_blocker, ai_photo}`. `quantity` komposisi/add-on dalam satuan pilihan (`unit`) |
| `POST /catalog/products` · `PUT /catalog/products/{id}` | `type`, `name`, `category_id` **atau** `category_name` (dibuat bila belum ada), `sku?` (kosong = dibuat server, mis. `BHN-00001`), `barcode?`, `unit`, `price` (wajib kecuali bahan baku), `cost_price?`, `uses_company_tax?` / `tax_rate?`, `is_active?`, `show_in_pos?` (bawaan per jenis), `track_inventory?` (bahan baku selalu ya, jasa selalu tidak, terkunci setelah ada mutasi stok), `minimum_stock?`, `description?`, `units[{name, factor, price?, purchase_price?}]` (barang/bahan saja), `price_tiers[{unit?, customer_level_id?, min_quantity, price}]`, `components[{component_id (barang/bahan), quantity, unit?, stock_formula?}]` (`stock_formula` server Desember 2026, aplikasi ≥ 1.0.16: **Formula stok** — `true` = bahan menentukan stok menu resep; `false` (mis. box kardus) = tetap dipotong & masuk HPP saat terjual, tidak membuat menu habis, dan kekurangannya disesuaikan otomatis saat dijual. Tidak dikirim = centang lama bahan itu dipertahankan, bahan baru `true`), `addons[{addon_id, quantity?, unit?, price?}]` (harga tambahan, bawaan 0). Bagian yang **tidak dikirim** tidak diubah; bagian yang dikunci paket diabaikan server. → 201/200 `{product, message}` ("Kopi susu ditambahkan ke katalog" / "… disimpan") |
| `DELETE /catalog/products/{id}` | `{ok, message}`; sudah dipakai transaksi/resep → 422 `sudah_dipakai` dengan alasan (sama dengan `can.delete_blocker`: "… Nonaktifkan saja …") |
| `POST /catalog/products/bulk-category` (server Desember 2026, aplikasi ≥ 1.0.18) | Hak `can.update`. `{ids: int[] (1–1000), category_id: int\|null}` (kunci wajib; `null` = Tanpa kategori). Id perusahaan lain diabaikan; kategori tidak dikenal → 404. → `{ok, count, category {id, name}\|null, message: "2 barang dipindah ke Kopi"}` (`count` = yang benar-benar berubah). Barang yang dipindah terkirim ulang di sinkron berikutnya |
| `POST /catalog/products/{id}/duplicate` (server Desember 2026, aplikasi ≥ 1.0.18) | Hak `can.create`. `{name?: string\|null (≤ 150)}`, bawaan "{nama} (salinan)". Disalin: jenis, kategori, harga, pajak, satuan lain, harga bertingkat (termasuk level), komposisi, add-on, `is_bundle`, foto, dsb. Tidak disalin: stok (0), riwayat stok, SKU (dibuat baru), barcode (kosong); bagian yang dikunci paket juga tidak. → 201 `{product: rincian, message: "Kopi susu (salinan) ditambahkan ke katalog"}` |
| `POST /catalog/products/{id}/photo` (multipart `photo`) · `DELETE …/photo` | JPG/PNG/WebP maks. 2 MB (422 `errors.photo`). → `{product: baris, message}` |
| `POST /catalog/products/{id}/photo/ai` | `{style?: studio\|table\|lifestyle, notes? (≤ 300), use_current_photo?}`; koin dipotong hanya bila berhasil (biaya `options.ai_photo.coins`), batas 10/menit. Galat: 422 `koin_kurang`, 422 `foto_gagal`, 403 `fitur_terkunci`. → `{product, message: "Foto AI dipasang"}` |
| `GET /catalog/categories` | `data[] {id, name, sort, products_count}` |
| `POST /catalog/categories` · `PUT /catalog/categories/{id}` | `{name (≤ 80, spasi dirapikan), sort?}`; nama sama → 422 `errors.name` ("Kategori dengan nama ini sudah ada."). → `{category, message}` |
| `DELETE /catalog/categories/{id}` | Barangnya menjadi tanpa kategori. → `{ok, message}` |

**Paket / bundling** (server Desember 2026, aplikasi ≥ 1.0.18): baris & rincian punya `is_bundle` (bool); `track_inventory_locked` juga `true` untuk paket. `POST`/`PUT` menerima `is_bundle?` (tidak dikirim/`null` = tetap; diabaikan bila `recipes` dikunci paket; bahan baku tidak bisa jadi paket). `true` → Kelola stok dipaksa mati (sisa stok dinolkan opname otomatis) dan minimal satu isi wajib, selain itu 422 `ditolak` "Isi paket belum diisi. Tambahkan minimal satu barang.". Stok & HPP seperti menu resep; struk satu baris (nama + harga paket), isinya hanya dicetak di list dapur.

Galat aturan katalog (bahan = barang itu sendiri, satuan takaran tidak dikenal, kategori/level hilang, harga jual kosong) → 422 `ditolak` dengan `message`; validasi → 422 `errors` (`name`, `sku`, `barcode`, `units.0.factor`, `components.0.component_id`, …). Angka dikirim sebagai string (`"18000"`, `"200.000000"`).

**Aplikasi (1.0.13).** Catatan › Katalog: cari (nama/SKU/barcode), chip kategori + jenis, baris dengan foto/SKU/stok/harga/Nonaktif, berkursor; tombol **Kategori** dan **Tambah** (pilih Barang · Bahan baku · Jasa) sesuai `can`. Form barang: jenis (terkunci bila `type_locked`), nama, kategori (boleh ketik baru → `category_name`), harga jual + satuan (pilihan `units`), harga modal, kelola stok, stok minimum, tampil di kasir, pajak perusahaan/tarif khusus, aktif, SKU, barcode, keterangan; bagian buka-tutup **Satuan lain**, **Harga bertingkat** (level pelanggan), **Komposisi / resep** (bahan dari `pickable` + satuan takaran bahannya), **Add-on/Topping** (jumlah, satuan, harga tambahan "+Rp"). Bagian di `locked` tampil bergembok "Fitur tidak tersedia pada paket ini. …" dan tidak dikirim. Setelah barang baru disimpan, layar berganti ke form ubah (`/katalog/barang/{id}`) supaya foto bisa ditambahkan: ambil foto / galeri (unggah multipart), hapus foto, **Buat foto dengan AI** (gaya, catatan, biaya koin). Hapus hanya bila `can.delete`; `can.delete_blocker` tampil sebagai kotak terkunci.

**Aplikasi (1.0.18).** Daftar katalog: **tekan lama** sebuah baris untuk mulai memilih (hanya bila `can.update`); kotak centang per baris, ketuk = pilih/lepas, **Pilih semua** = semua barang di filter sekarang (halaman berikutnya ikut dimuat, maks. 1000; ditekan lagi saat semua terpilih = lepas semua). **Pindah kategori**: pilihan "Tanpa kategori", kategori yang ada, atau ketik kategori baru (bila `can.manage_categories`; dibuat dulu lewat `POST /catalog/categories`) → `bulk-category`, pesan server tampil, daftar dimuat ulang. **Duplikat** (bila `can.create`): dari bilah pilihan saat satu barang terpilih, atau menu ⋮ di form ubah; dialog nama berisi "{nama} (salinan)" → form ubah salinannya terbuka. Form barang (jenis Barang): saklar **Paket / bundling** di bagian Komposisi; nyala → judul "Isi paket", tombol "Tambah isi paket", Kelola stok mati & terkunci, simpan ditolak di HP bila isi kosong; `is_bundle` dikirim hanya bila bagian resep tidak dikunci paket.

## 9g. Rekonsiliasi Kas & Bank 🏢 (aplikasi ≥ 1.0.15)
Sama dengan web › Rekonsiliasi Kas & Bank (cara baru 2026-12-01, `BankReconciliationService`): isi **saldo sebenarnya** (uang di laci / saldo rekening), selisihnya langsung dijurnal ke **7-3000 Selisih Rekonsiliasi Kas** (kurang = beban, lebih = pendapatan); cocok = tanpa jurnal. Salah catat → batalkan **rekonsiliasi terakhir** akun itu (jurnal dibalik). Kode: `App\Http\Controllers\Api\V1\ReconciliationController`; tes `backoffice/tests/Feature/Mobile/MobileReconciliationTest.php`; aplikasi `lib/data/reconciliation_api.dart`, `lib/ui/screens/reconciliation_screens.dart`, tes `test/ops_1015_test.dart`. Menu tampil bila `menus.reconciliation` (hak posting jurnal); dikunci paket bila fitur `bank_reconciliation` tidak termasuk paket. Online saja.

| Endpoint | Isi |
|---|---|
| `GET /ops/reconciliations/options` | `accounts[{id, code, name, book_balance (saldo di buku hari ini), last: {date, actual_balance, difference}\|null}]` (akun kas/bank aktif), `default_account_id` (Kas), `difference_account` ("7-3000 — Selisih Rekonsiliasi Kas"), `locked` (`{bank_reconciliation: {label, message}}` atau `[]`), `can {create}` |
| `GET /ops/reconciliations?account_id=&cursor=&limit=` | Riwayat terbaru dulu + `next_cursor`. Baris: `{id, account {id, name}, date, book_balance, actual_balance, difference (sebenarnya − buku), status completed\|canceled\|draft (cara lama), status_label Tercatat\|Dibatalkan\|Belum selesai (cara lama), notes, journal_number, recorded_by, recorded_at, cancel_reason, canceled_by, can_cancel, cancel_blocker}` |
| `GET /ops/reconciliations/preview?account_id=&date=&actual_balance=` | `{book_balance, difference}` (tidak mencatat apa pun; `difference` null bila `actual_balance` kosong) |
| `POST /ops/reconciliations` | `account_id`, `date` (≤ hari ini), `actual_balance` (≥ 0), `notes?` (≤ 500) → 201 `{reconciliation, message}`: "Cocok. …", "Tercatat. Uang kurang Rp … dicatat sebagai beban selisih kas.", "Tercatat. Uang lebih Rp … dicatat sebagai selisih kas (laba bertambah)." |
| `POST /ops/reconciliations/{id}/cancel` | `{reason}` (wajib, ≤ 150) → `{reconciliation, message}`; bukan yang terbaru → 422 `ditolak_pembukuan` ("… Batalkan yang terbaru dulu") |

| HTTP | `code` | Arti |
|---|---|---|
| 403 | `fitur_terkunci` | Simpan/batalkan saat paket tanpa fitur rekonsiliasi |
| 403 | `tidak_berhak` | Tanpa hak posting jurnal |
| 404 | `tidak_ditemukan` | Akun/rekonsiliasi tidak ada |
| 422 | `ditolak_pembukuan` | Periode ditutup, ada rekonsiliasi lebih baru, tanggal setelah hari ini, … |

## 9h. Kirim stok antar perusahaan 🏢 (aplikasi ≥ 1.0.18)
Kirim stok dari gudang ke perusahaan lain dalam **Akun Usaha yang sama** (`business_account_id` sama, keduanya masih buka), dinilai **harga modal (HPP rata-rata) tanpa PPN**. Pengirim: begitu dikirim stok keluar dari gudang (Piutang Antar Perusahaan / Persediaan) dan status **Dalam perjalanan**. Penerima **memeriksa dulu**: **Terima** (jumlah per baris boleh lebih sedikit dari yang dikirim; kekurangannya dicatat otomatis sebagai Selisih Persediaan di penerima, hutangnya tetap penuh) atau **Tolak** (alasan wajib). Pengirim bisa **Batalkan** sebelum diterima. Tolak / Batalkan membalik sisi pengirim (stok kembali ke gudang asal). Setiap kiriman ada dua kali: baris `out` di pengirim (nomor `KRM/YYYY/MM/0001`) dan baris `in` di penerima (`TRM/…`); `reference_number` = nomor di perusahaan pasangannya. Kode: `App\Http\Controllers\Api\V1\IntercompanyTransferController` + `IntercompanyTransferService` (sama dengan web); tes `backoffice/tests/Feature/Mobile/MobileIntercompanyTransferTest.php`; aplikasi `lib/data/stock_ops_api.dart` (bagian Kirim stok antar perusahaan), `lib/ui/screens/intercompany_screens.dart` (bagian dari `stock_ops_screens.dart`), tes `test/intercompany_test.dart`. Menu tampil bila `menus.intercompany_stock`. Online saja; setelah kirim / terima / tolak / batal aplikasi menarik data (`sync/pull`) supaya stok kasir ikut berubah.

Status: `draft` (hanya web), `in_transit` "Dalam perjalanan", `received` "Diterima", `rejected` "Ditolak", `canceled` "Dibatalkan" — aplikasi **selalu** menampilkan `status_label` dari server. Angka berupa string: uang 2 desimal (`"48000.00"`), jumlah 6 desimal (`"3.500000"`, **satuan dasar** barang pengirim, tanpa pilihan satuan).

| Endpoint | Isi |
|---|---|
| `GET /ops/intercompany/options` | `{available, locked ({intercompany_stock: {label, message}} atau [] ), warehouses[{id, code, name, is_default}] (gudang perusahaan ini), default_warehouse_id, companies[{id, name}] (tujuan yang sah), incoming_count (kiriman masuk menunggu Terima), can {create, send, receive}}`. `can.create` false bila tidak ada tujuan, tanpa hak `post-stock-opname`, atau paket terkunci |
| `GET /ops/intercompany/products?warehouse_id=&q=` | Barang aktif yang stoknya dikelola dan **ada stoknya (> 0)** di gudang itu (kosong = gudang utama), maks. 500: `{warehouse_id, data[{id, name, sku, barcode, kind, kind_label, unit, stock, unit_cost}]}` (`unit_cost` = perkiraan HPP rata-rata) |
| `GET /ops/intercompany?direction=out\|in&status=&cursor=&limit=` | Terbaru dulu (tanggal, id); `limit` 1..50 (bawaan 30). `{data[Ringkasan], next_cursor, incoming_count}`. Ringkasan: `{id, number, direction, direction_label ("Kirim ke PT X" / "Dari PT X"), status, status_label, date, counterpart {id\|null, name}, warehouse {id, name}\|null, total_value, items_count}` |
| `GET /ops/intercompany/{id}` | `{transfer: Rincian}` (hanya baris perusahaan aktif; baris perusahaan lain = 404). Rincian = Ringkasan + `{reference_number, notes, reason, received_date, received_value, shortage_value, sent_by, sent_at, received_by, received_at, closed_by, closed_at, sender_missing, receiver_missing, items[Baris], can {send, cancel, receive, reject, dismiss}}`. Baris: `{id, product_id (barang perusahaan ini; null di baris masuk sebelum Terima), name, sku, barcode, unit, quantity (dikirim), received_quantity\|null, unit_cost, total_cost, received_value\|null, suggested_product {id, name, sku}\|null}` |
| `POST /ops/intercompany` | Buat **dan langsung kirim** (aplikasi tidak memakai draf): `{target_tenant_id, warehouse_id?, date? (bawaan hari ini), notes? (≤ 1000), items[{product_id, quantity > 0}] (1..200, barang tidak boleh dobel)}` → 201 `{transfer, message}` ("Stok dikirim ke PT X. Menunggu PT X menekan Terima.") |
| `POST /ops/intercompany/{id}/receive` | Penerima: `{warehouse_id? (bawaan gudang utama), date? (bawaan hari ini; tidak boleh sebelum tanggal kirim), items[{id, received_quantity (0..dikirim), product_id (id barang sendiri yang stoknya dikelola, atau "new" / null = buat barang baru dari data pengirim)}]}`; baris yang tidak dikirim = diterima penuh ke `suggested_product` (atau barang baru) → `{transfer, message}` |
| `POST /ops/intercompany/{id}/reject` | Penerima, sebelum Terima: `{reason}` (wajib, ≤ 200; kosong → 422 `errors.reason`) → `{transfer, message}` |
| `POST /ops/intercompany/{id}/cancel` | Pengirim, sebelum Terima: `{reason?}` (≤ 200) → `{transfer, message}`; sudah diterima → 422 `ditolak_pembukuan` |
| `POST /ops/intercompany/{id}/dismiss` | Penerima, hanya bila `sender_missing` terisi (pengirim ditutup / datanya dihapus): tanpa body, status jadi `canceled`, stok & jurnal tidak berubah → `{transfer, message}` |

`suggested_product` (hanya baris masuk yang masih di jalan) = barang penerima dengan barcode sama, kalau tidak ada nama + jenis sama; null = aplikasi memilih "Buat barang baru". `sender_missing` (baris masuk): teks untuk ditampilkan bila data pengirim sudah tidak ada; saat itu hanya `can.dismiss` yang true. `receiver_missing` (baris keluar): penerima sudah tidak ada, sebaiknya Batalkan. Tombol mengikuti `can.*`: keluar & di jalan → **Batalkan kiriman** (alasan boleh kosong); masuk & di jalan → **Terima** + **Tolak**; pengirim hilang → **Tutup kiriman**. Semua aksi butuh `post-stock-opname` di perusahaan aktif.

Aplikasi: Catatan › **Kirim antar perusahaan** (tab **Dikirim** / **Masuk**; tab Masuk terbuka dulu dan menampilkan angka bila `incoming_count` > 0, angka yang sama tampil di samping nama bagian di bilah Catatan), menu Catat › **Kirim stok ke perusahaan lain** (tampil bila `menus.intercompany_stock`, hak `Create:StockOpname` + `post-stock-opname`, dan `can.create && can.send` dari pilihan; offline: tetap tampil, formnya memberi tahu butuh internet). Form: Ke perusahaan (satu tujuan = langsung terpilih), Dari gudang (hanya bila ≥ 2 gudang), Tanggal kirim, barang dari `products` (jumlah ≤ stok), Catatan, konfirmasi "Kirim stok ke {perusahaan}?" + jumlah barang & perkiraan nilai, lalu rincian. Layar Terima: Masuk ke gudang (≥ 2 gudang), Tanggal terima (tidak sebelum tanggal kirim), per baris jumlah diterima (awal = dikirim) dan "Masuk sebagai barang" (barang yang cocok / Buat barang baru / pilih barang lain dari `GET /ops/stock/products` yang stoknya dikelola).

| HTTP | `code` | Arti |
|---|---|---|
| 403 | `fitur_terkunci` | Paket tanpa fitur Kirim stok antar perusahaan (aplikasi menampilkan "Fitur tidak tersedia pada paket ini") |
| 403 | `tidak_berhak` | Tanpa hak lihat / posting stok opname |
| 404 | `tidak_ditemukan` | Kiriman tidak ada di perusahaan aktif |
| 422 | `ditolak_pembukuan` | Tujuan tidak sah, stok kurang, barang tidak dikelola stoknya, periode ditutup, gudang nonaktif, status sudah berubah, jumlah di luar batas, satuan tidak dikenal di barang pilihan — tampilkan `message` apa adanya |

## 10. Contoh cepat (curl)
```bash
TOKEN=$(curl -s -X POST http://localhost:8000/api/v1/auth/login -H 'Accept: application/json' \
  -d email=owner@contoh.id -d password=rahasia -d device_name='HP Tes' -d device_uid=hp-tes-0001 | jq -r .token)
curl -s http://localhost:8000/api/v1/sync/pull -H "Authorization: Bearer $TOKEN" -H 'X-Tenant: 1' -H 'Accept: application/json' | jq '.device, .products.ids'
curl -s -X POST http://localhost:8000/api/v1/pos/number-blocks -H "Authorization: Bearer $TOKEN" -H 'X-Tenant: 1' -H 'Accept: application/json'
curl -s http://localhost:8000/api/v1/ai/overview -H "Authorization: Bearer $TOKEN" -H 'X-Tenant: 1' -H 'Accept: application/json' | jq '.teams[].name, .coins'
curl -s 'http://localhost:8000/api/v1/reports/sales/summary?period=hari_ini' -H "Authorization: Bearer $TOKEN" -H 'X-Tenant: 1' -H 'Accept: application/json' | jq '.totals, .payments'
RUN=$(curl -s -X POST http://localhost:8000/api/v1/ai/messages -H "Authorization: Bearer $TOKEN" -H 'X-Tenant: 1' -H 'Accept: application/json' \
  -F 'text=kopi susu 2 tunai' -F 'attachments[]=@nota.jpg' | jq -r .run_id)
curl -s http://localhost:8000/api/v1/ai/runs/$RUN -H "Authorization: Bearer $TOKEN" -H 'X-Tenant: 1' -H 'Accept: application/json' | jq '.status, .proposals[].title'
curl -s 'http://localhost:8000/api/v1/records/sales?status=outstanding&limit=5' -H "Authorization: Bearer $TOKEN" -H 'X-Tenant: 1' -H 'Accept: application/json' | jq '.data[].number, .next_cursor'
curl -s http://localhost:8000/api/v1/records/sales/1/pdf -H "Authorization: Bearer $TOKEN" -H 'X-Tenant: 1' -o invoice.pdf
curl -s 'http://localhost:8000/api/v1/help/search?q=struk' -H "Authorization: Bearer $TOKEN" -H 'Accept: application/json' | jq '.results[].title'
curl -s http://localhost:8000/api/v1/help/media/videos/demo.mp4 -H "Authorization: Bearer $TOKEN" -H 'Range: bytes=0-1023' -o /dev/null -w '%{http_code}\n'
curl -s 'http://localhost:8000/api/v1/records/cash?from=2026-10-01&to=2026-10-31' -H "Authorization: Bearer $TOKEN" -H 'X-Tenant: 1' -H 'Accept: application/json' | jq '.accounts, .data[0]'
```
