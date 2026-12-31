# Aturan Kerja Proyek Simpun

## 1. Git Commit & Push
- **Jangan pernah** menjalankan `git commit` atau `git push` secara otomatis tanpa perintah eksplisit dari pengguna.
- Semua perubahan tetap disimpan di **lokal** sampai pengguna meminta push.
- **Pesan commit & draft changelog wajib berbahasa Indonesia** yang jelas dan ramah pengguna (karena `.github/workflows/release-production.yml` mengambil `git log -n 10 --pretty=format:'- %s'` langsung sebagai draft `changelog` siap copy-paste ke Panel Super Admin → `Update Aplikasi`). Hindari prefix teknis bahasa Inggris seperti `feat:` / `fix:`.

## 2. Aturan Kenaikan Versi & Rilis APK
- **`git commit` / `git push` (biasa):**
  - Nomor versi **TIDAK diubah** (`pubspec.yaml` & `lib/core/constants/app_constants.dart` tetap sama).
  - Dipakai untuk *testing* melalui `.github/workflows/build-apk.yml`.
- **`"naikkan versi dan push"` / `"push dan naik"`:**
  1. Cek versi terakhir di `pubspec.yaml` (`version: x.y.z+N`).
  2. Naikkan versi + build number (`N+1`; `patch` `x.y.(z+1)` untuk perbaikan/fitur kecil, `minor` `x.(y+1).0` untuk fitur besar).
  3. Perbarui **kedua file sekaligus** agar selalu sama:
     - `pubspec.yaml` (`version: x.y.z+N`)
     - `lib/core/constants/app_constants.dart` (`static const String appVersion = 'x.y.z';` **dan** `static const int appBuildNumber = N;`)
  4. Jalankan `git commit` dan `git push` agar siap dibuild lewat `.github/workflows/release-production.yml` (yang otomatis mencetak ringkasan siap copy-paste ke Panel Super Admin → `Update Aplikasi` di halaman Summary GitHub Actions).
