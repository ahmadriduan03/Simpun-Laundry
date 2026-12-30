#!/usr/bin/env bash
set -euo pipefail

# Backup harian PostgreSQL Simpun (terkompresi gzip + retensi otomatis)
# Jalankan via cron, contoh:
#   0 2 * * * /opt/simpun/deploy/backup-db.sh >> /var/log/simpun-backup.log 2>&1

ENV_FILE="${ENV_FILE:-/opt/simpun/.env}"
BACKUP_DIR="${BACKUP_DIR:-/opt/simpun/backups}"
RETENTION_DAYS="${RETENTION_DAYS:-7}"

if [ -f "$ENV_FILE" ]; then
  # Muat DATABASE_URL tanpa mengeksekusi karakter berbahaya di baris komentar
  DB_URL="$(grep -E '^DATABASE_URL=' "$ENV_FILE" | head -n1 | cut -d'=' -f2- | tr -d '"' | tr -d "'")"
else
  DB_URL="${DATABASE_URL:-}"
fi

if [ -z "$DB_URL" ]; then
  echo "[$(date -Is)] ERROR: DATABASE_URL tidak ditemukan di $ENV_FILE" >&2
  exit 1
fi

mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"

TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
OUT_FILE="$BACKUP_DIR/simpun-${TIMESTAMP}.sql.gz"
TMP_FILE="${OUT_FILE}.tmp"

echo "[$(date -Is)] Mulai backup PostgreSQL -> $OUT_FILE"
pg_dump --no-owner --no-acl "$DB_URL" | gzip -9 > "$TMP_FILE"
mv "$TMP_FILE" "$OUT_FILE"
chmod 600 "$OUT_FILE"

FILE_SIZE="$(du -h "$OUT_FILE" | awk '{print $1}')"
echo "[$(date -Is)] Selesai backup ($FILE_SIZE)"

# Hapus backup lama melebihi masa retensi
DELETED="$(find "$BACKUP_DIR" -type f -name 'simpun-*.sql.gz' -mtime +"$RETENTION_DAYS" -print -delete | wc -l)"
echo "[$(date -Is)] Cleanup selesai: ${DELETED} file lama dihapus (retensi ${RETENTION_DAYS} hari)"

# Opsional (sangat disarankan untuk produksi):
# Salin ke storage luar VPS (mis. rclone ke Backblaze B2 / Cloudflare R2 / Google Drive):
# rclone copy "$OUT_FILE" gdrive:simpun-backups/
# Opsional: hapus juga backup di luar VPS yang lebih dari 7 hari:
# rclone delete --min-age 7d gdrive:simpun-backups/
