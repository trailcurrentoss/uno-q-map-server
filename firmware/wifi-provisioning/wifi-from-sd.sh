#!/bin/bash
# UnoQ Wi-Fi provisioning worker.
#
# Runs on the Uno Q at boot (triggered by a systemd .path unit that
# watches for wifi.conf on the SD card). Parses the credentials, hands
# them to NetworkManager via nmcli, brings the connection up, then
# securely shreds the plaintext file so the PSK isn't left sitting on
# the SD card.
#
# Idempotent: if the same SSID is already configured, refreshes the
# PSK and reconnects rather than duplicating the connection profile.

set -euo pipefail

LOG_TAG="unoq-wifi"
log() { logger -t "$LOG_TAG" "$*"; echo "[$LOG_TAG] $*"; }

SD_MOUNT="${SD_MOUNT:-/mnt/unoq-sd}"
WIFI_CONF="${SD_MOUNT}/wifi.conf"

# Ensure the SD is mounted with wifi.conf visible. The .path unit
# already gated on the file appearing, so this loop is a belt-and-
# suspenders wait in case the mount races the unit.
for _ in $(seq 1 30); do
    [ -f "$WIFI_CONF" ] && break
    sleep 1
done

if [ ! -f "$WIFI_CONF" ]; then
    log "no wifi.conf found at $WIFI_CONF, nothing to do"
    exit 0
fi

# ---------------------------------------------------------------------------
# Parse config. Deliberately not `source`-ing the file so a hostile SD
# card can't inject shell commands. Only the four expected keys.
# ---------------------------------------------------------------------------
SSID=""; PSK=""; COUNTRY=""; HIDDEN=""
while IFS='=' read -r key val; do
    [ -z "$key" ] && continue
    case "$key" in \#*) continue ;; esac
    val="${val%$'\r'}"          # strip Windows line endings if any
    case "$key" in
        SSID)    SSID="$val" ;;
        PSK)     PSK="$val" ;;
        COUNTRY) COUNTRY="$val" ;;
        HIDDEN)  HIDDEN="$val" ;;
    esac
done < "$WIFI_CONF"

if [ -z "$SSID" ]; then
    log "wifi.conf has no SSID; leaving the file in place so the user can fix it"
    exit 0
fi

log "provisioning SSID='$SSID' (country=${COUNTRY:-unset}, hidden=${HIDDEN:-false})"

# ---------------------------------------------------------------------------
# Regulatory domain (optional). Only applied if we actually got a value.
# ---------------------------------------------------------------------------
if [ -n "$COUNTRY" ] && command -v iw >/dev/null 2>&1; then
    iw reg set "$COUNTRY" || log "iw reg set '$COUNTRY' failed (non-fatal)"
fi

# ---------------------------------------------------------------------------
# nmcli connection: add-or-modify.
# ---------------------------------------------------------------------------
if nmcli -t -f NAME connection show | grep -Fxq "$SSID"; then
    log "connection '$SSID' already exists, updating PSK"
    nmcli connection modify "$SSID" wifi-sec.key-mgmt wpa-psk
    nmcli connection modify "$SSID" wifi-sec.psk "$PSK"
else
    log "creating new connection profile '$SSID'"
    nmcli connection add type wifi con-name "$SSID" ifname wlan0 ssid "$SSID"
    nmcli connection modify "$SSID" wifi-sec.key-mgmt wpa-psk
    nmcli connection modify "$SSID" wifi-sec.psk "$PSK"
fi

if [ "${HIDDEN,,}" = "true" ]; then
    nmcli connection modify "$SSID" 802-11-wireless.hidden yes
fi

# Bring it up.
if nmcli connection up "$SSID"; then
    log "connected to '$SSID'"
else
    log "connection up '$SSID' failed — check credentials, leaving wifi.conf in place"
    exit 1
fi

# ---------------------------------------------------------------------------
# Shred the plaintext so the PSK doesn't sit on the SD card.
# `shred` may not be present on minimal images — fall back to overwrite+rm.
# ---------------------------------------------------------------------------
if command -v shred >/dev/null 2>&1; then
    shred -u "$WIFI_CONF" && log "shredded wifi.conf"
else
    dd if=/dev/urandom of="$WIFI_CONF" bs=1 count=$(stat -c '%s' "$WIFI_CONF") conv=notrunc 2>/dev/null || true
    sync
    rm -f "$WIFI_CONF"
    log "overwrote and removed wifi.conf (shred not available)"
fi

# Leave a small marker so a rerun knows we already provisioned this SSID.
STAMP="/var/lib/unoq-wifi/provisioned"
mkdir -p "$(dirname "$STAMP")"
printf 'ssid=%s\nprovisioned_at=%s\n' "$SSID" "$(date -Iseconds)" > "$STAMP"

exit 0
