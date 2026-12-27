# Panduan GitHub Actions & Rilis Produksi

Dokumentasi ini menyimpan daftar langkah untuk membangun APK testing dan mengaktifkan rilis produksi (`.aab` + `.apk`) tanpa perlu menginstal Flutter atau Kotlin di komputer lokal.

---

## 1. Workflow yang Sudah Disiapkan

| File | Fungsi | Pemicu | Output |
|---|---|---|---|
| `.github/workflows/build-apk.yml` | Build APK untuk testing | Manual (`workflow_dispatch`) | Artifact `.apk` (14 hari) |
| `.github/workflows/release-production.yml` | Build signed `.aab` + `.apk` untuk produksi / Play Store | Manual (`workflow_dispatch`) atau push tag `v*` | Artifact `.aab` & `.apk` (30 hari) + GitHub Release (jika lewat tag) |

> **Catatan kuota:** GitHub Actions hanya menghitung menit saat workflow **benar-benar dijalankan**, bukan berdasarkan jumlah file `.yml`. Selama hanya `git push` biasa tanpa menekan **Run workflow**, pemakaian kuota = **0 menit**.

---

## 2. Cara Build APK Testing (Tanpa Signing Produksi)

1. Push proyek ini ke repository GitHub (public atau private).
2. Buka tab **Actions** di GitHub.
3. Pilih workflow **Build APK (Testing)**.
4. Klik **Run workflow** → pilih opsi jika perlu:
   - `run_analyze`: `true` (default) untuk cek error kode sebelum build.
   - `split_per_abi`: `false` (default) untuk 1 APK universal, atau `true` untuk APK terpisah per arsitektur (ukuran lebih kecil).
5. Setelah selesai, buka run tersebut dan download file di bagian **Artifacts** (`laundry-jagoflutter-apk`).

---

## 3. Checklist Aktivasi Workflow Produksi (Saat Siap Rilis)

Lakukan langkah-langkah berikut hanya ketika sudah siap merilis versi produksi / upload ke Google Play Store:

### A. Buat Keystore Release (sekali saja)
Jalankan di terminal (karena JDK 21 sudah terpasang di lokal, `keytool` tersedia):

```powershell
keytool -genkey -v -keystore upload-keystore.jks -keyalg RSA -keysize 2048 -validity 10000 -alias upload
```

> **PENTING:** Simpan file `upload-keystore.jks` beserta password dan alias-nya di tempat aman. Jangan pernah di-commit ke Git! Jika hilang, aplikasi tidak bisa di-update di Google Play Store.

### B. Convert Keystore ke Base64 (PowerShell)
```powershell
[Convert]::ToBase64String([IO.File]::ReadAllBytes("upload-keystore.jks")) | Set-Clipboard
```
Hasil Base64 otomatis tersalin ke clipboard.

### C. Tambahkan 4 GitHub Secrets
Buka repo GitHub → **Settings** → **Secrets and variables** → **Actions** → **New repository secret**:

| Nama Secret | Isi |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | Hasil Base64 dari langkah B |
| `ANDROID_STORE_PASSWORD` | Password keystore |
| `ANDROID_KEY_PASSWORD` | Password key |
| `ANDROID_KEY_ALIAS` | Alias key (contoh: `upload`) |

### D. Update `.gitignore`
Tambahkan baris berikut ke `.gitignore` agar file rahasia tidak pernah ter-commit:

```gitignore
# Android release signing
android/key.properties
*.jks
*.keystore
```

### E. Update `android/app/build.gradle.kts`
Ubah konfigurasi `release` agar membaca `android/key.properties` (tidak lagi memakai `debug` key):

```kotlin
import java.util.Properties
import java.io.FileInputStream

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    // ... konfigurasi lainnya tetap sama ...

    signingConfigs {
        if (keystorePropertiesFile.exists()) {
            create("release") {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}
```

*(Dengan kondisi `if (keystorePropertiesFile.exists())`, workflow testing `build-apk.yml` tetap bisa berjalan normal tanpa secrets.)*

### F. Pastikan `applicationId` & Versi Sudah Benar
- `applicationId` di `android/app/build.gradle.kts` (saat ini: `com.jagoflutter.laundryoffline`).
- `version` di `pubspec.yaml` (format `nama_versi+build_number`, contoh: `1.0.1+2`). Naikkan setiap kali rilis baru.

---

## 4. Cara Menjalankan Rilis Produksi

Ada 2 cara:
- **Manual:** Tab **Actions** → **Release Production (AAB + APK)** → **Run workflow**. Download `.aab` dan `.apk` dari bagian **Artifacts**.
- **Via Git Tag (otomatis membuat GitHub Release):**
  ```powershell
  git tag v1.0.1
  git push origin v1.0.1
  ```
  Setelah selesai, file `.aab` dan `.apk` tersedia di tab **Releases** maupun **Actions → Artifacts**.

---

## 5. Catatan Tambahan Sebelum Upload ke Play Store
- Ganti password default owner (`owner` / `admin123`) atau tambahkan layar setup akun awal.
- Pertimbangkan menonaktifkan backup otomatis (`android:allowBackup="false"` di `AndroidManifest.xml`).
- Pastikan tidak ada file APK lama (~56 MB) di root repo yang ikut ter-push ke Git.
