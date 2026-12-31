#!/usr/bin/env bash
# Ganti domain aktif di seluruh file HTML statis, Caddyfile, dan .env dalam 1 perintah.
# Contoh pemakaian:
#   ./deploy/set-domain.sh domainasli.id

set -euo pipefail

if [ $# -ne 1 ]; then
  echo "Pemakaian: $0 <domain-baru> (contoh: laundryku.id)"
  exit 1
fi

NEW_DOMAIN="$1"
OLD_DOMAIN="simpun.biz.id"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"

echo "Mengganti domain '$OLD_DOMAIN' -> '$NEW_DOMAIN' di $ROOT_DIR ..."

# Update Caddyfile
sed -i "s/${OLD_DOMAIN}/${NEW_DOMAIN}/g" "$ROOT_DIR/deploy/Caddyfile"

# Update semua HTML statis & SEO fallback di seluruh public/ (landing, owner, admin, track)
find "$ROOT_DIR/public" -type f \( -name "*.html" -o -name "robots.txt" -o -name "sitemap.xml" \) \
  -exec sed -i "s/${OLD_DOMAIN}/${NEW_DOMAIN}/g" {} +

# Update APP_DOMAIN di .env jika file .env sudah ada
if [ -f "$ROOT_DIR/.env" ]; then
  sed -i "s/^APP_DOMAIN=.*/APP_DOMAIN=${NEW_DOMAIN}/" "$ROOT_DIR/.env"
fi

echo "Selesai! Jangan lupa restart layanan jika di VPS:"
echo "  sudo systemctl restart simpun-api && sudo systemctl reload caddy"
