# Merilis Infois POS ke Google Play dan App Store

Aplikasi HP Infois didistribusikan lewat Google Play (keputusan pemilik, 2026-10-11) dan
App Store untuk iPhone (bagian 7). Tidak ada unduhan APK dari website atau landing.
Kode Android dan iPhone sama (`lib/`); folder `ios/` hanya proyek pembungkus iPhone.

## 1. Kunci (keystore)

| Apa | Di mana |
|---|---|
| Keystore rilis | `~/infois-keys/infois-release.jks` (alias `infois`) |
| Kata sandi & lokasi | `android/key.properties` (`storeFile`, `storePassword`, `keyAlias`, `keyPassword`) |

- `key.properties` dan `*.jks` **tidak ikut Git** (lihat `android/.gitignore`). Jangan pernah
  menyalin kata sandinya ke chat, issue, atau dokumen.
- **Simpan cadangan folder `~/infois-keys/` dan `key.properties`** di tempat aman (mis. pengelola
  kata sandi + penyimpanan terenkripsi). Hilang kunci unggah = harus minta reset ke Google.
- Tanpa `key.properties`, build rilis jatuh ke kunci debug supaya tetap bisa dibangun di mesin
  lain. AAB seperti itu **ditolak** Play Console, jadi selalu bangun di mesin yang punya kuncinya.

### Play App Signing

Saat membuat aplikasi di Play Console, aktifkan **Play App Signing** (default untuk aplikasi baru):

- Google menyimpan **kunci penandatanganan aplikasi** (app signing key).
- Kunci kita (`infois-release.jks`) menjadi **kunci unggah** (upload key): setiap AAB yang
  diunggah harus ditandatangani dengan kunci ini.
- Pilih "Use Google-generated key" (paling sederhana), atau unggah kunci sendiri bila ingin
  APK yang sudah terpasang di HP tes tetap bisa diperbarui dari Play. Catatan: APK sideload
  lama yang ditandatangani `infois-release.jks` **tidak** bisa diperbarui oleh versi Play bila
  memakai kunci buatan Google: hapus dulu aplikasi lama di HP tes sebelum memasang dari Play.

## 2. Versi

Versi ada di `pubspec.yaml`: `version: <versionName>+<versionCode>`.

- `versionCode` (angka setelah `+`) **harus naik** di setiap unggahan ke Play (termasuk uji
  internal). Play menolak angka yang sama atau lebih kecil.
- `versionName` yang dilihat pengguna (mis. `1.1.0`). Samakan dengan
  `AppConfig.version` di `lib/core/config.dart` (dikirim sebagai `X-App-Version` dan dipakai
  server untuk `min_app_version`).

Versi saat ini **1.0.0+1** = **rilis pertama di Google Play** (keputusan pemilik 2026-10-18:
aplikasi belum pernah diunggah atau dipasang di mana pun, jadi penomoran dimulai dari 1.0.0,
build 1). Nomor 1.1.0+2 dan 1.2.0+3 sebelumnya hanya build uji internal dan tidak dipakai lagi.
APK uji lama (1.2.0+3) yang mungkin masih ada di HP tes harus **dihapus dulu** sebelum memasang
build ini (versionCode lebih kecil tidak bisa dipasang di atasnya).

Isi 1.0.0 (Infois POS): nama aplikasi **Infois POS** (package tetap `id.infois.infois`), foto
barang di kasir (cache offline), chip **Kategori** (menggantikan chip satuan), **scan barcode
dengan kamera** (izin `CAMERA` baru, lihat `play/data-safety.md`) + scanner Bluetooth/USB tanpa
keyboard layar, tampilan kasir baru, perbaikan keyboard yang muncul sendiri, ditambah semua fitur
build uji sebelumnya (Pusat Bantuan, verifikasi dua langkah, pesan pemeliharaan, Akun Usaha).

Server: `INFOIS_MOBILE_MIN_VERSION` (default `1.0.0`) **tidak boleh** lebih tinggi dari 1.0.0,
kalau tidak aplikasi menampilkan "Versi aplikasi ini sudah lama".

Contoh rilis berikutnya: ubah ke `1.0.1+2`, lalu `AppConfig.version = '1.0.1'`.

**1.1.0+2** (2026-10-25, untuk uji tertutup setelah 1.0.0+1): **Input AI** di kasir (ketik, tahan untuk
bicara, atau foto pesanan → langsung masuk keranjang; online saja, memakai koin perusahaan) dan kode
scan/ketik yang hanya cocok dengan barang nonaktif ditolak ("Barang ini sudah dinonaktifkan.").
Server harus sudah punya `POST /api/v1/pos/ai-input` sebelum build ini dirilis.

**1.1.0+2 — tambahan 2026-11-02** (1.1.0+2 belum dirilis/diunggah, jadi isi ini masuk ke build yang sama;
AAB lama di `~/Desktop/Infois-POS-PlayStore/1-AAB-rilis/infois-1.1.0+2.aab` sudah usang, bangun ulang):
- **Tablet kasir bersama (PIN)**: tablet login penuh sekali, lalu tiap kasir membuka dengan pilih nama +
  PIN 6 angka (Akun › Kunci dengan PIN; kunci otomatis setelah ditinggal). Satu database per tablet:
  pesanan tersimpan dan antrean kirim dipakai bersama, tiap transaksi tercatat atas nama kasirnya.
- **Operasional harian** (tombol **Catat** di tab Catatan): catat/ubah/hapus biaya, tagihan pemasok
  (barang stok + biaya lain, bisa langsung dibayar), uang masuk/keluar/pindah rekening, bayar tagihan,
  terima pembayaran pelanggan; tombol Ubah/Hapus mengikuti hak akses dan kunci (cut off, disetujui,
  sudah dibayar) seperti di web.
- Layar **Masuk** baru: separuh layar panel brand seperti halaman masuk dashboard.
- **Tablet miring nyaman dipakai**: navigasi pindah ke bilah samping kiri dan bilah atas jadi satu baris;
  kasir tetap dua panel (katalog + pesanan) dengan tata letak padat di tablet 7–8"; layar Bayar
  rincian kiri + keypad kanan.
- **Catatan**: Penjualan, Pembayaran, Pembelian, dst. di bilah samping (tablet/miring selalu tampil,
  HP tegak dari tombol menu).
- **Unduh PDF** di setiap laporan (format resmi seperti PDF laporan web, periode yang dipilih).
Server harus sudah punya `/api/v1/pin/*`, `/api/v1/ops/*` (backoffice main, migrasi
`2026_11_02_100000_add_mobile_pin`) dan `?format=pdf` di `/api/v1/reports/*` sebelum build ini dirilis.

**1.0.1+2** (2026-11-10, keputusan pemilik): build yang dirilis sebagai pembaruan pertama setelah
1.0.0+1 memakai nomor **1.0.1** (naik satu), versionCode 2. Isinya semua yang tercatat di atas
sebagai "1.1.0+2" (nomor 1.1.0 dan 1.1.0+3 tidak pernah diunggah ke Play dan tidak dipakai lagi).
Kontrak API dicek ulang terhadap server produksi (semua endpoint `/api/v1` yang dipanggil aplikasi
ada). Aplikasi tidak memakai webhook pembayaran (`/api/webhooks/midtrans`, `/api/webhooks/doku`):
itu jalur server ↔ payment gateway, terpisah dari `/api/v1`. Setelah rollout Play selesai, set
`INFOIS_MOBILE_LATEST_VERSION=1.0.1` di `.env` backoffice (biarkan `INFOIS_MOBILE_MIN_VERSION=1.0.0`
dan `INFOIS_MOBILE_CLOSED_CODE_MIN_VERSION=1.0.0`).

**1.0.2+4** (2026-11-21; dulu direncanakan 1.0.2+3, tetapi Play Console menolak: "Version code 3 has already been used", jadi versionCode naik ke 4 pada 2026-11-25. AAB → `~/Desktop/Infois-POS-PlayStore/1-AAB-rilis/infois-1.0.2+4.aab`, ditandatangani kunci unggah CN=Infois; isi sama dengan build 1.0.2+3): **harga bertingkat per level pelanggan** (Member, Reseller,
Agen: `level_tiers` barang + `level_id` pelanggan, lihat API.md › sync/pull), daftar **Harga
bertingkat** di lembar barang (baris yang berlaku disorot), keterangan "harga grosir" / "harga
{level}" di baris pesanan, nama level di samping nama pelanggan, dan chip catatan cepat ("Tanpa
gula", "Pedas", …) dihapus (catatan barang tetap isian bebas). Database HP naik ke versi 4: tarikan
pertama setelah pembaruan selalu penuh. Server harus sudah mengirim `level_tiers` dan `level_id`
(backoffice dengan migrasi `2026_11_22_100000_create_customer_levels_table`) sebelum build ini
dirilis; server lama tetap bisa dipakai (tanpa harga level). Setelah rollout, set
`INFOIS_MOBILE_LATEST_VERSION=1.0.2`.
Tambahan 2026-11-22 (masih 1.0.2+3): **ketuk barang bersatuan lain → pilih satuan** (mis. pcs atau
"karton (isi 6 pcs)", harga 1 satuan ikut level pelanggan; "Atur jumlah & catatan" membuka lembar
barang) supaya kasir toko eceran tidak menghitung isi; barang satu satuan tetap langsung masuk, scan
dan Input AI tidak berubah. Satuan ditulis dengan isinya di baris pesanan dan chip satuan lembar barang.
Tambahan 2026-11-22 (masih 1.0.2+3): **fitur rumah makan / kafe bisa dimatikan** (`tenant.pos_dining`
dari web, Pengaturan Kasir › "Fitur rumah makan / kafe"; server lama tanpa kunci = tetap nyala): jenis
pesanan dan Meja / antrian disembunyikan, penjualan dikirim tanpa `order_type` / `order_label`. **Pesanan tersimpan yang dibuka lagi** memakai level pelanggan dan katalog
terbaru di HP (harga manual tetap); daftar pesanan tersimpan menampilkan "{nama} · {level}". Contoh
catatan pesanan jadi "mis. dikirim sore, nota dipisah"; petunjuk keranjang kosong menjelaskan pilihan
satuan.
Tambahan 2026-11-22 (masih 1.0.2+3): **Cetak tagihan** dan **Cetak list** dari panel pesanan sebelum
dibayar (pelanggan minta nota dulu / bon; offline, tidak dicatat): tagihan berjudul TAGIHAN, "Bukan
bukti pembayaran", cap BELUM DIBAYAR. Tombol "Pesanan dapur" setelah bayar jadi **Cetak list** (judul
LIST PESANAN) dan selalu tampil. **Biaya tambahan** nota (ongkos kirim, biaya layanan, biaya kemasan):
ikut total, tidak kena diskon nota & pajak, dikirim sebagai baris `charge` (server membukukan ke
Pendapatan Jasa; server lama menganggapnya baris tanpa barang biasa), tersimpan di pesanan tersimpan.
Tambahan 2026-11-22 (masih 1.0.2+3): **Alamat pengiriman** di pilihan pesanan, hanya bila barang dikirim
(Pesan antar atau ada ongkos kirim/antar/ekspedisi); isian awal dari alamat pelanggan, tercetak "Kirim ke:"
di struk, tagihan, dan list, dikirim sebagai `delivery_address`. Akun › **Pengaturan kasir** (dulu
"Printer struk"): pengguna yang boleh mengelola perusahaan (`menus.pos_settings`) bisa menyalakan /
mematikan "Fitur rumah makan / kafe" untuk semua kasir lewat `PUT /api/v1/pos/settings` (online saja);
printer tetap di bagian "Printer di perangkat ini". Server harus sudah punya endpoint itu (backoffice
565e431) sebelum rilis; server lama menjawab 404 dan HP menampilkan pesan galat biasa.
Tambahan 2026-11-24 (masih 1.0.2+3): **uang tunai kasir** — layar Bayar menyebut akun kas tujuan ("Uang
tunai masuk ke: Kas Kasir") bila ada lebih dari satu akun kas (akun laci dari Pengaturan Kasir web =
`accounts.default_cash_id`); Tutup kasir menampilkan dan mencetak uang awal & setoran otomatis dari server
(`cash_transfers` pada shift) beserta catatannya. Server lama tanpa kunci itu: tidak ada yang berubah.
Tambahan 2026-11-24 (masih 1.0.2+3): **bayar QRIS** (keputusan pemilik merevisi "tanpa QRIS di aplikasi"):
pilihan QRIS di layar Bayar bila `tenant.qris.enabled` — QR dinamis dari server (akun DOKU perusahaan),
status dicek tiap 3 detik, dibayar → penjualan langsung disimpan & dikirim dengan pembayaran `qris`
(ditolak = QR & keranjang tetap, bisa dicoba lagi); Batalkan QR / pindah cara bayar / keluar = QR dibatalkan;
"Cetak QR" (tagihan + QR ESC/POS) bila `print_on_bill`; struk "Bayar - QRIS"; baris QRIS di laporan shift.
Online saja. Server harus sudah punya `/api/v1/pos/qris` (backoffice 2b91647) sebelum rilis.
Tambahan 2026-11-24 (masih 1.0.2+3), **login perangkat seperti Majoo**: login penuh hanya untuk akun
pemilik (`role: owner`; selain itu ditolak di aplikasi, dan 403 `perangkat_khusus_pemilik` dari server →
kembali ke Masuk); setelah pemilik masuk layar PIN "Pilih Karyawan" selalu tampil (pemilik tanpa PIN
membuat PIN dulu; anggota tanpa PIN tampil redup; daftar dari `pin/users?include_without_pin=1`). Field
"Nama HP ini" dihapus: header `X-Device-Model` (MethodChannel `id.infois/device` di MainActivity) dan
model dikirim sebagai `device_name`. **Meja** dipilih dari `tenant.pos_tables` (kosong = isian bebas);
**nomor antrian** 6 angka harian per HP (`queue_number`, "ANTRIAN 000012" di list). **Printer kasir & printer
dapur** (list ke dapur, otomatis setelah bayar bila dinyalakan; cetak berurutan, pengaturan printer lama
jadi printer kasir). Perangkat yang login sebelum versi ini dengan akun selain pemilik tetap bisa dipakai
seperti dulu.

**1.0.5+7** (2026-11-26): izin **ubah harga & diskon** per role (`menus.edit_price`; tanpa izin: harga &
diskon baris terkunci, Diskon nota hilang; server lama = boleh), **Rekap kasir** (tombol Rekap di bilah kasir:
cetak rekap kasir yang masih dibuka + catatan) dan **catatan Tutup kasir** (dikirim `shift_close.notes`,
tercetak), nama bawaan Simpan pesanan = nomor pesanan, tulisan LUNAS/BELUM LUNAS di struk tidak lagi blok hitam.
Menggantikan 1.0.4+6 bila belum diunggah.

**1.0.18+20** (2026-12-09): butuh server Desember 2026 (backoffice `fitur-1209`: `924a88f` katalog & paket,
`bcac239` gudang stok kasir & waktu nota, `fc64f77` kirim stok antar perusahaan, `6ccd9de` pemberitahuan update;
server lama: fitur baru tidak tampil, sisanya tetap jalan). **Katalog**: tekan lama untuk memilih banyak barang, Pilih semua, **Pindah kategori**
(termasuk Tanpa kategori / kategori baru); **Duplikat** barang (nama "… (salinan)", form salinan langsung
terbuka); saklar **Paket / bundling** di Komposisi (Kelola stok mati, isi wajib). **List dapur**: isi paket
dicetak di bawah nama paket (`- 2 porsi Nasi ayam`), tiap isi ke printer produksi kategorinya; struk tetap satu
baris. **Nota**: jam transaksi + nama kasir (struk, teks bagikan, layar Selesai, Riwayat nota, Catatan), nota
batal dicetak "Dibatalkan {tanggal jam}" + alasan. **Gudang stok kasir** di Akun › Pengaturan kasir (≥ 2
gudang), gudang yang dipakai tampil di Status sinkron. **Pemberitahuan update**: dialog "Versi baru Infois POS
tersedia" sekali per versi, kartu di Akun, tombol Perbarui ke Play Store (atur versi terbaru & catatan di
Administrator › Pengaturan › Aplikasi Android). **Kirim stok antar perusahaan** (satu Akun Usaha, menu
`intercompany_stock`): Catatan › Kirim antar perusahaan (tab Dikirim / Masuk, angka kiriman masuk yang menunggu
Terima) dan Catat › Kirim stok ke perusahaan lain (gudang asal, tujuan, barang berstok, konfirmasi; langsung
dikirim dengan harga modal tanpa PPN); penerima **Terima** (gudang & tanggal terima, jumlah boleh kurang =
selisih stok otomatis, barang yang cocok / barang baru / pilih sendiri) atau **Tolak** (alasan wajib); pengirim
**Batalkan** sebelum diterima; **Tutup kiriman** bila pengirim sudah tidak ada. Online saja, stok kasir ditarik
ulang setelahnya. Database HP versi 5: tarikan pertama setelah update selalu
penuh (mengisi data paket). Isi lain sama dengan 1.0.17+19; menggantikan 1.0.17+19 bila belum diunggah.

**1.0.17+19** (2026-12-05): **Batalkan transaksi** dari Riwayat nota (nota yang sudah Terkirim) dan dari
Catatan › Penjualan (dulu "Hapus penjualan"): satu konfirmasi, alasan boleh kosong (dikirim "Transaksi
dibatalkan"). Barang kembali ke stok, pembayaran ikut dibatalkan (uang kembali), omset berkurang; nota HP
ditandai **Dibatalkan** dan tidak dihitung di ringkasan Tutup kasir. Hak tetap "Batalkan invoice" (+ "Catat
pembayaran" bila sudah dibayar); tanpa hak, penjelasan dari server tampil. Kalimat konfirmasi (QRIS dikembalikan
manual, DP kembali ke uang muka) dari server Desember 2026 (`can.delete_problem`, `can.delete_consequence`);
server lama tetap bisa (kalimat disusun di HP). Isi lain sama dengan 1.0.16+18; menggantikan 1.0.16+18 dan
1.0.15+17 bila belum diunggah.

**1.0.16+18** (2026-12-05): **Formula stok** di Katalog › Komposisi / resep (menu tanpa Kelola stok): centang
per bahan, bawaannya tercentang. Stok menu dihitung hanya dari bahan yang dicentang (mis. ayam & nasi); bahan
yang tidak dicentang (mis. box kardus) tetap berkurang & masuk HPP saat terjual tetapi tidak membuat menu habis.
Butuh server Desember 2026 (backoffice migrasi `2026_12_05_185351`); server lama mengabaikan centangnya. Isi lain
sama dengan 1.0.15+17; menggantikan 1.0.15+17 bila belum diunggah.

**1.0.15+17** (2026-12-05): butuh server Desember 2026 (backoffice `a742286`+). **Tagihan pemasok**: pilih
barang dari daftar barang stok di server (barang & bahan baku yang Kelola stok, termasuk yang tidak tampil di
kasir; dulu hanya katalog kasir di HP), dengan kode & jenis, pilihan satuan beli, harga beli awal = harga modal.
**Jenis biaya baru** langsung dari form Biaya & Tagihan pemasok (Biaya usaha / Biaya lain-lain; perlu hak
tambah akun). **Rekonsiliasi Kas & Bank** (menu Catat & daftar Kas & Bank): isi saldo sebenarnya, selisih
langsung tampil dan dicatat ke Selisih Rekonsiliasi Kas, batalkan yang terakhir. **Kode & jenis barang** di
pilihan barang stok opname/PO dan daftar Stok. **Cetak mutasi kas** (struk "MUTASI KAS": uang masuk per
kelompok, uang keluar dirinci dengan jam) dari Tutup kasir / Rekap kasir (shift ini) dan Laporan simpel
(tutup hari); kasir tanpa hak laporan boleh mencetak miliknya. Menggantikan 1.0.14+16 bila belum diunggah.

**1.0.14+16** (2026-12-05): perbaikan **stok kasir setelah stok opname**. Dulu, sesudah opname (atau PO
diterima, opname diposting/dibatalkan) di HP, kotak barang kasir tetap menulis "Habis" dan Katalog belum
berubah sampai sinkron berikutnya (15 menit atau aplikasi dibuka lagi). Sekarang HP langsung sinkron dan
Katalog dimuat ulang. Isi lainnya sama dengan 1.0.13+15; menggantikan 1.0.13+15 bila belum diunggah.

**1.0.13+15** (2026-12-03): lebih dari kasir — sesuai hak akses, butuh server Desember 2026 (menu baru
dari `menus.debts/catalog/stock_opname/purchase_orders`; server lama = menu tidak tampil). **Add-on/Topping
berharga**: harga tambahan add-on (bawaan 0) masuk harga baris × isi satuan, chip "Keju +Rp 3.000", struk
"Keju (+3.000)", list dapur tanpa harga. **Ubah/Hapus penjualan** di rincian penjualan seperti web (hitung dulu,
harga/diskon hanya untuk yang berhak ubah harga; terkunci setelah tutup buku). Bagian Catatan baru: **Hutang &
Piutang** (kasbon karyawan: pilih/tambah karyawan atau ketik nama, pinjaman diterima, penjualan bayar nanti,
cicilan), **Katalog** (barang, bahan baku, jasa, kategori, foto kamera/galeri & foto AI, satuan lain, harga
bertingkat, komposisi, add-on/topping), **Stok opname** (hitung, rusak, pemakaian bahan), **Pesanan
pembelian** (buat, terima sebagian, tutup); semuanya juga dari tombol **Catat**. Tab Laporan: **Laporan
simpel** (bawaan hari ini, saring pengguna/shift, PDF). Menggantikan 1.0.12+14 bila belum diunggah.

**1.0.12+14** (2026-12-01): perbaikan **keyboard cari barang di layar miring**. Dulu, saat kotak cari kasir
diketuk di HP/tablet miring, keyboard memendekkan layar sehingga kasir berganti tata letak (dua panel → tata
letak HP, atau biasa → padat); kotak cari dibangun ulang, fokusnya lepas, dan keyboard langsung tertutup lagi.
Sekarang tata letak tetap selama keyboard tampil: di layar miring keyboard menutupi bagian bawah kasir (grid
diberi ruang bawah supaya hasil cari bisa digulir ke atas keyboard), di HP tegak tetap seperti dulu. Tidak
butuh perubahan server. Berisi semua isi 1.0.11+13; menggantikan 1.0.11+13 bila belum diunggah.

**1.0.11+13** (2026-11-30): **Booking di kasir** (selalu butuh internet; jadwal & cek bentrok di server).
Tombol kalender di bilah kasir (dekat Pesanan tersimpan / Riwayat) membuka layar **Booking {Sebutan}**
(Booking Kamar, Booking Lapangan, ...; sebutan dari `tenant.pos_table_label`). Tombol tampil sesuai kunci
baru `booking` di `sync/pull` (`enabled`, `locked_message`, `can_*`): dikunci paket = tombol bergembok yang
diketuk menjelaskan pesannya, tidak berhak / server lama = tidak tampil. Isi layar: strip tanggal (Sen–Min,
panah minggu, pilih tanggal, "Hari ini, Senin 30 Nov"), ringkasan (Dipesan · Sedang dipakai · Kosong
sekarang), tampilan **Jadwal** (kolom unit + status unit hari ini, jam mendatar, blok berwarna per status,
garis merah jam sekarang, ketuk area kosong = booking baru; bawaan di tablet) dan **Daftar** (kartu per booking
dengan tombol Tamu datang / Bayar di kasir; bawaan di HP), sakelar "Yang batal (n)". Tanpa internet: pesan
"Booking butuh internet" + Coba lagi. Lembar **detail booking**: Tamu datang, Selesai, Tidak datang, Batalkan
(wajib alasan), Ubah, **Terima DP** (Tunai masuk laci kasir dan ikut "Seharusnya di laci" saat tutup kasir,
atau Transfer ke rekening), dan **Bayar di kasir**. **Form booking**: unit (pilihan + ketik sendiri), tanggal,
jam mulai, lama 1/2/3 jam, 1 hari, atau atur jam selesai (boleh lewat tengah malam), pelanggan atau nama tamu +
No. HP, jumlah orang, layanan dari katalog (jumlah otomatis dari lama booking untuk satuan jam / hari / malam),
catatan; pesan bentrok dari server tampil di bawah jam. **Bayar di kasir**: barang booking masuk keranjang,
pelanggan = pelanggan booking (ditanya dulu bila keranjang sudah punya pelanggan lain), meja/unit & catatan
nota terisi, chip "Booking BK-… · Unit" (+ DP) di keranjang; layar Bayar menampilkan "DP booking" dan "Sisa
bayar" (tunai/transfer/QRIS memakai sisa; sisa 0 = "Simpan (lunas dengan DP)" tanpa pembayaran). Penjualan
dikirim dengan `booking_id`; pelanggan diganti = DP tidak dipakai, booking tetap tertaut; booking ikut
tersimpan di Pesanan tersimpan. Keranjang yang sudah berisi booking lain menolak booking kedua. Struk
menampilkan baris "DP booking". Server harus sudah punya `/api/v1/pos/bookings/*` dan kunci `booking` di
`sync/pull` (backoffice 2026-11-30) sebelum rilis; server lama = tombol Booking tidak tampil, kasir tetap seperti
dulu. Berisi semua isi 1.0.10+12; menggantikan 1.0.10+12 bila belum diunggah.

**1.0.10+12** (2026-11-29): **printer Bluetooth lebih andal**: data ditunggu sampai terkirim ke printer
sebelum pindah ke printer berikutnya (dulu sambungan diputus terlalu cepat sehingga printer kasir/dapur
hanya mencetak sebagian atau tidak keluar), sambung ulang sampai 3 kali, batas waktu di setiap perintah
printer, sambungan dilepas setelah 20 detik tidak dipakai, list dapur yang gagal disimpan per transaksi
(tombol Cetak ulang mencetak list transaksi itu), tombol cetak tidak bisa diketuk dua kali saat sedang
mencetak. **Sebutan meja** dari Pengaturan Kasir web (`tenant.pos_table_label`: Meja, Kamar, Unit,
Lapangan, ...; server lama = Meja) dipakai di pilih meja, nama pesanan tersimpan, dan pengaturan.
Berisi semua isi 1.0.9+11; menggantikan 1.0.9+11 bila belum diunggah. Perlu dicoba di printer asli.

**1.0.9+11** (2026-11-28): **fitur dikunci paket** (server 2026-11-28, `tenant.locked_features`): fitur
rumah makan, QRIS, dan Input AI yang tidak termasuk paket tampil bergembok dan diketuk menjelaskan "Fitur
tidak tersedia pada paket ini" + paket yang membukanya (aplikasi lama: disembunyikan). Berisi semua isi
1.0.8+10; menggantikan 1.0.8+10 bila belum diunggah.

**1.0.8+10** (2026-11-28): **add-on barang** (mis. box nasi ayam + pilihan sambal hijau / saus). Katalog
mengirim `addons` per barang; mengetuk barang ber-add-on memunculkan pilihan add-on (bersama pilihan satuan
bila ada), juga di lembar barang dan ubah baris. Add-on tidak menambah harga, tampil di keranjang, dikirim per
baris (`items.*.addons`, server mengurangi stoknya seperti komposisi), dan tercetak di struk (`+ ...`), list
pesanan dapur, dan teks WhatsApp. Server lama mengabaikannya. **Merek Infois POS** (folder BRAND POS): ikon
peluncur, layar pembuka Android (tanda POS di kotak putih), layar pembuka aplikasi dan panel Masuk/Kunci
(logo + tulisan Infois POS, tagline "Transaksi simpel kalau punya asisten keuangan."), judul "Masuk ke
Infois POS". **Pesanan tersimpan rumah makan** bernama nomor-meja-pelanggan (`000001-Meja 01-Firmawan`,
tanpa meja `000001-Tanpa meja`; nama ketikan kasir tetap), daftar pesanan tersimpan punya kotak cari bila
lebih dari 5, dan pilih meja punya kotak cari bila lebih dari 9 meja. **Fitur dikunci paket** (server
2026-11-28, `tenant.locked_features`): fitur rumah makan, QRIS, dan Input AI yang tidak termasuk paket
Menggantikan 1.0.7+9 bila belum diunggah.

**1.0.7+9** (2026-11-27): owner bisa **Hapus semua transaksi** di web (mulai dari nol). Saat tarik data,
HP membaca `tenant.transactions_reset_at` dan sekali membuang penjualan, shift, pesanan tersimpan, serta
antrean penjualan/shift yang lebih lama (server menolaknya); antrean pelanggan baru tetap dikirim. Server
lama tanpa kunci ini: tidak ada yang berubah. Menggantikan 1.0.6+8 bila belum diunggah.

**1.0.6+8** (2026-11-26): nama fitur **Tim AI** menjadi **Asisten AI** di seluruh aplikasi; tab bawah cukup
**AI** (sempit). Filter kalimat pembelian Play juga mengenali "asisten ai". Menggantikan 1.0.5+7 bila belum diunggah.

**1.0.4+6** (2026-11-26): **printer produksi** (dapur / bar / checker) sebanyak apa pun, masing-masing
Bluetooth atau Wi-Fi (ESC/POS TCP port 9100, cari di jaringan & tambah beberapa sekaligus), nama sendiri,
kategori barang (semua / beberapa), dan lebar kertas; printer kasir juga boleh Wi-Fi. "Cetak list" ke semua
printer sekaligus (judul = nama printer, ANTRIAN, meja); yang gagal disebut namanya + Ulangi. Nomor antrian
sejak barang pertama, tampil di Pesanan tersimpan & Riwayat. QR struk bisa tautan sendiri + tulisan
(`receipt.qr_mode/qr_link/qr_caption`, server 2026-11-26; server lama = QR cek keaslian seperti biasa). Foto
profil Google tampil di Akun & layar PIN. Tulisan bantuan di kasir dipangkas.

**1.0.3+5** (2026-11-25): **Masuk dengan Google** (tombol di bawah "Masuk"; paket baru `google_sign_in`
7.2.0 + `google_sign_in_android` 7.2.1 = versi terakhir untuk Flutter 3.29/Dart 3.7, lolos build dengan
Kotlin Gradle plugin 1.8.22) dan **tampilan awal hijau** dengan logo web (layar pembuka Android, layar
pembuka aplikasi, dan panel Masuk/Kunci: latar `#0A7F3E`, logo `assets/images/infois-logo-web-on-green.png`
= logo Administrator › Brand Aplikasi versi putih). Server harus sudah punya `GET/POST /api/v1/auth/google`
(backoffice, 2026-11-25) sebelum rilis; server lama menjawab 404 → "Masuk dengan Google belum tersedia".

Sebelum rilis, buat **OAuth client jenis Android** di project Google Cloud yang sama dengan Client ID web
(Administrator › Login Google › bagian "Aplikasi Android" menuliskan langkahnya):

| Untuk | Package | SHA-1 |
|---|---|---|
| Aplikasi dari Play Store | `id.infois.infois` | Play Console › App integrity › **App signing key certificate** |
| APK rilis yang dipasang manual | `id.infois.infois` | Kunci unggah `CN=Infois`: `4C:F6:B0:75:5E:8B:F3:57:22:8F:8E:C2:EF:F1:4E:7C:98:46:24:58` |
| Build debug di mesin pengembang | `id.infois.infois` | `keytool -list -v -keystore ~/.android/debug.keystore -alias androiddebugkey -storepass android` |

SHA-1 kunci unggah bisa dicek ulang tanpa kata sandi: `keytool -printcert -jarfile infois-x.y.z+n.aab`.

## 3. Membangun AAB

```bash
cd android            # folder proyek Flutter (berisi pubspec.yaml)
flutter analyze       # harus "No issues found"
flutter test --concurrency=2
flutter build appbundle --release
```

Hasil: `build/app/outputs/bundle/release/app-release.aab`. Server sudah tetap di build
(`https://dashboard.infois.ai`, lihat `AppConfig`), jadi tidak ada `--dart-define` yang perlu diisi.

Cek tanda tangan sebelum mengunggah (harus menyebut alias `infois`, bukan `androiddebugkey`):

```bash
keytool -printcert -jarfile build/app/outputs/bundle/release/app-release.aab | head
```

## 4. Mengunggah

1. Play Console › Infois › **Testing › Internal testing** › Create new release › unggah AAB.
2. Isi catatan rilis (Bahasa Indonesia), simpan, lalu **Review release** › **Start rollout**.
3. Setelah lolos uji internal: promosikan ke Closed testing / Production.

Akun developer pribadi yang dibuat setelah Nov 2023 wajib uji tertutup (≥ 12 penguji, 14 hari)
sebelum Production. Akun **organisasi** (PT. DEVINE AUTADA TECH, butuh D-U-N-S) tidak terkena
syarat itu.

## 5. Bahan halaman toko

Lihat folder [`play/`](play/README.md): teks halaman toko, formulir Data Safety, rating konten,
target audiens, akses untuk peninjau, dan rencana screenshot. Screenshot & grafik toko dibuat dari
layar aplikasi sebenarnya:

```bash
SHOTS_DIR=/folder/keluaran flutter test test/screenshots/play_store_screenshots.dart
```

## 6. Aturan yang wajib dijaga di setiap rilis

- **Pembayaran Google Play:** aplikasi tidak boleh menjual atau mengarahkan pengguna membeli paket
  atau koin di web: tanpa tombol/tautan Langganan, Dompet Koin, upgrade, harga paket, atau nama
  paket yang membuka fitur. Semua kalimat seperti itu lewat `lib/core/store_policy.dart`;
  tes `test/play_policy_test.dart` dan pemindai `test/support/play_policy.dart` menjaganya.
- **Hapus akun** tetap ada di Akun › Hapus akun.
- Izin baru (kamera, lokasi, kontak, dll.) harus dijelaskan dulu di aplikasi
  (`lib/services/permission_gate.dart`) dan diperbarui di formulir Data Safety
  (dan teks izin di `ios/Runner/Info.plist` untuk iPhone).

## 7. iPhone (App Store)

Satu kode untuk dua aplikasi: fitur dan perbaikan di `lib/` otomatis ikut ke iPhone. Jangan
membuat salinan proyek terpisah untuk iPhone.

### Kenapa dibangun di GitHub, bukan di Mac sendiri

Sejak 28 April 2026 App Store hanya menerima build dari **Xcode 26** (SDK iOS 26). Xcode 26
butuh macOS terbaru, sedangkan MacBook Pro 2017 (MacBookPro14,2) berhenti di macOS 13.
Karena itu iPhone dibangun oleh `.github/workflows/ios.yml` di Mac milik GitHub (gratis untuk
repo publik). Setiap push yang mengubah `ios/`, `lib/`, atau `pubspec` menjalankan build tanpa
tanda tangan untuk memastikan versi iPhone tetap bisa dibangun.

### Sekali saja (pemilik)

1. Daftar **Apple Developer Program** (USD 99/tahun) atas nama organisasi PT. DEVINE AUTADA
   TECH. Organisasi butuh nomor **D-U-N-S** (gratis, bisa beberapa hari).
2. developer.apple.com › Certificates, Identifiers & Profiles › Identifiers › **+** App IDs:
   Bundle ID **`id.infois.infois`** (sama dengan Android). Tidak perlu capability tambahan.
3. App Store Connect › Apps › **+** New App: platform iOS, nama **Infois POS**, bahasa utama
   Indonesian, Bundle ID di atas, SKU `infois-pos`.
4. App Store Connect › Users and Access › Integrations › App Store Connect API › **Team Keys**:
   buat kunci dengan akses **Admin** (perlu untuk membuat sertifikat distribusi otomatis).
   Unduh file `.p8` (hanya bisa sekali), catat **Key ID** dan **Issuer ID**.
5. GitHub › repo `infois-android` › Settings › Secrets and variables › Actions › New repository
   secret, isi sendiri (jangan dikirim lewat chat):

   | Secret | Isi |
   |---|---|
   | `APPLE_TEAM_ID` | Team ID (developer.apple.com › Account › Membership details) |
   | `ASC_KEY_ID` | Key ID dari langkah 4 |
   | `ASC_ISSUER_ID` | Issuer ID dari langkah 4 |
   | `ASC_KEY_P8` | Seluruh isi file `.p8` (buka dengan TextEdit, salin semua baris) |

### Setiap rilis

1. Versi di `pubspec.yaml` sama dengan Android. Nomor build (angka setelah `+`) harus lebih
   besar dari unggahan iPhone sebelumnya; bila perlu isi kolom *Nomor build* saat menjalankan.
2. GitHub › Actions › **iOS** › Run workflow (cabang `main`) › centang **Unggah ke TestFlight**.
3. Setelah ±30 menit build muncul di App Store Connect › TestFlight (status *Processing* dulu).
   Coba di iPhone lewat aplikasi TestFlight.
4. Tab Distribution: pilih build, lengkapi halaman toko, **Add for Review**.

### Halaman toko & review

- **Screenshot** iPhone 6,9" (1320 × 2868), minimal 1, maksimal 10. iPad tidak perlu: aplikasi
  hanya untuk iPhone (`TARGETED_DEVICE_FAMILY = 1`). Dibuat dari layar aplikasi sebenarnya:
  `SHOTS_DEVICES=iphone69 SHOTS_DIR=/folder/keluaran flutter test test/screenshots/play_store_screenshots.dart`
  (bila App Store Connect menolak PNG beralfa, ubah ke JPEG dulu).
- Kategori **Business** (kedua: Finance). Rating usia: jawab semua "tidak" → 4+.
- Privacy Policy URL `https://infois.ai/kebijakan-privasi`.
- **App Privacy**: isi sesuai `play/data-safety.md` (data yang sama), semua "Linked to user",
  **tidak** dipakai untuk tracking. Login Google tidak ada di iPhone.
- **Sign-in required**: berikan akun demo yang perusahaannya punya paket dengan aplikasi HP
  (mis. akun demo Kopi Senja), plus catatan untuk reviewer: aplikasi ini pendamping akun
  usaha yang dibuat pemilik usaha di web; tidak ada pembelian di aplikasi; akun anggota tim
  dibuat oleh pemilik usaha.
- Ekspor enkripsi sudah dijawab di `Info.plist` (`ITSAppUsesNonExemptEncryption = false`, hanya
  HTTPS), jadi pertanyaan itu tidak muncul lagi.

### Bedanya versi iPhone

- **Masuk dengan Google tidak ada.** Pedoman App Store 4.8: aplikasi yang menawarkan login
  pihak ketiga wajib juga menawarkan Sign in with Apple. iPhone memakai email + kata sandi
  (`offersGoogleLogin` di `lib/core/store_policy.dart`).
- **Printer Bluetooth hanya yang mendukung BLE.** iPhone tidak bisa memakai printer Bluetooth
  Classic (SPP) saja; aplikasi memindai printer BLE di dekatnya (tidak ada daftar
  "dipasangkan"). Printer Wi-Fi/LAN tetap bisa.
- **Unduhan** tidak masuk folder Download: file dibuka atau dibagikan (Bagikan › Simpan ke
  File).
- **Sinkron latar** dijadwalkan iOS (tidak pasti tiap 15 menit); antrean tetap dikirim saat
  aplikasi dibuka.
- Aturan pembelian sama dengan Play (bagian 6): App Store pedoman 3.1.1 juga melarang tombol,
  tautan, atau ajakan membeli paket/koin di luar aplikasi.
