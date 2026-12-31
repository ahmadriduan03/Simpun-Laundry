# Panduan Deploy Simpun di VPS Ubuntu (1 vCPU / 1 GB RAM)

Panduan lengkap dari nol sampai **live production** tanpa Docker, untuk arsitektur **1 domain utama (`simpun.biz.id`) + 4 subdomain** menggunakan **Go + PostgreSQL + Caddy + `systemd`**.

| Domain / Subdomain | Fungsi |
|---|---|
| `simpun.biz.id` & `www.simpun.biz.id` | Halaman Marketing (Landing Page) + `/robots.txt` & `/sitemap.xml` dinamis |
| `track.simpun.biz.id` | Halaman Tracking Publik (`/?t=<token>`) & Form Request Jemput (`/jemput/?tenant=<id>&outlet=<id>`) |
| `cabang.simpun.biz.id` | Dashboard Owner & Branch Manager (`login.html` untuk daftar, login & lupa password) |
| `admin.simpun.biz.id` | Panel Super Admin Platform (`login.html`, kelola tenant/bypass daftar, paket, gateway, email, update APK/web) |
| `api.simpun.biz.id` | Backend API Go (sync HP cabang, antrean jemput, tracking publik, webhook `doit.id`) |

**Estimasi penggunaan RAM:** ~100–160 MB (Go ~15–25 MB, PostgreSQL tuned ~70–100 MB, Caddy ~20–30 MB).

---

## Langkah 1 — Setting DNS (Wajib Sebelum SSL Caddy)

Di panel DNS **`simpun.biz.id`** (Cloudflare / Niagahoster / DomaiNesia / dll.), arahkan semua record berikut ke **IP Publik VPS** kamu (`IP_VPS`):

| Type | Name / Host | Value | Proxy / TTL |
|---|---|---|---|
| `A` | `@` | `IP_VPS` | DNS Only / Auto |
| `A` | `www` | `IP_VPS` | DNS Only / Auto |
| `A` | `track` | `IP_VPS` | DNS Only / Auto |
| `A` | `cabang` | `IP_VPS` | DNS Only / Auto |
| `A` | `admin` | `IP_VPS` | DNS Only / Auto |
| `A` | `api` | `IP_VPS` | DNS Only / Auto |

> Tunggu propagasi DNS (biasanya 2–15 menit). Jika memakai Cloudflare, matikan proxy (awan abu-abu) sementara saat penerbitan SSL pertama kali.

---

## Langkah 2 — Setting Awal VPS Ubuntu (22.04 / 24.04)

Login SSH ke VPS:
```bash
ssh root@IP_VPS
```

Update sistem & pasang paket dasar:
```bash
apt update && apt upgrade -y
apt install -y curl git ufw unzip fail2ban ca-certificates gnupg lsb-release
```

Set zona waktu server ke **UTC** (standar SaaS multi-wilayah untuk **WIB / WITA / WIT**):
```bash
timedatectl set-timezone UTC
```
> **Kenapa UTC?** Karena Simpun melayani seluruh wilayah Indonesia sekaligus (**WIB / `Asia/Jakarta` UTC+7**, **WITA / `Asia/Makassar` UTC+8**, dan **WIT / `Asia/Jayapura` UTC+9**). Semua waktu di server & PostgreSQL (`TIMESTAMPTZ`) disimpan seragam dalam **UTC**, lalu aplikasi HP kasir dan browser pelanggan otomatis menampilkan waktu sesuai zona waktu masing-masing perangkat — tidak ada selisih atau bentrok jam antar wilayah.

### Buat Swap File 2 GB (Wajib untuk VPS 1 GB RAM)
Mencegah *Out-Of-Memory (OOM)* saat kompilasi Go atau lonjakan trafik:
```bash
fallocate -l 2G /swapfile
chmod 600 /swapfile
mkswap /swapfile
swapon /swapfile
echo '/swapfile none swap sw 0 0' >> /etc/fstab
sysctl vm.swappiness=10
echo 'vm.swappiness=10' >> /etc/sysctl.conf
free -h
```

### Aktifkan Firewall (UFW)
Hanya buka SSH, HTTP, dan HTTPS. Port PostgreSQL (`5432`) dan Go API (`8080`) **tidak dibuka ke publik**:
```bash
ufw allow OpenSSH
ufw allow 80/tcp
ufw allow 443/tcp
ufw allow 443/udp
ufw --force enable
ufw status
```

---

## Langkah 3 — Install & Tuning PostgreSQL (Hemat RAM)

```bash
apt install -y postgresql postgresql-contrib
```

Buat user & database:
```bash
sudo -u postgres psql
```
Di dalam prompt `psql`:
```sql
CREATE USER simpun WITH PASSWORD 'GANTI_PASSWORD_KUAT_DISINI';
CREATE DATABASE simpun OWNER simpun;
\q
```

### Optimasi PostgreSQL untuk VPS 1 GB RAM
Cari file konfigurasi:
```bash
PG_CONF="$(sudo -u postgres psql -t -P format=unaligned -c 'SHOW config_file;')"
echo "$PG_CONF"
```
Tambahkan parameter hemat RAM di akhir file tersebut:
```bash
cat <<'EOF' >> "$PG_CONF"

# Tuning Hemat RAM Simpun (VPS 1 GB / 1 vCPU)
shared_buffers = 128MB
effective_cache_size = 384MB
work_mem = 4MB
maintenance_work_mem = 64MB
max_connections = 30
wal_buffers = 4MB
checkpoint_completion_target = 0.9
random_page_cost = 1.1
EOF
systemctl restart postgresql
systemctl enable postgresql
```

---

## Langkah 4 — Install Caddy (Auto-HTTPS / SSL Gratis)

```bash
apt install -y debian-keyring debian-archive-keyring apt-transport-https
curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | gpg --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' | tee /etc/apt/sources.list.d/caddy-stable.list
apt update && apt install -y caddy
```

---

## Langkah 5 — Upload Source & Build Binary Go

Buat direktori aplikasi dan salin folder `server/`:
```bash
mkdir -p /opt/simpun/uploads /opt/simpun/backups
cd /tmp
git clone https://github.com/ahmadriduan03/Simpun-Laundry.git
cp -r Simpun-Laundry/server/* /opt/simpun/
rm -rf Simpun-Laundry
```

### Install Go 1.23+ (Hanya Untuk Build)
```bash
wget -q https://go.dev/dl/go1.23.6.linux-amd64.tar.gz
rm -rf /usr/local/go && tar -C /usr/local -xzf go1.23.6.linux-amd64.tar.gz
export PATH=$PATH:/usr/local/go/bin
go version
```

Build binary statis yang ringan (~10 MB):
```bash
cd /opt/simpun
CGO_ENABLED=0 go build -ldflags="-s -w" -o /opt/simpun/simpun-api ./cmd/server
chmod +x /opt/simpun/simpun-api
```

### Impor Skema Database (Milik User `simpun`)
```bash
{ echo "SET ROLE simpun;"; cat /opt/simpun/sql/001_init.sql; } | sudo -u postgres psql -v ON_ERROR_STOP=1 -d simpun
```
> Memakai `SET ROLE simpun;` memastikan seluruh tabel & *sequence* dimiliki user `simpun` (mencegah error `permission denied` di PostgreSQL 15/16/17 saat Go API berjalan).

### Buat Akun `super_admin` Pertama (Aman, Tanpa Hardcode Password)
`001_init.sql` sengaja tidak menanam password admin default. Jalankan perintah ini di VPS (memakai `python3` bawaan Ubuntu, format hash PBKDF2 sama persis dengan `auth.HashPassword` di Go):
```bash
ADMIN_EMAIL="admin@simpun.biz.id"
read -rsp "Password Super Admin: " ADMIN_PASS; echo
HASH=$(python3 -c "
import hashlib, os, sys
pw = sys.argv[1].encode()
salt = os.urandom(16)
dk = hashlib.pbkdf2_hmac('sha256', pw, salt, 20000, dklen=32)
print(f'pbkdf2\$20000\${salt.hex()}\${dk.hex()}')
" "$ADMIN_PASS")
unset ADMIN_PASS

sudo -u postgres psql -v ON_ERROR_STOP=1 -d simpun <<SQL
SET ROLE simpun;
INSERT INTO tenants (name, owner_name, owner_email, plan, max_outlets, subscription_status)
VALUES ('Simpun Platform', 'Super Admin', '$ADMIN_EMAIL', 'pro', 999, 'active')
ON CONFLICT DO NOTHING;

INSERT INTO owner_users (tenant_id, email, name, password_hash, role, is_active)
SELECT id, '$ADMIN_EMAIL', 'Super Admin', '$HASH', 'super_admin', TRUE
FROM tenants WHERE owner_email = '$ADMIN_EMAIL' LIMIT 1
ON CONFLICT (email) DO NOTHING;
SQL
```
*(Ganti `ADMIN_EMAIL` sesuai email admin Anda, lalu login di `https://admin.simpun.biz.id/login.html`.)*

---

## Langkah 6 — Konfigurasi `.env` & Verifikasi Domain

Salin template environment:
```bash
cp /opt/simpun/.env.example /opt/simpun/.env
chmod 600 /opt/simpun/.env
nano /opt/simpun/.env
```

### 1. Wajib Diisi via Terminal (`/opt/simpun/.env`)
Variabel inti ini **tidak bisa diatur dari Panel Super Admin** dan wajib ada agar backend Go bisa berjalan:
- `APP_DOMAIN=simpun.biz.id` *(tanpa `https://` dan tanpa `/` di akhir)*
- `DATABASE_URL=postgres://simpun:PASSWORD_DB@127.0.0.1:5432/simpun?sslmode=disable`
- `JWT_SECRET=` *(wajib minimal 32 karakter acak; buat via perintah `openssl rand -hex 32`)*

### 2. Opsional di Terminal (Sudah Punya Default Aman)
Hanya perlu diubah di `/opt/simpun/.env` bila Anda memakai port/path berbeda *(tidak ada di Panel Super Admin)*:
- `BIND_ADDR=127.0.0.1` *(default — hanya menerima koneksi lokal dari Caddy)*
- `PORT=8080` *(default — sesuaikan `Caddyfile` jika diubah)*
- `UPLOAD_DIR=/opt/simpun/uploads` *(default — sesuaikan `simpun-api.service` & `Caddyfile` jika diubah)*

### 3. Bisa Diatur di Panel Super Admin *(Tidak Wajib di `.env`)*
Variabel berikut cukup dikosongkan di `/opt/simpun/.env` lalu diisi/diubah kapan saja lewat `https://admin.simpun.biz.id`. Nilai yang disimpan di Panel Super Admin otomatis tersimpan di tabel `platform_settings` PostgreSQL dan **memprioritaskan nilai panel dibanding `.env`**:

| Variabel `.env` | Menu Panel Super Admin | Fungsi |
|---|---|---|
| `DOIT_BASE_URL` | **Payment Gateway** | URL dasar API `doit.id` (default `https://pay.doit.id`) |
| `DOIT_API_KEY` | **Payment Gateway** | API Key `doit.id` untuk pembayaran otomatis |
| `DOIT_WEBHOOK_SECRET` | **Payment Gateway** | Secret verifikasi webhook `PayBridge-Signature` |
| `BREVO_BASE_URL` | **Email Notifikasi** | URL dasar Brevo API (default `https://api.brevo.com/v3`) |
| `BREVO_API_KEY` | **Email Notifikasi** | API Key Brevo untuk email aktivasi Free, invoice Pro & reset password |
| `BREVO_SENDER_EMAIL` | **Email Notifikasi** | Alamat email pengirim terverifikasi di Brevo |
| `BREVO_SENDER_NAME` | **Email Notifikasi** | Nama pengirim email (default `Simpun`) |
| `APK_DOWNLOAD_URL` | **Email Notifikasi** / **Update Aplikasi** | Link eksternal download APK (Google Drive / Play Store / GitHub Release) |

> **Catatan:** Data rilis tambahan (`latest_version`, `build_number`, `changelog`, `force_update`, `web_version`, `web_changelog`) juga dikelola sepenuhnya lewat menu **Update Aplikasi** di Panel Super Admin (tidak menggunakan `.env`).

*(Opsional: jika suatu saat ingin mengganti domain utama selain `simpun.biz.id`, jalankan `/opt/simpun/deploy/set-domain.sh domainbaru.id`.)*

---

## Langkah 7 — Jalankan Backend Go (`systemd`) & Caddy

Buat user sistem non-root `simpun` agar backend Go tidak berjalan sebagai `root`, lalu pasang service:
```bash
id -u simpun >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin simpun
mkdir -p /opt/simpun/uploads/private /opt/simpun/backups
chown -R simpun:simpun /opt/simpun
chmod 600 /opt/simpun/.env
chmod 700 /opt/simpun/uploads/private
cp /opt/simpun/deploy/simpun-api.service /etc/systemd/system/simpun-api.service
systemctl daemon-reload
systemctl enable --now simpun-api
systemctl status simpun-api
```

Pasang `Caddyfile` dan restart Caddy (otomatis menerbitkan SSL Let's Encrypt untuk `simpun.biz.id` + 4 subdomain):
```bash
cp /opt/simpun/deploy/Caddyfile /etc/caddy/Caddyfile
caddy validate --config /etc/caddy/Caddyfile
systemctl reload caddy
systemctl enable caddy
```
> `Caddyfile` sudah menyertakan header keamanan (`nosniff`, `SAMEORIGIN`, `Referrer-Policy`), `Cache-Control: no-cache` untuk file `.html`, blokir akses publik `/uploads/private/*` (bukti bayar hanya dapat diakses Super Admin terautentikasi via `/api/v1/admin/uploads/*`), serta routing `/uploads/*` (logo usaha), `/api/v1/tracking/*`, `/api/v1/public/*`, `/api/v1/pickup-requests`, `/api/v1/owner/*`, `/api/v1/admin/*`, dan `/api/v1/app/version`.

---

## Langkah 8 — Aktifkan Backup Harian `pg_dump` (Cron) & Off-Site Backup

```bash
chmod +x /opt/simpun/deploy/backup-db.sh
# Uji coba manual 1 kali:
/opt/simpun/deploy/backup-db.sh
ls -lh /opt/simpun/backups/
```

Pasang jadwal otomatis setiap jam **02:00 pagi**:
```bash
(crontab -l 2>/dev/null; echo "0 2 * * * /opt/simpun/deploy/backup-db.sh >> /var/log/simpun-backup.log 2>&1") | crontab -
crontab -l
```

### Salinan Luar Server (Sangat Disarankan) — Cara Termudah dengan `rclone`
File `.sql.gz` menampung seluruh database SaaS. Agar tetap aman jika VPS bermasalah/hilang, salin otomatis ke penyimpanan luar server (paling mudah: **Google Drive** gratis 15 GB, atau **Cloudflare R2** / **Backblaze B2**):

1. **Install `rclone` di VPS:**
   ```bash
   curl https://rclone.org/install.sh | bash
   rclone version
   ```
2. **Hubungkan ke Google Drive:**
   ```bash
   rclone config
   ```
   - Ketik `n` (New remote) → beri nama: **`gdrive`**
   - Pilih **`drive`** (Google Drive) → tekan Enter sampai pilihan *Use auto config?*
   - Karena VPS tidak punya browser, pilih **`n`**, lalu ikuti perintah yang muncul di layar (salin perintah `rclone authorize "drive" ...` ke CMD/Terminal laptop, login Google, lalu tempelkan token hasilnya kembali ke VPS).
   - *(Untuk Cloudflare R2 / Backblaze B2, pilih `s3` / `b2` lalu masukkan Access Key & Secret Key dari dashboard-nya.)*
3. **Tes kirim 1 file backup:**
   ```bash
   rclone copy /opt/simpun/backups/ gdrive:simpun-backups/
   rclone ls gdrive:simpun-backups/
   ```
4. **Aktifkan otomatis tiap jam 02:00:**
   Buka `/opt/simpun/deploy/backup-db.sh` (`nano /opt/simpun/deploy/backup-db.sh`), lalu hapus tanda `#` pada baris paling bawah dan sesuaikan nama remote:
   ```bash
   rclone copy "$OUT_FILE" gdrive:simpun-backups/
   ```

- **Cloud Restore di aplikasi mobile** tetap menarik data langsung dari PostgreSQL aktif melalui `GET /api/v1/sync/restore` dan **selalu terfilter ketat per `tenant_id` & `outlet_id`** milik pemilik `Store Key`.

### Cara Restore Backup Server (Saat Pindah VPS / Pemulihan Bencana)
```bash
{ echo "SET ROLE simpun;"; gunzip -c /opt/simpun/backups/simpun-YYYYMMDD-HHMMSS.sql.gz; } | sudo -u postgres psql -v ON_ERROR_STOP=1 -d simpun
```

---

## Langkah 9 — Verifikasi Live & Alur Operasional Terbaru

Jalankan pengecekan endpoint:
```bash
curl -fsS https://api.simpun.biz.id/health
curl -fsS https://simpun.biz.id/robots.txt
curl -fsS https://simpun.biz.id/sitemap.xml
```

Buka di browser:
- `https://simpun.biz.id` → Landing page marketing + SSL gembok hijau
- `https://track.simpun.biz.id` → Halaman Tracking Publik
- `https://track.simpun.biz.id/jemput/?tenant=<ID>&outlet=<ID>` → Form Request Jemput (otomatis memuat daftar layanan & harga serta hitung ongkir `free`/`flat`/`distance`)
- `https://cabang.simpun.biz.id/login.html` → Login / Daftar / Lupa Password Owner
- `https://admin.simpun.biz.id/login.html` → Login Super Admin Platform
- Atur Webhook URL di dashboard **`doit.id`**: `https://api.simpun.biz.id/api/v1/webhooks/doit`

### Ringkasan Alur Aktivasi & Aplikasi Mobile
1. **Pendaftaran Mandiri (Free / Pro) di `cabang.simpun.biz.id/login.html`:**
   - Login **Dashboard Owner** memakai **email & password yang dibuat sendiri saat mendaftar**.
   - **Free:** email sambutan otomatis dikirim saat daftar (berisi `Store Key` 8 karakter & link APK — tanpa password default HP).
   - **Pro:** email aktivasi + invoice dikirim **setelah pembayaran terverifikasi `paid`** (berisi URL Form Jemput cabang & arahan mengambil `Store Key` di Dashboard Owner → Kelola Cabang).
   - **Bypass Daftar oleh Super Admin:** tidak mengirim email; menghasilkan file `.txt` yang bisa diunduh + upload bukti bayar / tandai lunas.
2. **Aktivasi di Aplikasi HP (Offline-First, Tanpa Password Default):**
   - Saat pertama kali dibuka, layar **Onboarding 2 Langkah** muncul otomatis:
     1. Masukkan **Store Key 8 karakter** cabang (utama maupun cabang tambahan) — atau lewati untuk mode offline murni. Progress bar mengambil Nama Usaha, Cabang, Nama Owner, No. HP, dan status paket (**`PRO`** / **`FREE`**), plus `syncNow()` awal bila **`PRO`**.
     2. **Buat sendiri Username & Password Owner** untuk HP tersebut (langsung masuk ke Dashboard tanpa login ulang).
   - Paket **Pro** melekat pada akun usaha (`tenant_id`), sehingga HP Cabang Utama maupun Cabang 2–5 otomatis berstatus **`PRO`**.
   - Setelah masuk `MainScreen`, sinkronisasi 2 arah berjalan **otomatis diam-diam** saat aplikasi dibuka & kembali dari background.
   - Menu **Koneksi Cabang (Cloud)** di Pengaturan hanya berisi **Store Key**, **Pulihkan dari Cloud** (Pro — memulihkan layanan, voucher, pelanggan & saldo deposit, order, item, & stok), dan **Cek Pembaruan Aplikasi**.

---

## Langkah 10 — Update Web, Backend Go, & APK

### Update Otomatis via Tombol GitHub Actions (Manual SSH)
File workflow `.github/workflows/deploy-vps.yml` sudah tersedia dan **tidak berjalan otomatis saat `git push`** (harus diklik manual di tab **Actions** → **Deploy VPS (Manual SSH)** → **Run workflow**, sama seperti build APK).

Siapkan SSH key 1 kali di terminal VPS:
```bash
ssh-keygen -t ed25519 -C "github-actions-simpun" -f ~/.ssh/simpun_gh_deploy -N ""
cat ~/.ssh/simpun_gh_deploy.pub >> ~/.ssh/authorized_keys
chmod 600 ~/.ssh/authorized_keys
cat ~/.ssh/simpun_gh_deploy   # salin seluruh isi private key ke secret VPS_SSH_KEY
```
Lalu tambahkan secret di GitHub → **Settings → Secrets and variables → Actions**:
- `VPS_HOST`: IP publik VPS Anda
- `VPS_USER`: user SSH (mis. `root`)
- `VPS_SSH_KEY`: isi private key `~/.ssh/simpun_gh_deploy`
- `VPS_PORT`: *(opsional)* port SSH, default `22`

### Update Web / Backend Go (Manual di Terminal VPS)
Gunakan skrip otomatis jika sudah tersedia:
```bash
chmod +x /opt/simpun/deploy/update-web.sh
/opt/simpun/deploy/update-web.sh
```
Atau update manual web + binary Go:
```bash
cd /tmp && git clone https://github.com/ahmadriduan03/Simpun-Laundry.git
cp -r Simpun-Laundry/server/cmd Simpun-Laundry/server/internal Simpun-Laundry/server/public /opt/simpun/
rm -rf Simpun-Laundry
cd /opt/simpun
CGO_ENABLED=0 go build -ldflags="-s -w" -o /opt/simpun/simpun-api ./cmd/server
systemctl restart simpun-api
```
> Setelah update web, isi **`web_version`** & **`web_changelog`** di Panel Super Admin → menu **Update Aplikasi** agar banner notifikasi update tampil di Dashboard Owner. Untuk update aplikasi mobile, perbarui **`latest_version`**, **`download_url`**, & **`changelog`** di menu yang sama.

### Cek Penggunaan RAM & Log
```bash
free -h
journalctl -u simpun-api -n 50 --no-pager
journalctl -u caddy -n 30 --no-pager
```
