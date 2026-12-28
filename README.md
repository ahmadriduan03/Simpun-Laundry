# Simpun Laundry

<p align="center">
  <img src="assets/icons/logolaundry.png" alt="Simpun Laundry Logo" width="180"/>
</p>

<p align="center">
  <strong>Aplikasi Kasir Laundry Full Offline — Cepat, Aman, dan Jalan Tanpa Internet</strong>
</p>

---

## Tentang Aplikasi

**Simpun Laundry** adalah aplikasi kasir (*Point of Sale*) laundry berbasis **Flutter** yang berjalan **100% offline**. Seluruh data transaksi, pelanggan, stok, pengeluaran, dan laporan tersimpan lokal di perangkat menggunakan SQLite tanpa memerlukan koneksi internet atau server berbayar.

### Fitur Utama

- **100% Full Offline** — Semua operasional berjalan tanpa internet
- **Manajemen Order & Layanan** — Order kiloan (`kg`), satuan (`pcs`), dan luas (`m²`), diskon per order, DP/pelunasan, serta dukungan data antar-jemput & nomor rak
- **Manajemen Pelanggan** — Database pelanggan lengkap dengan riwayat order dan statistik belanja
- **Deposit, Kuota & Loyalitas** — Top-up & pemakaian saldo member, paket kuota (kg), poin loyalitas, dan preferensi cucian pelanggan
- **Pengeluaran & Laba Bersih** — Pencatatan biaya operasional per kategori dan perhitungan laba bersih otomatis
- **Stok Bahan Baku** — Pengelolaan stok deterjen, parfum, pelembut, plastik packing, serta peringatan stok menipis
- **Log Audit Aktivitas** — Mencatat aktivitas penting (hapus order, kelola user, stok, pengeluaran, deposit, pengaturan QRIS)
- **QRIS Offline** — Penyimpanan payload QRIS statis toko & generator QRIS dinamis lokal (EMVCo Tag 54 + CRC-16)
- **Laporan & Export Excel** — Laporan harian, mingguan, bulanan, dan kustom lengkap dengan grafik serta export `.xlsx` numerik
- **Cetak Struk Thermal Bluetooth** — Dukungan printer thermal Bluetooth 58mm & 80mm (ESC/POS)
- **Share WhatsApp** — Kirim struk digital dan notifikasi status order via WhatsApp
- **Backup & Pulihkan Database** — Cadangkan dan pulihkan seluruh data SQLite lokal
- **Multi User (RBAC)** — Pemisahan hak akses **Owner** dan **Kasir** dengan password hashing **PBKDF2-HMAC-SHA256** (20.000 iterasi) dan proteksi *lockout* login

---

## Tech Stack

| Teknologi | Fungsi |
|---|---|
| **Flutter & Dart** | UI cross-platform (Android / iOS / Web) |
| **flutter_bloc (Cubit)** | State management |
| **sqflite** | Database lokal SQLite (versi 4 dengan migrasi aman) |
| **shared_preferences** | Penyimpanan sesi & preferensi lokal |
| **google_fonts** | Tipografi Poppins |
| **fl_chart** | Grafik laporan |
| **print_bluetooth_thermal & esc_pos_utils_plus** | Cetak struk thermal Bluetooth |
| **excel** | Export laporan ke `.xlsx` |
| **share_plus & url_launcher** | Berbagi file & kirim nota WhatsApp |
| **crypto** | Hashing password PBKDF2-HMAC-SHA256 |
| **sqflite_common_ffi** | Pengujian unit database (`flutter test`) |

---

## Arsitektur Proyek

```text
lib/
├── core/
│   ├── constants/       # Konstanta aplikasi & konfigurasi
│   ├── exceptions/      # Exception khusus database
│   ├── services/        # Printer, WhatsApp, export Excel, backup, session
│   ├── theme/           # Design system (tema biru Simpun Laundry)
│   └── utils/           # Formatter, generator invoice, PBKDF2, QRIS EMVCo
├── data/
│   ├── database/        # SQLite helper, migrasi v1 → v4, seed default & demo
│   ├── models/          # Order, Customer, Service, Payment, Expense, Inventory, Deposit, AuditLog, User
│   └── repositories/    # Operasi CRUD & transaksi database
├── logic/
│   ├── access/          # Guard hak akses Owner/Kasir
│   └── cubits/          # State management per fitur
├── presentation/
│   ├── screens/         # Auth, Onboarding, Dashboard, Orders, Customers, Services, Reports, Settings, Expenses, Inventory, Audit
│   └── widgets/         # Komponen UI reusable
└── main.dart            # Entry point aplikasi
test/                    # 10 file unit & widget test
```

---

## Menjalankan di Lokal (Jika Flutter Terpasang)

```bash
flutter pub get
flutter test
flutter run
```

Untuk mencoba dengan data contoh:

```bash
flutter run --dart-define=DEMO_DATA=true
```

---

## Build APK & AAB via GitHub Actions

Proyek ini sudah dilengkapi workflow GitHub Actions di `.github/workflows/`:

1. **`build-apk.yml`** — Build APK testing (manual `workflow_dispatch`): menjalankan `flutter pub get`, `flutter_launcher_icons`, `flutter analyze`, `flutter test`, lalu build APK.
2. **`release-production.yml`** — Build signed **`.aab` + `.apk`** untuk rilis produksi / Google Play Store.

Panduan lengkap aktivasi rilis produksi tersedia di [docs/PANDUAN_GITHUB_ACTIONS.md](docs/PANDUAN_GITHUB_ACTIONS.md).

---

## Login Pertama

| Role | Username | Password |
|---|---|---|
| Owner | `owner` | `admin123` |

> **Penting:** Segera ubah password bawaan setelah login pertama melalui menu **Settings → Ubah Password**.

---

## Tema Warna

| Peran | Hex |
|---|---|
| Primary | `#0B63E5` |
| Primary Light | `#2196F3` |
| Primary Dark | `#0842A0` |
| Primary Surface | `#E8F3FF` |
| Background | `#F4F8FE` |

---

## Lisensi

Proyek ini dilisensikan di bawah MIT License.
