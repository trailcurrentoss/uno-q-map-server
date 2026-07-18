#!/usr/bin/env bash
# Enable classic CAN on the Uno Q's Arduino Zephyr core by appending
# the CAN blocks in this directory to the core's variant conf/overlay
# files, then triggering a core rebuild by touching them.
#
# Idempotent: it grep-checks whether the blocks are already present
# and skips them if so.
#
# Usage:
#   ./apply-can-overrides.sh                # auto-detect core dir
#   ./apply-can-overrides.sh /path/to/core  # explicit override
#
# The core dir looks like:
#   ~/.arduino15/packages/arduino/hardware/zephyr/<version>/
# with variants/arduino_uno_q_stm32u585xx/*.conf and *.overlay inside.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONF_PATCH="$SCRIPT_DIR/arduino_uno_q_stm32u585xx.conf.patch"
OVERLAY_PATCH="$SCRIPT_DIR/arduino_uno_q_stm32u585xx.overlay.patch"
MARKER_CONF="CONFIG_CAN_STM32_FDCAN=y"
MARKER_OVERLAY="zephyr,canbus = &fdcan1"

if [[ $# -ge 1 ]]; then
    CORE_DIR="$1"
else
    CORE_DIR="$(ls -1d "$HOME"/.arduino15/packages/arduino/hardware/zephyr/* 2>/dev/null | sort -V | tail -n1 || true)"
fi

if [[ -z "${CORE_DIR:-}" || ! -d "$CORE_DIR" ]]; then
    echo "error: could not locate the Arduino Zephyr core." >&2
    echo "install it with: arduino-cli core install arduino:zephyr" >&2
    echo "or pass the path explicitly: $0 /path/to/core" >&2
    exit 1
fi

VARIANT_DIR="$CORE_DIR/variants/arduino_uno_q_stm32u585xx"
CONF_FILE="$VARIANT_DIR/arduino_uno_q_stm32u585xx.conf"
OVERLAY_FILE="$VARIANT_DIR/arduino_uno_q_stm32u585xx.overlay"

for f in "$CONF_FILE" "$OVERLAY_FILE"; do
    [[ -f "$f" ]] || { echo "error: missing $f" >&2; exit 1; }
done

echo "core dir: $CORE_DIR"

if grep -q "$MARKER_CONF" "$CONF_FILE"; then
    echo "conf: CAN block already present, skipping"
else
    cp -a "$CONF_FILE" "$CONF_FILE.bak.$(date +%Y%m%d%H%M%S)"
    printf '\n# --- CAN classic (added by apply-can-overrides.sh) ---\n' >> "$CONF_FILE"
    cat "$CONF_PATCH" >> "$CONF_FILE"
    echo "conf: appended CAN block"
fi

if grep -q "$MARKER_OVERLAY" "$OVERLAY_FILE"; then
    echo "overlay: CAN block already present, skipping"
else
    cp -a "$OVERLAY_FILE" "$OVERLAY_FILE.bak.$(date +%Y%m%d%H%M%S)"
    printf '\n// --- CAN classic (added by apply-can-overrides.sh) ---\n' >> "$OVERLAY_FILE"
    cat "$OVERLAY_PATCH" >> "$OVERLAY_FILE"
    echo "overlay: appended CAN block"
fi

# Force the core-rebuild step next time arduino-cli compiles.
find "$CORE_DIR" -name '*.o' -delete 2>/dev/null || true
rm -rf "$CORE_DIR/build" 2>/dev/null || true

echo
echo "done. next: rebuild the core and reflash the sketch."
echo "  arduino-cli compile --fqbn arduino:zephyr:unoq_mcu firmware/stm32u585/UnoQCanExample --clean"
