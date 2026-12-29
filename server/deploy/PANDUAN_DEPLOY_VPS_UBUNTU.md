# Panduan Deploy Simpun Laundry di VPS Ubuntu (1 vCPU / 1 GB RAM)

Panduan lengkap dari nol sampai **live production** tanpa Docker, untuk arsitektur **1 domain utama + 4 subdomain** menggunakan **Go + PostgreSQL + Caddy + `systemd`**.

| Domain / Subdomain | Fungsi |
|---|---|
| `domainmu.id` & `www.domainmu.id` | Halaman Marketing (Landing Page) + `/robots.txt` & `/sitemap.xml` dinamis |
| `track.domainmu.id` | Halaman Tracking Publik (link WA pelanggan) |
| `cabang.domainmu.id` | Dashboard Owner & Branch Manager |
| `admin.domainmu.id` | Panel Super Admin Platform |
| `api.domainmu.id` | Backend API Go (HP kasir sync + webhook `doit.id`) |

**Estimasi penggunaan RAM:** ~100–160 MB (Go ~15–25 MB, PostgreSQL tuned ~70–100 MB, Caddy ~20–30 MB).

---

## Langkah 1 — Setting DNS (Wajib Sebelum SSL Caddy)

Di panel DNS domainmu (Cloudflare / Niagahoster / DomaiNesia / dll.), arahkan semua record berikut ke **IP Publik VPS** kamu (`IP_VPS`):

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

Set zona waktu ke WIB (atau WITA/WIT sesuai kebutuhan):
```bash
timedatectl set-timezone Asia/Jakarta
# Untuk WITA (Kalimantan Selatan/Timur): Asia/Makassar
```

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
Tambahkan/sesuaikan parameter hemat RAM di akhir file tersebut:
```bash
cat <<'EOF' >> "$PG_CONF"

# Tuning Hemat RAM Simpun Laundry (VPS 1 GB / 1 vCPU)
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

Buat direktori aplikasi dan salin folder `server/` (bisa lewat `git clone` atau `scp`):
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

Build binary statis yang super ringan (~10 MB):
```bash
cd /opt/simpun
CGO_ENABLED=0 go build -ldflags="-s -w" -o /opt/simpun/simpun-api ./cmd/server
chmod +x /opt/simpun/simpun-api
```

### Impor Skema Database
```bash
sudo -u postgres psql -d simpun -f /opt/simpun/sql/001_init.sql
```
*(Opsional: buat akun `super_admin` pertama nanti lewat script/query `owner_users` dengan `role = 'super_admin'`.)*

---

## Langkah 6 — Konfigurasi `.env` & Ganti Domain (1 Perintah)

Salin template environment:
```bash
cp /opt/simpun/.env.example /opt/simpun/.env
chmod 600 /opt/simpun/.env
nano /opt/simpun/.env
```
Isi nilai produksi:
- `APP_DOMAIN=domainmu.id` *(tanpa `https://`)*
- `DATABASE_URL=postgres://simpun:PASSWORD_DB@127.0.0.1:5432/simpun?sslmode=disable`
- `JWT_SECRET=` *(buat acak: `openssl rand -hex 32`)*
- `DOIT_API_KEY`, `DOIT_WEBHOOK_SECRET` *(dari dashboard `doit.id`)*
- `BREVO_API_KEY`, `BREVO_SENDER_EMAIL`, `BREVO_SENDER_NAME` *(dari dashboard Brevo)*
- `APK_DOWNLOAD_URL=` *(link Google Drive atau Google Play Store)*

Jalankan skrip **1 perintah** untuk mengganti domain di `Caddyfile`, HTML statis, dan `.env`:
```bash
chmod +x /opt/simpun/deploy/set-domain.sh
/opt/simpun/deploy/set-domain.sh domainmu.id
```

---

## Langkah 7 — Jalankan Backend Go (`systemd`) & Caddy

Pasang service Go:
```bash
cp /opt/simpun/deploy/simpun-api.service /etc/systemd/system/simpun-api.service
systemctl daemon-reload
systemctl enable --now simpun-api
systemctl status simpun-api
```

Pasang `Caddyfile` dan restart Caddy (otomatis menerbitkan SSL Let's Encrypt untuk 1 domain utama + 4 subdomain):
```bash
cp /opt/simpun/deploy/Caddyfile /etc/caddy/Caddyfile
caddy validate --config /etc/caddy/Caddyfile
systemctl reload caddy
systemctl enable caddy
```

---

## Langkah 8 — Aktifkan Backup Harian `pg_dump` (Cron)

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

### Cara Restore Backup Jika Diperlukan
```bash
gunzip -c /opt/simpun/backups/simpun-YYYYMMDD-HHMMSS.sql.gz | sudo -u postgres psql -d simpun
```

---

## Langkah 9 — Verifikasi Live & Checklist Akhir

Jalankan pengecekan berikut:
```bash
curl -fsS https://api.domainmu.id/health
curl -fsS https://domainmu.id/robots.txt
curl -fsS https://domainmu.id/sitemap.xml
```
Lalu buka di browser:
- `https://domainmu.id` → Landing page marketing + SSL gembok hijau
- `https://track.domainmu.id` → Halaman Tracking Publik
- `https://cabang.domainmu.id` → Dashboard Owner
- `https://admin.domainmu.id` → Panel Super Admin
- Atur Webhook URL di dashboard **`doit.id`**: `https://api.domainmu.id/api/v1/webhooks/doit`

### Cek Penggunaan RAM & Log
```bash
free -h
journalctl -u simpun-api -n 50 --no-pager
journalctl -u caddy -n 30 --no-pager
```

### Tips Update Aplikasi Berikutnya
```bash
cd /tmp && git clone https://github.com/ahmadriduan03/Simpun-Laundry.git
cp -r Simpun-Laundry/server/cmd Simpun-Laundry/server/internal Simpun-Laundry/server/public /opt/simpun/
rm -rf Simpun-Laundry
cd /opt/simpun
CGO_ENABLED=0 go build -ldflags="-s -w" -o /opt/simpun/simpun-api ./cmd/server
systemctl restart simpun-api
```
*(Jalankan `set-domain.sh domainmu.id` lagi jika file HTML statis di `public/landing/` ikut diperbarui.)*
