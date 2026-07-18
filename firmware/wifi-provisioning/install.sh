#!/bin/bash
# Install the UnoQ Wi-Fi-from-SD provisioning service.
#
# Run this ONCE on the Uno Q itself (over SSH from the initial App Lab
# or USB-CDC bring-up), before you rely on the SD card carrying your
# Wi-Fi creds.
#
#   scp -r firmware/wifi-provisioning arduino@unoq.local:~/
#   ssh arduino@unoq.local 'bash ~/wifi-provisioning/install.sh'
#
# What it installs:
#   /usr/local/sbin/wifi-from-sd.sh          — worker
#   /etc/systemd/system/unoq-wifi-from-sd.path
#   /etc/systemd/system/unoq-wifi-from-sd.service
#
# It also adds an fstab entry so the SD card mounts at /mnt/unoq-sd by
# its filesystem label (UNOQ_TILES) on every boot.
#
# Idempotent — safe to re-run.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# --- Sanity ----------------------------------------------------------------
if ! command -v nmcli >/dev/null 2>&1; then
    echo "ERROR: nmcli not found. This service targets Debian systems with NetworkManager." >&2
    exit 1
fi

echo "== UnoQ Wi-Fi-from-SD installer =="

# --- Files -----------------------------------------------------------------
echo "installing worker script..."
sudo install -m 0755 -o root -g root "${HERE}/wifi-from-sd.sh" /usr/local/sbin/wifi-from-sd.sh

echo "installing systemd units..."
sudo install -m 0644 -o root -g root "${HERE}/unoq-wifi-from-sd.service" /etc/systemd/system/
sudo install -m 0644 -o root -g root "${HERE}/unoq-wifi-from-sd.path"    /etc/systemd/system/

# --- Mount point + fstab ---------------------------------------------------
echo "ensuring /mnt/unoq-sd exists and is in fstab..."
sudo mkdir -p /mnt/unoq-sd
if ! grep -qE '(^|[[:space:]])LABEL=UNOQ_TILES' /etc/fstab; then
    echo "LABEL=UNOQ_TILES /mnt/unoq-sd ext4 defaults,noatime,nofail,x-systemd.device-timeout=15s 0 2" \
      | sudo tee -a /etc/fstab >/dev/null
    echo "  added fstab entry."
else
    echo "  fstab already has UNOQ_TILES entry, leaving it alone."
fi

# Try to mount now so the setup can also read wifi.conf immediately if the
# card is currently attached. Non-fatal on failure (card may not be in).
sudo systemctl daemon-reload
sudo mount /mnt/unoq-sd 2>/dev/null || echo "  (SD card not currently attached; will mount on next reboot / insertion)"

# --- Enable path watcher ---------------------------------------------------
echo "enabling systemd path unit..."
sudo systemctl enable --now unoq-wifi-from-sd.path

echo
echo "== Done =="
echo "  Wi-Fi provisioning will run automatically when wifi.conf appears on"
echo "  the SD card. Watch its output with:"
echo "    journalctl -t unoq-wifi -f"
echo
echo "  To reset Wi-Fi later: put a fresh wifi.conf on the SD card and reboot."
