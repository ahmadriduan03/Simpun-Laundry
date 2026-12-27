# Laundry Offline — source code kelas Laundry App Full Offline dengan Flutter (versi Desember 2026)

Isi:
- `app-flutter/` — aplikasi kasir laundry Flutter 3.47 untuk HP Android. Tanpa server: data di SQLite di HP,
  struk lewat printer thermal Bluetooth 58 mm, laporan + ekspor Excel, backup & pulihkan, akun owner & kasir.

Demo: https://laundryoffline.jagofullstack.com (APK berisi data contoh "Laundry Bersih Ceria").
Akun demo (hanya saat dibangun dengan `DEMO_DATA=true`): owner / admin123, kasir / kasir123.

## Menjalankan

```
cd app-flutter
flutter pub get
flutter test
flutter run                                   # seperti versi kelas (login owner / admin123 saat DB baru, langsung ganti sandinya)
flutter run --dart-define=DEMO_DATA=true      # dengan data contoh + kartu akun demo di layar login
```

Rilis:
```
flutter build apk --release --target-platform android-arm64
```
Buat keystore sendiri sebelum rilis ke pelanggan (lihat Modul 6). Jangan pernah meng-commit keystore.

## Catatan

- Versi ini lebih baru dari rekaman sesi (Januari 2026): sudah Flutter 3.47 dan berisi perbaikan
  uang, laporan, akses, struk, dan backup. Ikuti bacaan kelas bila berbeda dengan rekaman.
- Database naik ke versi 3 (kolom diskon). Data dari versi kelas tetap aman saat aplikasi di-update.
