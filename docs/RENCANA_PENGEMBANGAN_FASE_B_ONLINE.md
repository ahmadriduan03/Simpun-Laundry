# Rencana Pengembangan Fase B: Multi-Tenant Hybrid (Go + PostgreSQL + Caddy + systemd)

Dokumen ini adalah **rancangan final** pengembangan **Simpun Laundry** dari aplikasi offline menjadi platform **hybrid (*offline-first* + cloud sync)** yang mendukung **banyak pengusaha (*multi-tenant*)** dan **banyak cabang (*multi-outlet*)** dengan **cukup 1 aplikasi (1 APK)**.

> **Prinsip Utama:**
> 1. **100% *Offline-First*:** Aplikasi kasir tetap beroperasi normal saat internet mati.
> 2. **Tanpa Docker & Super Irit RAM:** Berjalan native di VPS kecil (**512 MB – 1 GB RAM**).
> 3. **1 APK untuk Semua Skala:** Melayani pengguna *offline murni*, 1 cabang + *Link Tracking*, maupun banyak pengusaha dengan banyak cabang (SaaS).
> 4. **Tanpa WhatsApp Business API Berbayar:** Pengiriman link tracking memakai tombol **Share WA** (`wa.me`) yang sudah ada di aplikasi.

---

## 1. Stack Teknologi Final (Tanpa Docker)

| Komponen | Teknologi | Estimasi RAM | Fungsi |
|---|---|---|---|
| **Backend API** | **Go (`net/http` atau Chi + `pgx/v5`)** | ~10–25 MB | 1 binary statis (~10 MB), performa maksimal, tanpa runtime berat |
| **Database** | **PostgreSQL 16/17** *(native, di-tuning ringan)* | ~60–100 MB | Transaksi ACID, `UUID`, `JSONB`, indeks gabungan multi-tenant, mudah `pg_dump` |
| **Reverse Proxy & SSL** | **Caddy** *(native)* | ~15–30 MB | Auto-HTTPS Let's Encrypt, routing **1 domain utama + 4 subdomain**, menyajikan web statis |
| **Process Manager** | **`systemd`** *(bawaan Linux)* | ~0 MB | Auto-restart saat crash atau VPS reboot |
| **Web Frontend** | **HTML + CSS + JS statis** | 0 MB tambahan | Halaman Tracking & Dashboard Owner ringan (disajikan langsung oleh Caddy) |

**Total estimasi RAM:** **~100–160 MB** — sanggup berjalan mulus di VPS kecil (1 vCPU / 1 GB RAM) dan melayani puluhan hingga ratusan gerai UMKM karena HP kasir hanya mengirim delta perubahan kecil.

### Tuning Hemat RAM untuk PostgreSQL (VPS 1 GB)
```conf
shared_buffers = 128MB
work_mem = 4MB
maintenance_work_mem = 64MB
max_connections = 30
```

---

## 2. Arsitektur 1 Domain Utama & 4 Subdomain (1 VPS, 1 IP)

| Domain / Subdomain | Pengguna | Route yang Dibuka |
|---|---|---|
| **`domainmu.id` & `www.domainmu.id`** | Calon pelanggan / pengusaha (Marketing) | `public/landing/index.html` (landing page promosi, fitur, harga, download APK/Play Store, tombol WA) |
| **`track.domainmu.id`** | Pelanggan (dari link WA) | `public/track/index.html` + `GET /api/v1/tracking/*` saja *(endpoint admin & sync ditutup)* |
| **`cabang.domainmu.id`** | Owner & Branch Manager | `public/owner/index.html` + `/api/v1/owner/*` *(wajib login JWT)* |
| **`admin.domainmu.id`** | Super Admin (Pemilik Platform) | `public/admin/index.html` + `/api/v1/admin/*` *(wajib login JWT `super_admin`)* |
| **`api.domainmu.id`** | Aplikasi HP Kasir | `/api/v1/sync/*` + `/health` *(wajib header `x-store-key` per cabang)* |

### Contoh `Caddyfile`
```caddy
www.domainmu.id {
    redir https://domainmu.id{uri} permanent
}

domainmu.id {
    # robots.txt dan sitemap.xml dirender dinamis oleh Go dari APP_DOMAIN (.env)
    handle /robots.txt {
        reverse_proxy localhost:8080
    }
    handle /sitemap.xml {
        reverse_proxy localhost:8080
    }
    root * /opt/simpun/public/landing
    file_server
}

track.domainmu.id {
    root * /opt/simpun/public/track
    handle /api/v1/tracking/* {
        reverse_proxy localhost:8080
    }
    file_server
}

cabang.domainmu.id {
    root * /opt/simpun/public/owner
    handle /api/v1/owner/* {
        reverse_proxy localhost:8080
    }
    file_server
}

admin.domainmu.id {
    root * /opt/simpun/public/admin
    handle /api/v1/admin/* {
        reverse_proxy localhost:8080
    }
    file_server
}

api.domainmu.id {
    reverse_proxy localhost:8080
}
```

> **Catatan Multi-Tenant:** Total **1 domain utama (`domainmu.id`) + 4 subdomain (`track.`, `cabang.`, `admin.`, `api.`)** pada 1 VPS yang sama. Tidak perlu membuat subdomain baru untuk setiap owner; data dipisahkan otomatis berdasarkan `tenant_id` dan `outlet_id`.

---

## 3. Arsitektur Multi-Tenant & Multi-Cabang (1 APK)

```text
tenants (1 pengusaha / brand laundry)
 │        kolom langganan: plan, max_outlets, subscription_status, expires_at
 ├── owner_users (akun owner / branch manager milik tenant tsb)
 └── outlets (cabang-cabang milik tenant tsb)
       ├── orders         (tenant_id + outlet_id + entity_uuid + tracking_token)
       ├── payments       (tenant_id + outlet_id + append-only)
       ├── expenses       (tenant_id + outlet_id + append-only)
       ├── inventory_logs (tenant_id + outlet_id + delta)
       └── audit_logs     (tenant_id + outlet_id + append-only)
```

### Alur Pendaftaran Owner & Langganan (100% di Web)
Seluruh pendaftaran akun owner dan pembayaran langganan dilakukan **di web**, bukan di dalam APK:
1. **Marketing (`domainmu.id`):** Pengusaha melihat fitur & pilihan paket (**Free** / **Pro**) → klik **Daftar Sekarang**.
2. **Registrasi Owner (`cabang.domainmu.id`):** Mengisi *Nama Usaha, Nama Owner, Email / No. WA, Password*. Server membuat:
   - 1 baris baru di **`tenants`** (`plan: 'free' | 'pro'`, `max_outlets`, `subscription_status: 'trial' | 'active' | 'pending_payment'`, `expires_at`)
   - 1 akun di **`owner_users`** (role `owner`; untuk akun `branch_manager`, akses cabang dibatasi lewat relasi **`owner_user_outlets`**)
   - 1 cabang awal (*"Cabang Utama"*) di **`outlets`** lengkap dengan **1 `store_key` tetap** + **kredensial awal acak untuk aktivasi HP kasir** (disimpan lokal di HP saat aktivasi pertama, dan **wajib diganti saat login pertama** di HP untuk mencegah risiko kebocoran dari inbox email).
3. **Aktivasi di APK via `GET /api/v1/sync/whoami`:**
   - Saat pengusaha memasukkan `store_key` di **Settings → Koneksi Cabang**, server mengenali `(tenant_id, outlet_id)` dan mengembalikan identitas cabang + status paket terkini:
     ```json
     {
       "tenant_name": "Berkah Laundry",
       "outlet_name": "Cabang Utama",
       "address": "Jl. Ahmad Yani No. 12",
       "phone": "085248481527",
       "plan": "pro",
       "subscription_status": "active",
       "expires_at": "2027-01-28T00:00:00Z"
     }
     ```
   - APK otomatis mengisi **Nama, Alamat, No. WA Cabang**, menyimpan kredensial lokal awal, dan **membuka/mengunci fitur Pro otomatis** sesuai `plan` dari server.
4. **Upgrade Free → Pro (Tanpa Ganti `store_key`):**
   - Cukup **1 `store_key` tetap per cabang** (tidak perlu dibuat ulang saat upgrade!).
   - Pembayaran dilakukan di web (tahap awal transfer manual/konfirmasi WA lalu admin klik *Aktifkan*; tahap lanjut payment gateway). Begitu server mengubah `tenants.plan = 'pro'`, APK otomatis membuka seluruh fitur Pro saat memanggil `whoami` (otomatis ketika online atau lewat tombol *"Perbarui Status"*).
5. **Jika Masa Aktif Habis (`expires_at` lewat):**
   - Server membalas `plan: 'free'` → fitur Pro terkunci sementara secara halus. **Data lokal di HP & seluruh fitur Free/Offline tetap aman 100%** sampai diperpanjang di web.

### 7 Fitur Nilai Jual Paket Pro & Penempatannya
Selain **Link Tracking Publik** dan **Dashboard Owner Web**, paket **Pro** membuka 6 daya tarik utama dengan pembagian tempat yang jelas:

| # | Fitur Pro | Tempat | Cara Kerja |
|---|---|---|---|
| **1** | **Cloud Restore (Pindah/Ganti HP)** | **Aplikasi HP** *(+ Backend)* | Install APK di HP baru → masukkan `store_key` → tarik ulang seluruh data cabang dari server. |
| **2** | **Anti-Fraud Real-Time** | **Web Dashboard** *(sumber dari HP)* | HP kasir mengirim log tutup shift, hapus order, & perubahan penting; alert merah tampil di `cabang.domainmu.id`. |
| **3** | **Deposit & Kuota Lintas Cabang** | **Aplikasi HP** *(+ Sync Server)* | Saldo/kuota member yang diisi di Cabang A langsung bisa dipakai di Cabang B lewat sync server. |
| **4** | **Update Harga & Layanan Terpusat** | **Atur di Web → Terapkan di HP** | Owner ubah harga/paket 1× di `cabang.domainmu.id` → otomatis tersinkron ke seluruh HP cabang. |
| **5** | **Custom Branding & Banner Promo Tracking** | **Atur di Web → Tampil di Tracking** | Owner upload logo usaha & isi banner promo di `cabang.` → tampil ke pelanggan di `track.domainmu.id/?t=...`. |
| **6** | **Export Excel Gabungan Semua Cabang** | **Khusus Web Dashboard** | Download laporan lintas cabang kapan saja dari `cabang.domainmu.id` *(di APK tetap ada export lokal cabang saja)*. |
| **7** | **Kode Promo / Voucher Lintas Cabang** | **Atur di Web → Terapkan di HP** | Owner buat kode promo/voucher (`vouchers`: `code`, `discount_type` *fixed/percent*, `value`, `min_order`, `usage_limit`, `valid_until`, `is_active`) 1× di `cabang.domainmu.id` → otomatis tersinkron ke seluruh HP cabang & terlacak di laporan. |

> **Catatan Google Play Store:** Karena seluruh pembayaran berada di web, **jangan** menampilkan tombol *"Beli / Bayar / Upgrade"* beserta tautan checkout di dalam APK Android (menghindari pelanggaran kebijakan *Google Play Billing*). Di dalam APK cukup tampilkan status koneksi cloud secara netral.

### Alur Aktivasi & Operasional Tiap Cabang
1. **Owner** login ke **`cabang.domainmu.id`** → tambah cabang baru (mis. *Cabang Utama*, *Cabang Banjarbaru*).
2. Server membuatkan **`store_key` unik** per cabang (disimpan dalam bentuk hash SHA-256 di tabel `outlets`).
3. Di **HP kasir cabang tersebut**, owner membuka **Settings → Koneksi Cabang** → masukkan `store_key` 1 kali.
4. HP otomatis terikat ke **`(tenant_id, outlet_id)`** cabang tersebut.
5. Di dalam HP, owner menambahkan **user kasir lokal** per cabang lewat menu **Kelola User** yang sudah ada.
6. **Identitas & No. WA Per Cabang:** Setiap cabang memiliki `outlets.phone` sendiri (diisi di *Kelola Cabang* maupun di *Settings → Informasi Laundry → Nomor HP* pada HP cabang). Pesan **Share WA**, nota, struk thermal, dan tombol **"Chat WhatsApp Cabang"** pada halaman `track.domainmu.id` otomatis memakai nomor WA cabang tempat order dibuat (bukan nomor owner pusat).
7. **Owner memantau semua cabang** lewat browser di `cabang.domainmu.id` (filter *Semua Cabang* atau per cabang tertentu).
8. **Pengguna offline murni** cukup membiarkan `store_key` kosong — aplikasi tetap jalan 100% offline.

---

## 4. Fitur B2: Link Tracking Status Publik (Via Share WA)

**Tidak membutuhkan WhatsApp Business API resmi.**

1. Kasir buat order / ubah status → tersimpan lokal di SQLite terlebih dahulu.
2. Saat ada internet, HP mengirim update ringkas ke `POST https://api.domainmu.id/api/v1/sync/push` (timeout 5 detik, gagal = tetap tersimpan di `sync_pending = 1`, tidak mengganggu kasir).
3. Kasir tekan tombol **Share WA** → WhatsApp terbuka otomatis berisi nota + link tracking:
   ```text
   Cek status laundry Anda:
   https://track.domainmu.id/?t=<tracking_token_acak>
   ```
4. Kasir tinggal tekan **Kirim**.
5. Pelanggan membuka link tersebut dan melihat **nama usaha, nama cabang, alamat cabang, timeline status** (*Pending → Proses → Siap Ambil → Selesai*), estimasi selesai, nomor rak, dan sisa bayar.

*(Jika sedang offline, tombol Share WA tetap berjalan normal mengirim nota teks biasa tanpa error.)*

---

## 5. Kontrak Pipeline Sinkronisasi & Keamanan Data

### A. Diagram Alur End-to-End (`WHOAMI` / `PUSH` / `PULL` / `RESTORE` / `WEBHOOK`)
```text
[1] WEB BILLING & AKTIVASI
    Owner daftar & bayar di Web ──► doit.id (POST /v1/payments)
                                         │
                        webhook payment.paid (PayBridge-Signature)
                                         ▼
                              Go API: /api/v1/webhooks/doit
                              ├─ tenants.plan = 'pro', status = 'active'
                              ├─ generate store_key tetap & kredensial awal acak
                              └─ kirim detail + link APK via Brevo API

[2] AKTIVASI DI HP (Login Screen atau Settings → Koneksi Cabang)
    HP kasir kirim x-store-key ──► GET /api/v1/sync/whoami
                               ◄── { tenant, outlet, plan, expires_at }
                                   (buka/kunci fitur Pro otomatis)

[3] SINKRONISASI HARIAN (Offline-First)
    HP simpan lokal SQLite + catat ke sync_queue (selalu instan)
    ├─ HP → Server:  POST /api/v1/sync/push      (kirim batch sync_queue)
    ├─ Server → HP:  GET  /api/v1/sync/pull?since=<utc>
    │                (tarik services, vouchers, deposit lintas cabang, branding)
    └─ HP Baru:      GET  /api/v1/sync/restore   (tarik penuh data cabang)
```

### B. Persiapan Skema Mobile (Rencana SQLite v6 Saat Mulai Fase B)
- Tambah kolom **`entity_uuid TEXT`** (UNIQUE) pada semua tabel yang di-sync (`orders`, `order_items`, `payments`, `expenses`, `cashier_shifts`, `inventory_items`, `inventory_logs`, `audit_logs`, `customers`, `deposit_transactions`, `services`, `vouchers`) agar `id = 1` di Cabang A tidak pernah bentrok dengan `id = 1` di Cabang B.
- Tambah kolom **`tracking_token TEXT`**, **`last_synced_at TEXT`**, dan **`deleted_at TEXT`** (*soft delete*, sehingga hapus offline tetap terpropagasi ke server).
- Tambah tabel **`vouchers`** di SQLite lokal untuk validasi kode promo offline dan **`voucher_usages`** untuk mencatat pemakaian promo yang dikirim kembali ke server.
- Tambah tabel **`sync_queue`**: `id, entity_type, entity_uuid, op ('upsert'|'delete'), payload_json, retry_count, created_at`.
- **Skema Server (`server/sql/001_init.sql`):** Pastikan 4 tabel pendukung berikut ikut ditambahkan sebelum implementasi penuh handler sync: **`order_items`**, **`inventory_items`**, **`voucher_usages`**, dan **`owner_user_outlets`** (pembatasan akses `branch_manager`).
- **Status Fitur APK v5 (`commissions`, `machines`/`machine_logs`, `b2b_invoices`):** Tetap **lokal di HP** pada Tahap 1–2 agar sinkronisasi tetap ramping; dapat ditambahkan sebagai tabel sync opsional pada tahap lanjutan jika dibutuhkan di dashboard web.

### C. Matriks Sinkronisasi & Resolusi Konflik per Tabel

| Tabel | Arah Sync | Strategi Konflik | Keterangan |
|---|---|---|---|
| `orders` | **PUSH** (HP → Server) | *Last-Write-Wins* (`updated_at` UTC) | Membawa `tracking_token` untuk `track.` |
| `order_items` | **PUSH** (HP → Server) | *Append-only / Replace by `order_uuid`* | Detail item (`kg`/`pcs`/`m²`) & laporan layanan terlaris |
| `payments` | **PUSH** (HP → Server) | *Append-only* (`entity_uuid`) | Tidak pernah di-overwrite |
| `expenses` | **PUSH** (HP → Server) | *Append-only* (`entity_uuid`) | Untuk laba bersih di `cabang.` |
| `cashier_shifts` | **PUSH** (HP → Server) | *Last-Write-Wins* (`entity_uuid`) | Sumber **Alert Selisih Kas Minus** Anti-Fraud |
| `inventory_items` | **PUSH** (HP → Server) | *Last-Write-Wins* (`entity_uuid`) | Daftar stok & alert `stock <= min_stock` per cabang |
| `inventory_logs` | **PUSH** (HP → Server) | *Delta (+/-)* (`entity_uuid`) | Tidak menimpa angka akhir stok |
| `voucher_usages` | **PUSH** (HP → Server) | *Append-only* (`entity_uuid`) | Trigger increment atomik `vouchers.used_count` di server agar `usage_limit` lintas cabang akurat |
| `audit_logs` | **PUSH** (HP → Server) | *Append-only* (`entity_uuid`) | Jejak hapus order, diskon, stok, user |
| `customers` | **2-Arah** (PUSH + PULL) | *Last-Write-Wins* (`entity_uuid`) *(kecuali saldo/kuota)* | Dipakai lintas cabang; **`deposit_balance` & `quota_kg` tidak boleh di-overwrite langsung** |
| `deposit_transactions` | **2-Arah** (PUSH + PULL) | *Append-only* (`entity_uuid`) | **Sumber kebenaran saldo/kuota lintas cabang** (`SUM` transaksi) |
| `services` | **PULL** (Web → HP) | *Server Wins* (`updated_at`) | **Update harga & paket terpusat** |
| `vouchers` | **PULL** (Web → HP) | *Server Wins* (`updated_at`) | **Kode promo lintas cabang** |
| `commissions`, `machines`, `machine_logs`, `b2b_invoices` | *Lokal saja (Tahap 1–2)* | — | Fitur operasional APK v5; opsional di-sync pada tahap lanjut |

### D. Isolasi Data, Keamanan & Operasional Server (Wajib)
- Setiap `x-store-key` cabang di server di-resolve ke `(tenant_id, outlet_id)`. Cabang A **tidak bisa** mengirim atau membaca data Cabang B maupun Owner lain.
- JWT login owner di `cabang.domainmu.id` selalu membawa `tenant_id` dan `role` (`super_admin` / `owner` / `branch_manager`). Untuk `branch_manager`, query dibatasi hanya ke cabang yang terdaftar di **`owner_user_outlets`**.
- Semua query SQL wajib memfilter `WHERE tenant_id = $1`.
- Index gabungan `(tenant_id, outlet_id, updated_at)` untuk performa cepat.
- *(Opsional pengaman ganda)*: **PostgreSQL Row Level Security (RLS)**.
- **Privasi publik:** Tabel/endpoint `tracking` hanya mengembalikan **1 order** berdasarkan `tracking_token` acak (tanpa nomor HP lengkap & tanpa alamat rumah pelanggan).
- **Rate Limiting:** Wajib diterapkan di level Go / Caddy pada endpoint sensitif: login `owner`/`admin`, `forgot-password`, `POST /api/v1/owner/subscribe`, serta endpoint publik `GET /api/v1/tracking/{token}` untuk mencegah *brute-force* dan spam.
- **Backup Database Server SaaS (VPS):** Terpisah dari backup HP UMKM, server wajib menjalankan cron **`pg_dump` harian terkompresi** dengan retensi **14–30 hari** (dan disalin ke penyimpanan cadangan di luar VPS bila tersedia).

---

## 6. Endpoint API Go (Lengkap)

### Publik (`track.domainmu.id`)
- `GET /api/v1/tracking/{token}` — ambil 1 status order publik (+ branding logo & banner promo tenant)

### Sync HP Cabang (`api.domainmu.id`, wajib header `x-store-key`)
- `GET /health` — cek server & koneksi DB
- `GET /api/v1/sync/whoami` — validasi `store_key`, kembalikan identitas cabang + `plan` / `subscription_status` / `expires_at`
- `POST /api/v1/sync/push` — kirim batch perubahan dari `sync_queue` HP ke server (*idempotent* per `entity_uuid`)
- `GET /api/v1/sync/pull?since=<utc_iso>` — tarik pembaruan server → HP (`services`, `vouchers`, `customers`, `deposit_transactions`)
- `GET /api/v1/sync/restore` — tarik penuh data cabang untuk **Cloud Restore** di HP baru

### Webhook Payment Gateway (`api.domainmu.id`)
- `POST /api/v1/webhooks/doit` — terima event `payment.paid` & `payment.expired`, wajib verifikasi `PayBridge-Signature` (HMAC-SHA256 *constant-time*) & *idempotent*; memicu email **Brevo API** hanya saat status menjadi `paid`

### Dashboard Owner (`cabang.domainmu.id`, wajib JWT Owner/Manager)
- `POST /api/v1/owner/register` & `POST /api/v1/owner/login` — daftar & login owner / manager
- `POST /api/v1/owner/forgot-password` & `POST /api/v1/owner/reset-password` — lupa & reset password owner via **Brevo API** (token acak sekali pakai dengan masa kedaluwarsa)
- `POST /api/v1/owner/subscribe` & `GET /api/v1/owner/subscription` — buat tagihan **doit.id** untuk aktivasi/upgrade/perpanjangan paket Pro & lihat status invoice langganan
- `GET /api/v1/owner/outlets` & `POST /api/v1/owner/outlets` — kelola cabang, No. WA cabang, & rotasi `store_key`
- `GET /api/v1/owner/summary?from=...&to=...&outlet_id=...` — omzet, pengeluaran, laba bersih, order tertunda, alert selisih shift
- `GET /api/v1/owner/audit?outlet_id=...` — pantau aktivitas penting kasir
- `GET/POST/PUT /api/v1/owner/services` & `/api/v1/owner/vouchers` — kelola harga terpusat & kode promo lintas cabang
- `PUT /api/v1/owner/branding` — upload logo & teks banner promo halaman tracking *(validasi MIME `image/png`, `image/jpeg`, `image/webp`, maks **1–2 MB**, disimpan di `/opt/simpun/uploads/` dan disajikan statis oleh Caddy)*

### Panel Super Admin (`admin.domainmu.id`, wajib JWT `super_admin`)
- `GET /api/v1/admin/overview` & `GET /api/v1/admin/revenue` — statistik platform & rincian pendapatan
- `GET/PATCH /api/v1/admin/tenants` — daftar pengusaha, perpanjang Pro, ubah `max_outlets`, suspend/aktifkan
- `GET /api/v1/admin/purchases` & `POST /api/v1/admin/purchases/{id}/confirm` — daftar pembelian & konfirmasi lunas manual (memicu email Brevo)
- `GET/PUT /api/v1/admin/plans` — atur harga paket (`free`/`pro`) & batas cabang
- `GET/PUT /api/v1/admin/settings/gateway` & `/api/v1/admin/settings/email` — konfigurasi **doit.id** & **Brevo API** (secret terenkripsi)

---

## 7. Struktur Folder Backend (`server/`)

```text
server/
├── go.mod
├── .env.example              # Template variabel (APP_DOMAIN, DB, JWT, doit.id, Brevo, APK_DOWNLOAD_URL)
├── cmd/server/main.go        # Entry point Go HTTP server + graceful shutdown
├── internal/
│   ├── config/               # Baca .env (DATABASE_URL, JWT_SECRET, PORT)
│   ├── db/                   # pgxpool PostgreSQL
│   ├── auth/                 # Hash store_key & JWT owner
│   └── handlers/             # tracking, sync, owner, admin, webhook
├── sql/
│   └── 001_init.sql          # Skema multi-tenant lengkap (siap B2 + B3)
├── deploy/
│   ├── Caddyfile             # Routing 1 domain utama + 4 subdomain + auto-HTTPS
│   ├── set-domain.sh         # Ganti domain di HTML, Caddyfile, dan .env dalam 1 perintah
│   └── simpun-api.service    # Unit systemd native
└── public/
    ├── landing/              # Halaman marketing Simpun Laundry + halaman SEO wajib
    │   ├── index.html
    │   ├── kebijakan-privasi.html
    │   ├── syarat-ketentuan.html
    │   ├── tentang-kami.html
    │   ├── kontak.html
    │   └── hapus-akun.html
    ├── track/index.html      # Halaman Tracking biru Simpun Laundry
    ├── owner/index.html      # Dashboard Owner Multi-Cabang statis
    └── admin/index.html      # Panel Super Admin Platform statis
```

---

## 8. Spesifikasi 7 Menu Dashboard Owner (`cabang.domainmu.id`)

| # | Menu | Isi & Metrik Utama (Sesuai Tabel APK) | Sumber Data APK |
|---|---|---|---|
| **1** | **Ringkasan** | KPI (Omzet, Uang Masuk Bersih, Pengeluaran, Laba Bersih, Piutang), grafik omzet harian, perbandingan antar cabang, status order & overdue, peringatan stok menipis | `orders`, `payments`, `expenses`, `inventory_items` |
| **2** | **Order & Logistik** | Cari invoice/nama, filter status, antar-jemput (`is_delivery`, kurir, ongkir), nomor rak (`rack_location`), detail item (`kg`/`pcs`/`m²`), diskon, riwayat bayar, link tracking | `orders`, `order_items`, `payments` |
| **3** | **Keuangan & Laporan** | Pemasukan per metode bayar (Cash, Transfer, QRIS, Deposit), pengeluaran per kategori, laba bersih per cabang, layanan terlaris, export Excel/CSV | `payments`, `expenses`, `order_items` |
| **4** | **Pelanggan & Deposit** | Daftar pelanggan, saldo deposit (Rp), kuota (kg), poin loyalitas, preferensi cucian, total belanja | `customers`, `deposit_transactions` |
| **5** | **Stok Bahan Baku** | Daftar stok per cabang, indikator merah/kuning untuk `stock <= min_stock`, riwayat stok masuk/keluar | `inventory_items`, `inventory_logs` |
| **6** | **Log Audit** | Pantau hapus order, ubah rak/kurir, pengeluaran, stok, deposit, kelola user, setting QRIS | `audit_logs` |
| **7** | **Kelola Cabang** | Tambah/edit cabang (termasuk **No. WA Cabang**), generate & rotasi `store_key`, status sync terakhir tiap HP, daftar user kasir | `outlets`, `owner_users`, `users` |

- **Filter Global:** Pilih Cabang (*Semua Cabang* / per cabang) & Periode (*Hari Ini* / *7 Hari* / *Bulan Ini* / *Kustom*).
- **Prinsip Aman:** Data operasional mayoritas *read-only* di web (input tetap di HP kasir cabang). Aksi tulis dari web hanya kelola cabang, rotasi `store_key`, akun manager, dan profil usaha.

### Identitas Visual & Prototype Interaktif
- **Palet Warna (selaras dengan APK):** Primary `#0B63E5`, Light `#2196F3`, Dark `#0842A0`, Surface `#E8F3FF`, Background `#F4F8FE`, Card `#FFFFFF`.
- **Tipografi:** Poppins (`font-variant-numeric: tabular-nums` untuk angka Rupiah).
- **Prototype Web (dapat dibuka langsung di browser):**
  - `server/public/track/index.html` — Halaman Tracking Publik (*mobile-first*, timeline 4 langkah, nomor rak, ringkasan bayar, tombol WA cabang).
  - `server/public/track/kurir/index.html` — Prototype Web Kurir ringan (*mobile-first*, filter jemput/antar/selesai, link Google Maps gratis, ubah status pengantaran, & unggah foto bukti serah-terima).
  - `server/public/track/jemput/index.html` — Prototype Form Request Jemput Pelanggan (*mobile-first*, pilih cabang, nama, WA, alamat/titik Maps GPS, jadwal jemput, catatan, & konfirmasi WA).
  - `server/public/owner/index.html` — Dashboard Multi-Cabang Owner responsif (sidebar desktop / drawer mobile, 7 menu interaktif, filter cabang & periode).

---

### Fitur Antar-Jemput Hybrid (`track.domainmu.id/kurir/` & `track.domainmu.id/jemput/`)
Dirancang agar tetap **100% offline-ready** di HP kasir, sekaligus **real-time** di lapangan tanpa membuat APK terpisah dan tanpa API berbayar (tanpa Google Maps API & tanpa GPS live streaming):

1. **Mode Offline (Free / Tanpa Internet):**
   - Kasir input order antar-jemput (`is_delivery`, `courier_name`, `delivery_fee` — sudah ada di SQLite APK & PostgreSQL server).
   - Kirim detail alamat + link Google Maps manual (`https://maps.google.com/?q=...`) ke kurir lewat **Share WA** (`wa.me`).
2. **Mode Online / Hybrid (Pro):**
   - **Status Pengantaran (`delivery_status`):** `pickup_requested` (diminta jemput) → `picked_up` (sudah dijemput) → `out_for_delivery` (sedang diantar) → `delivered` (terkirim + foto bukti).
   - **Web Kurir Ringan (`track.domainmu.id/kurir/`):** Kurir cukup membuka link di browser HP untuk melihat antrean jemput/antar hari ini, klik **"Buka Google Maps"**, ubah status pengantaran, dan unggah foto bukti (terkompresi **≤ 300 KB**, disimpan di `/opt/simpun/uploads/`).
   - **Form Request Jemput Pelanggan (`track.domainmu.id/jemput/`):** Pelanggan mengisi cabang, nama, No. WA, alamat/titik GPS browser, tanggal & jam jemput, serta catatan → masuk sebagai **antrean jemput** di HP kasir (saat online) dan Dashboard Owner.
   - **Terhubung ke Tracking & Laporan:** Update status kurir otomatis muncul di halaman tracking pelanggan (`track.`) dan rekap ongkir (`delivery_fee`) / setoran kurir di `cabang.`.
3. **Tambahan Skema Ringan (Saat Implementasi):**
   - Tambah kolom di `orders` atau tabel `delivery_tasks`: `delivery_status`, `pickup_address`, `delivery_maps_url`, `pickup_schedule`, `delivery_proof_url`, `delivered_at`.
   - Endpoint ringan: `POST /api/v1/pickup-requests` (publik, *rate-limited*), `GET /api/v1/courier/tasks`, dan `PATCH /api/v1/courier/tasks/{id}/status`.

---

### Panel Super Admin Platform (`admin.domainmu.id`)
Khusus untuk **`super_admin`** (pemilik platform Simpun Laundry) mengelola seluruh pengusaha dan pendapatan langganan:
- **Daftar Pengusaha (`tenants`) & Ringkasan Platform:** total tenant, Pro aktif, jumlah cabang, dan daftar akun yang akan *expired* dalam 7 hari.
- **Aktivasi / Perpanjang / Suspend Paket:** aktifkan Pro (`+30 hari` / `+1 tahun`), ubah `max_outlets`, atau tangguhkan akun spam.
- **Mengatur Harga Paket (`plans`):** atur nama paket (`Free`, `Pro`, dsb.), harga bulanan/tahunan, batas `max_outlets`, dan daftar fitur aktif.
- **Daftar Pembelian (`subscription_orders`):** riwayat seluruh transaksi langganan (`pending` / `paid` / `expired` / konfirmasi manual) + pencarian & filter.
- **Rincian Pendapatan:** grafik & total pendapatan langganan harian/bulanan/tahunan serta ringkasan per paket.
- **Pengaturan Payment Gateway (`platform_settings`):** integrasi **doit.id** (`https://doit.id/docs/`, fallback transfer manual):
  - **Base URL:** `https://pay.doit.id`
  - **Auth:** `Authorization: Bearer pb_test_xxx` (sandbox) / `pb_live_xxx` (live)
  - **Buat Tagihan:** `POST /v1/payments` dengan header `Idempotency-Key` dan body `{ amount, rail, reference }` (mis. `qris` atau VA)
  - **Webhook:** menerima event `payment.paid` & `payment.expired`, wajib memverifikasi header **`PayBridge-Signature: t=...,v1=...`** (`v1 = HMAC-SHA256(signing_secret, t + "." + rawBody)` dengan perbandingan *constant-time*) serta *idempotent* terhadap webhook ganda.
  - Semua secret (`api_key`, `signing_secret`) disimpan terenkripsi di server dan tidak pernah dikirim balik ke frontend dalam teks polos.
- **Email Notifikasi (`platform_settings`):** menggunakan **Brevo HTTP API** (bukan SMTP):
  - **Base URL:** `https://api.brevo.com/v3`
  - **Endpoint:** `POST /v3/smtp/email` dengan header `api-key: <BREVO_API_KEY>` (terenkripsi di server)
  - **Aturan Trigger (2 Kondisi):**
    1. **Pembayaran Terverifikasi `paid`** — dari webhook `doit.id` event `payment.paid` yang valid atau klik *Konfirmasi Lunas* oleh admin pada transfer manual (tidak dikirim untuk invoice `pending`/`expired`).
    2. **Lupa / Reset Password** — dari `POST /api/v1/owner/forgot-password` (tautan token acak sekali pakai, berlaku 30 menit, mengarah ke `cabang.domainmu.id/login.html?reset_token=...`).
  - **Isi Email Pembayaran:** detail pembelian (*invoice, paket, nominal, masa berlaku*), kredensial awal acak *(sekali pakai — wajib ganti password saat login pertama di HP)*, `store_key` Cabang Utama, link Dashboard Owner (`cabang.domainmu.id`), serta **link download APK** (`apk_download_url` — bisa diisi link **Google Drive** sebelum rilis atau **Google Play Store** setelah resmi rilis).

---

### Manajemen Domain Otomatis (1 Variabel `.env` + 1 Skrip Deploy)
- **Dinamis di Server Go:** Cukup isi **`APP_DOMAIN=domainmu.id`** di `/opt/simpun/.env`. Backend Go otomatis merender **`/robots.txt`** dan **`/sitemap.xml`** mengikuti `APP_DOMAIN` (dengan fallback `Host` header), sehingga tidak perlu mengedit file SEO satu per satu.
- **Untuk `canonical` & Open Graph di HTML statis:** Jalankan **1 perintah** saat deploy pertama di VPS:
  ```bash
  ./deploy/set-domain.sh domainasli.id
  ```
  Skrip otomatis memperbarui `Caddyfile`, seluruh tag `canonical` / OG di `public/landing/*.html`, serta `APP_DOMAIN` di `.env`.

---

## 9. Tahapan Pengerjaan

| Tahap | Fokus | Hasil |
|---|---|---|
| **Tahap 1** | Pondasi Backend + **B2 Link Tracking** | Folder `server/` (Go + PostgreSQL + Caddy + `systemd`, skema `001_init.sql` lengkap), halaman `track.`, dan integrasi aplikasi Flutter **`SQLite v6`** (`entity_uuid`, `tracking_token`, `sync_queue`, `vouchers`, `voucher_usages`, menu `Settings → Koneksi Cabang`, `TrackingSyncService` + Share WA) |
| **Tahap 2** | **B3 Multi-Cabang + Antar-Jemput Hybrid + Dashboard Owner** | Sync penuh 11 tabel, **implementasi API Go antar-jemput hybrid** (`POST /api/v1/pickup-requests`, `GET /api/v1/courier/tasks`, `PATCH /api/v1/courier/tasks/{id}/status`, upload foto bukti ≤ 300 KB), antrean jemput di HP kasir saat online, halaman `cabang.` (filter gabungan / per cabang), manajemen `store_key`, dan `forgot/reset-password` |
| **Tahap 3** | **Monetisasi SaaS + Landing + Super Admin** | Halaman marketing `landing.` (lengkap SEO), Panel Super Admin `admin.`, checkout & perpanjangan **`doit.id`** (`POST /api/v1/owner/subscribe` + webhook `PayBridge-Signature`), notifikasi **Brevo API** khusus `paid`, *rate limiting*, dan cron backup `pg_dump` harian |

---

## 10. Keputusan yang Ditunda / Diarsipkan

- **Backup Cloud Otomatis per Pemilik Usaha (Google Drive / S3):** *Dibatalkan* karena setup OAuth/API per pemilik terlalu rumit untuk UMKM. Metode **Backup & Pulihkan 1-klik lokal/share** yang sudah ada tetap dipertahankan.
- **IoT Mesin Cuci (Self-Service QRIS + ESP32 + MQTT):** *Diarsipkan* sebagai referensi jangka panjang jika nanti menyasar segmen laundry *self-service* skala besar (di luar fokus UMKM saat ini).
