# Rencana Pengembangan Fase B: Fitur Online / Hybrid (Fokus UMKM)

Dokumen ini menjelaskan rancangan teknis untuk mengembangkan **Simpun Laundry** dari aplikasi **100% offline** menjadi **hybrid (offline-first + cloud sync)** dengan **3 fokus utama untuk UMKM**:

1. **B1 — Backup Cloud Otomatis (Google Drive / Cloud Storage)**
2. **B2 — Link Tracking Status Publik (Real-Time via WhatsApp)**
3. **B3 — Multi-Cabang (Multi-Outlet) & Dashboard Owner**

> **Prinsip Utama:** Aplikasi kasir di gerai harus tetap bisa beroperasi normal saat internet mati (*offline-first*). Cloud hanya bertindak sebagai lapisan backup, sinkronisasi, dan portal pelanggan.  
> **Catatan:** Fitur **IoT Mesin Cuci (Self-Service QRIS)** dipindahkan ke bagian **Arsip / Ditunda** di bawah karena di luar kebutuhan utama UMKM saat ini.

---

## 1. Arsitektur Umum (Hybrid Offline-First)

```text
┌───────────────────────────┐        HTTPS / REST API         ┌──────────────────────────┐
│  Aplikasi Kasir (Flutter) │ ◄─────────────────────────────► │     Backend Cloud API    │
│  SQLite + Sync Queue      │    (Sync saat ada internet)     │  (Supabase / Node / Go)  │
└───────────────────────────┘                                 └────────────┬─────────────┘
                                                                           │
                          ┌────────────────────────────────────────────────┼────────────────────┐
                          ▼                                                ▼                    ▼
              ┌───────────────────────┐                      ┌──────────────────────┐  ┌──────────────────┐
              │  Web Tracking Publik  │                      │  Dashboard Owner     │  │  MQTT / Webhook  │
              │  (Next.js / HTML)     │                      │  Multi-Cabang        │  │  ESP32 Mesin     │
              └───────────────────────┘                      └──────────────────────┘  └──────────────────┘
```

### Rekomendasi Tech Stack Backend (Efisien untuk UMKM)
- **Database & Auth Cloud:** **Supabase (PostgreSQL)** atau **Firebase Firestore** (gratis untuk skala awal, ada Row Level Security).
- **API / Webhook:** Supabase Edge Functions atau Node.js (Fastify/Express) / Go.
- **Web Tracking Publik:** Next.js / Astro / Cloudflare Pages (ringan & gratis hosting).
- **Payment Gateway QRIS Dinamis:** Midtrans, Xendit, atau Tripay (untuk verifikasi bayar otomatis via webhook).
- **IoT Hardware:** ESP32 + modul relay + MQTT Broker (HiveMQ Cloud / EMQX).

---

## 2. Fitur B1: Link Tracking Status Publik (Real-Time)

Pelanggan menerima tautan di nota WhatsApp, misalnya:
`https://track.namalaundry.id/LNDR-260115-0001?t=<token_acak>`

### A. Perubahan Database
1. **Di SQLite lokal (`orders`):**
   - `public_tracking_token TEXT` (random UUID/hex 16–32 karakter agar tidak mudah ditebak orang lain).
   - `last_synced_at TEXT` (timestamp sinkronisasi terakhir).
2. **Di PostgreSQL Cloud (`public_order_status`):**
   - Menyimpan **hanya data non-sensitif**: `tracking_token`, `invoice_no`, `outlet_name`, `customer_first_name`, `status`, `due_date`, `rack_location`, `total_price`, `paid`, `updated_at`.
   - **Jangan** mengekspos nomor HP lengkap, alamat lengkap, atau data pelanggan lain.

### B. Alur Kerja
1. Kasir membuat order / mengubah status di aplikasi Flutter.
2. Status disimpan ke SQLite lokal terlebih dahulu (instan, tidak tergantung sinyal).
3. Record ditambahkan ke tabel antrean **`sync_queue`**.
4. Saat ada internet, background worker mengirim perubahan ke endpoint `POST /api/tracking/upsert`.
5. Saat pelanggan membuka link dari WA, halaman web menampilkan progres timeline (*Pending → Proses → Siap Ambil → Selesai*) dan sisa pembayaran.

### C. Keamanan
- Gunakan **token acak** (`tracking_token`), bukan angka `id` berurutan (`?id=123`) untuk mencegah enumerasi order.
- Tambahkan **rate limiting** pada endpoint publik.
- Hapus/arsipkan link otomatis 30 hari setelah status `done`.

---

## 3. Fitur B2: Multi-Cabang (Multi-Outlet)

Memungkinkan *owner* memantau beberapa gerai dari satu dashboard secara terpusat.

### A. Perubahan Skema Data
Tambahkan kolom di hampir semua tabel inti:
- `outlets` (tabel baru): `id`, `code`, `name`, `address`, `phone`, `is_active`
- `outlet_id TEXT` pada: `users`, `customers` (opsional global/per outlet), `orders`, `payments`, `expenses`, `inventory_items`, `audit_logs`
- Gunakan **`uuid TEXT` sebagai ID sinkronisasi global** (selain `id INTEGER AUTOINCREMENT` lokal) agar tidak terjadi bentrok ID antar cabang!
- Tambahkan kolom `updated_at` dan `deleted_at` (*soft delete*) di semua tabel yang di-sync.

### B. Mekanisme Sinkronisasi (*Sync Engine*)
1. **Tabel `sync_queue` di lokal:**
   - `id`, `entity_type`, `entity_uuid`, `operation` (`insert`/`update`/`delete`), `payload_json`, `retry_count`, `created_at`.
2. **Aturan Conflict Resolution:**
   - **Order & Status:** *Last-Write-Wins* berdasarkan `updated_at` UTC server.
   - **Payments / Expenses / Audit Logs:** *Append-only* (tidak pernah di-overwrite, selalu ditambah sebagai transaksi baru).
   - **Stok Bahan Baku:** Sinkronisasi berbasis *delta* (`inventory_logs`), bukan menimpa angka akhir.
3. **Hak Akses (RBAC Cloud):**
   - `super_owner`: lihat semua cabang & bandingkan performa antar outlet.
   - `branch_manager`: kelola 1 cabang tertentu.
   - `kasir`: hanya input order & lihat data cabang tempat bertugas.

### C. Dashboard Owner
- Perbandingan omzet & laba bersih antar cabang.
- Ringkasan order tertunda/overdue per cabang.
- Peringatan stok bahan baku menipis di tiap gerai.

---

## 4. Fitur B1: Backup Cloud Otomatis (Google Drive / Cloud Storage)

Melengkapi fitur *Backup & Pulihkan* lokal dengan cadangan otomatis ke cloud agar data usaha tetap aman walaupun HP hilang atau rusak total.

- Export database SQLite terenkripsi secara berkala (harian/mingguan saat ada Wi-Fi).
- Menyimpan riwayat 7–30 cadangan terakhir di akun cloud owner (Google Drive atau Supabase Storage / S3).
- Pemulihan 1 klik saat login di HP baru.

---

## 5. Tahapan Implementasi yang Disarankan

| Fase | Fokus | Estimasi | Ketergantungan |
|---|---|---|---|
| **B.1** | Stabilisasi Offline + Backup Cloud Otomatis (Google Drive / Storage) | 1–2 minggu | Setelah Fase A selesai |
| **B.2** | Backend API + UUID Global + `sync_queue` + Link Tracking Publik | 3–4 minggu | B.1 |
| **B.3** | Multi-Cabang (RBAC Cloud + Dashboard Owner Web/Mobile) | 4–6 minggu | B.2 |

---

## 6. Estimasi Biaya Operasional Awal (Skala UMKM)
- **Supabase / Cloud DB Free Tier:** Rp0 / bulan (cukup untuk 1–3 cabang awal).
- **Web Tracking (Cloudflare Pages / Vercel Free):** Rp0 / bulan.
- **Domain khusus (`.id` / `.com`):** ~Rp150.000 – Rp250.000 / tahun.

---

## Arsip / Ditunda: IoT Mesin Cuci (Self-Service QRIS)

> *Disimpan sebagai referensi jangka panjang — tidak masuk fokus UMKM saat ini.*

Pelanggan scan stiker QR di mesin cuci → bayar QRIS → mesin menyala otomatis selama durasi paket (mis. 45 menit).

### A. Komponen Perangkat Keras (per Mesin)
- **ESP32** (Wi-Fi built-in, hemat daya)
- **Relay Module** (terisolasi dengan *optocoupler* untuk memicu tombol Start/power panel mesin)
- **Box pelindung IP65** (tahan percikan air & kelembapan ruang laundry)
- *(Opsional)* **Sensor arus ACS712 / PZEM-004T** untuk memverifikasi mesin benar-benar sedang berputar/berjalan.

### B. Arsitektur & Alur Transaksi
1. Setiap mesin ditempel QR unik: `https://pay.namalaundry.id/m/<outlet_code>-<machine_id>`.
2. Pelanggan memilih program (cuci 30 menit / 45 menit / pengering 40 menit) → sistem membuat transaksi **QRIS Dinamis** lewat Payment Gateway.
3. Setelah pembayaran sukses, Payment Gateway mengirim **webhook terverifikasi (signature check)** ke backend.
4. Backend menyimpan transaksi dan mengirim perintah JSON via **MQTT (TLS/SSL)**:
   - Topic: `laundry/<outlet_id>/machines/<machine_id>/cmd`
   - Payload: `{"action":"START","duration_minutes":45,"tx_id":"TX-2026...","nonce":"..."}`
5. ESP32 memvalidasi `nonce` (mencegah *replay attack*), menyalakan relay sesuai durasi, lalu mengirim status ACK kembali ke topic `.../status`.
6. Aplikasi kasir menampilkan status tiap mesin secara *live*: `Idle`, `Running (sisa menit)`, `Offline`, `Error`.

### C. Pengamanan & Fallback
- **Idempotency:** Satu `tx_id` hanya boleh menyalakan mesin **1 kali**.
- **Safety Timeout:** ESP32 memiliki timer lokal — jika koneksi internet putus di tengah jalan, mesin tetap menyelesaikan durasi dan mati otomatis tepat waktu.
- **Manual Override Kasir:** Kasir/owner tetap bisa menyalakan mesin secara manual dari app (tercatat di `audit_logs`) jika webhook payment gateway terlambat.
- **Sertifikasi Keselamatan Listrik:** Pemasangan relay ke mesin tegangan tinggi (220V) wajib dikerjakan oleh teknisi listrik berlisensi.

---

### D. Catatan Biaya Hardware (Jika Nanti Diaktifkan)
- **Hardware IoT per mesin:** ~Rp150.000 – Rp350.000 / mesin (ESP32 + relay + adaptor + box IP65).
- **Fee QRIS Payment Gateway:** mengikuti regulasi MDR BI / penyedia gateway (~0,7% per transaksi).
