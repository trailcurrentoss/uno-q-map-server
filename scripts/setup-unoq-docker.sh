#!/bin/bash
# One-shot Uno Q setup: relocate Docker's data-root off the tiny root
# partition to /home/arduino, where the eMMC has room.
#
# The default 32 GB Uno Q eMMC layout ships with:
#   /              ~10 GB  (system image + ~3 GB free)
#   /home/arduino  ~18 GB  (mostly empty)
# Docker's default /var/lib/docker lives on /, which fills up almost
# immediately when you pull large images (nginx, tileserver-gl, node).
# Well-known issue on the Arduino UNO Q forum.
#
# Run this ONCE, on the Uno Q itself (over SSH), before the first deploy.
#
#   scp scripts/setup-unoq-docker.sh arduino@unoq.local:~/
#   ssh arduino@unoq.local 'bash ~/setup-unoq-docker.sh'
#
# Idempotent: skips work if data-root is already relocated.

set -euo pipefail

TARGET_ROOT="/home/arduino/docker"
DAEMON_JSON="/etc/docker/daemon.json"

if ! command -v docker >/dev/null 2>&1; then
    echo "docker not found; installing docker.io from apt..."
    sudo apt-get update
    sudo apt-get install -y docker.io
    sudo usermod -aG docker "$(whoami)"
    echo "Log out and back in so the docker group takes effect."
fi

# Already relocated?
if [ -f "${DAEMON_JSON}" ] && grep -q '"data-root"' "${DAEMON_JSON}"; then
    current=$(python3 -c "import json; print(json.load(open('${DAEMON_JSON}')).get('data-root',''))" 2>/dev/null || echo "")
    if [ "${current}" = "${TARGET_ROOT}" ]; then
        echo "Docker data-root already set to ${TARGET_ROOT}. Nothing to do."
        exit 0
    fi
    echo "WARNING: ${DAEMON_JSON} already sets data-root to '${current}'."
    echo "This script won't overwrite it. Edit manually if you want to change it."
    exit 1
fi

echo "== Uno Q Docker relocation =="
echo "  target : ${TARGET_ROOT}"
echo

# Stop the daemon so we can move data safely.
sudo systemctl stop docker || true

# Copy anything already under /var/lib/docker to the new home. On a
# fresh Uno Q there's usually nothing but the empty subdir tree; on a
# board that's been in use, we want to preserve images/volumes.
sudo mkdir -p "${TARGET_ROOT}"
if [ -d /var/lib/docker ] && [ -n "$(sudo ls -A /var/lib/docker 2>/dev/null || true)" ]; then
    echo "Copying existing /var/lib/docker -> ${TARGET_ROOT} (rsync)..."
    sudo rsync -aP /var/lib/docker/ "${TARGET_ROOT}/"
fi

# Write daemon.json (preserve other keys if the file already exists).
sudo mkdir -p /etc/docker
if [ -f "${DAEMON_JSON}" ]; then
    sudo python3 -c "
import json, sys
p = '${DAEMON_JSON}'
d = json.load(open(p))
d['data-root'] = '${TARGET_ROOT}'
json.dump(d, open(p,'w'), indent=2)
"
else
    printf '{\n  "data-root": "%s"\n}\n' "${TARGET_ROOT}" | sudo tee "${DAEMON_JSON}" >/dev/null
fi

sudo systemctl start docker

echo
echo "== Verifying =="
docker info 2>/dev/null | grep -E '^ (Docker Root Dir|Storage Driver):' || true
echo
echo "Docker data now lives at ${TARGET_ROOT}."
echo "Free space on /home:"
df -h /home | tail -n1
