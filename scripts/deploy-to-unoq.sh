#!/bin/bash
# Deploy the UnoQ map PWA to a real Uno Q over SSH.
#
# Strategy: build all three images locally (fast, on your dev laptop's
# CPU), export them as tarballs, scp them over, load them into the
# Uno Q's Docker daemon, then bring the stack up with docker compose.
#
# Requirements on the Uno Q:
#   - SSH enabled (Arduino's first-boot flow sets this)
#   - Docker installed and its data-root relocated to /home/arduino
#     (run scripts/setup-unoq-docker.sh once, first)
#   - A microSD card mounted somewhere writable, containing map.mbtiles
#
# Requirements on your dev machine:
#   - docker + docker buildx, targeting linux/arm64
#   - ssh key installed on the board (or you'll be asked for the
#     Arduino password a few times)
#
# Usage:
#   UNOQ_HOST=arduino@unoq.local \
#   MBTILES_PATH=/mnt/sdcard/map.mbtiles \
#     ./scripts/deploy-to-unoq.sh
#
# Cross-platform: bash required (shebang), curl/scp/ssh/docker used.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
UNOQ_HOST="${UNOQ_HOST:-arduino@unoq.local}"
UNOQ_APPDIR="${UNOQ_APPDIR:-/home/arduino/unoq-map}"
MBTILES_PATH="${MBTILES_PATH:-/mnt/unoq-sd/tiles/map.mbtiles}"
PLATFORM="${PLATFORM:-linux/arm64}"

IMAGES=(
    "unoq-map-frontend"
    "unoq-map-backend"
    "unoq-map-tileserver"
)

echo "== UnoQ deploy =="
echo "  target       : ${UNOQ_HOST}"
echo "  app dir      : ${UNOQ_APPDIR}"
echo "  mbtiles path : ${MBTILES_PATH}"
echo "  platform     : ${PLATFORM}"
echo

# 1. Build the three images for the Uno Q's CPU architecture.
echo "[1/4] building images for ${PLATFORM}..."
cd "${REPO_ROOT}"
docker buildx build --platform "${PLATFORM}" \
    -t unoq-map-frontend:latest \
    -f containers/frontend/Dockerfile \
    --load containers/frontend
docker buildx build --platform "${PLATFORM}" \
    -t unoq-map-backend:latest \
    -f containers/backend/Dockerfile \
    --load containers/backend
docker buildx build --platform "${PLATFORM}" \
    -t unoq-map-tileserver:latest \
    -f containers/tileserver/Dockerfile \
    --load containers/tileserver

# 2. Save the images to a single tarball. `docker save` streams gzip
#    well; for the tileserver image (fonts are the bulk) this cuts the
#    transfer significantly.
STAGING="${REPO_ROOT}/.deploy"
mkdir -p "${STAGING}"
TARBALL="${STAGING}/unoq-images.tar.gz"

echo "[2/4] exporting images -> ${TARBALL}..."
docker save "${IMAGES[@]/%/:latest}" | gzip -1 > "${TARBALL}"
ls -lh "${TARBALL}"

# 3. Ship the tarball, the compose file, cert bundle, and an env stub over.
echo "[3/4] shipping to ${UNOQ_HOST}:${UNOQ_APPDIR}..."

# Verify certs are present before shipping.
if [ ! -f "${REPO_ROOT}/data/keys/server.crt" ] || [ ! -f "${REPO_ROOT}/data/keys/server.key" ]; then
    echo "ERROR: TLS certs not found at ${REPO_ROOT}/data/keys/{server.crt,server.key}"
    echo "       Run scripts/generate-certs.sh first."
    exit 1
fi

ssh "${UNOQ_HOST}" "mkdir -p '${UNOQ_APPDIR}/data/keys'"
scp "${TARBALL}"                                     "${UNOQ_HOST}:${UNOQ_APPDIR}/unoq-images.tar.gz"
scp "${REPO_ROOT}/docker-compose.yml"                "${UNOQ_HOST}:${UNOQ_APPDIR}/docker-compose.yml"
scp "${REPO_ROOT}/data/keys/server.crt"              "${UNOQ_HOST}:${UNOQ_APPDIR}/data/keys/server.crt"
scp "${REPO_ROOT}/data/keys/server.key"              "${UNOQ_HOST}:${UNOQ_APPDIR}/data/keys/server.key"

# Write a .env with the MBTILES path baked in.
cat >"${STAGING}/.env" <<EOF
MBTILES_PATH=${MBTILES_PATH}
EOF
scp "${STAGING}/.env" "${UNOQ_HOST}:${UNOQ_APPDIR}/.env"

# 4. Load images and bring the stack up.
echo "[4/4] loading images and starting stack..."
ssh "${UNOQ_HOST}" bash <<REMOTE
set -euo pipefail
cd '${UNOQ_APPDIR}'

echo '  loading images (this takes a bit on eMMC)...'
gunzip -c unoq-images.tar.gz | docker load

if [ ! -f '${MBTILES_PATH}' ]; then
    echo "WARNING: MBTiles not found at ${MBTILES_PATH}."
    echo "         The tileserver will start but blank tiles until you drop"
    echo "         a .mbtiles file into place on the SD card."
fi

echo '  bringing up compose stack...'
docker compose down --remove-orphans || true
docker compose up -d

echo
echo '  status:'
docker compose ps
REMOTE

echo
echo "Done. The map is at:"
echo "  https://\$(echo \"${UNOQ_HOST}\" | cut -d@ -f2)/"
echo
echo "Trust the CA on your device once (data/keys/ca.crt) and Safari will"
echo "let you 'Add to Home Screen' as a full-screen standalone PWA."
