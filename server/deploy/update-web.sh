#!/usr/bin/env bash
set -euo pipefail

# Skrip Update Cepat Web Simpun di VPS (tanpa upload ZIP, aman & zero-downtime)
# Pemakaian:
#   /opt/simpun/deploy/update-web.sh            # Update file HTML/CSS/JS statis saja
#   /opt/simpun/deploy/update-web.sh --with-api # Sekaligus rebuild & restart backend Go

REPO_URL="${REPO_URL:-https://github.com/ahmadriduan03/Simpun-Laundry.git}"
APP_DIR="${APP_DIR:-/opt/simpun}"
WITH_API="${1:-}"
TMP_DIR="$(mktemp -d)"

trap 'rm -rf "$TMP_DIR"' EXIT

echo "[1/4] Mengambil versi terbaru dari GitHub..."
git clone --depth 1 "$REPO_URL" "$TMP_DIR/repo"

echo "[2/4] Menyalin file web statis ke $APP_DIR/public ..."
cp -r "$TMP_DIR/repo/server/public/"* "$APP_DIR/public/"

if [ "$WITH_API" = "--with-api" ]; then
  cp -r "$TMP_DIR/repo/server/sql" "$TMP_DIR/repo/server/deploy" "$APP_DIR/"
  chmod +x "$APP_DIR/deploy/"*.sh
fi

if [ -f "$APP_DIR/.env" ]; then
  ACTIVE_DOMAIN="$(grep -E '^APP_DOMAIN=' "$APP_DIR/.env" | head -n1 | cut -d'=' -f2- | tr -d '"' | tr -d "'" | xargs)"
  if [ -n "$ACTIVE_DOMAIN" ] && [ -x "$APP_DIR/deploy/set-domain.sh" ]; then
    echo "[3/4] Menyesuaikan domain aktif ($ACTIVE_DOMAIN)..."
    "$APP_DIR/deploy/set-domain.sh" "$ACTIVE_DOMAIN" >/dev/null
  fi
fi

if [ "$WITH_API" = "--with-api" ]; then
  echo "[4/4] Rebuild & restart backend Go (simpun-api)..."
  export PATH="$PATH:/usr/local/go/bin"
  cp -r "$TMP_DIR/repo/server/cmd" "$TMP_DIR/repo/server/internal" "$APP_DIR/"
  cp "$TMP_DIR/repo/server/go.mod" "$TMP_DIR/repo/server/go.sum" "$APP_DIR/"
  cd "$APP_DIR"
  CGO_ENABLED=0 go build -ldflags="-s -w" -o "$APP_DIR/simpun-api" ./cmd/server
  if id -u simpun >/dev/null 2>&1; then
    mkdir -p "$APP_DIR/uploads/private"
    chown -R simpun:simpun "$APP_DIR/uploads" "$APP_DIR/simpun-api"
  fi
  systemctl restart simpun-api
  echo "Selesai! Web + API Go sudah diperbarui."
else
  echo "[4/4] Selesai! Web statis sudah live tanpa restart APK/API."
fi
