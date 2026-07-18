#!/bin/bash
# Format an SD card for the UnoQ map tiles.
#
# DESTRUCTIVE: this WIPES the target device. Read the SDCARD_DEV
# variable below and confirm it is the SD card, not the eMMC or an
# NVMe. Run `lsblk` first if you're unsure.
#
# Result: single GPT partition, ext4 filesystem, label UNOQ_TILES,
# mounted at /mnt/unoq-sd with a tiles/ subdir owned by the current
# user. Ready to receive map.mbtiles.

set -euo pipefail

SDCARD_DEV="${SDCARD_DEV:-/dev/mmcblk0}"
LABEL="${LABEL:-UNOQ_TILES}"
MOUNT="${MOUNT:-/mnt/unoq-sd}"

echo "== Target device =="
lsblk "$SDCARD_DEV" -o NAME,SIZE,FSTYPE,MOUNTPOINT,LABEL,MODEL
echo
read -p "Wipe ${SDCARD_DEV} and format as ext4? [y/N] " ans
if [ "${ans}" != "y" ] && [ "${ans}" != "Y" ]; then
    echo "Aborted."
    exit 1
fi

# Unmount anything mounted from the device (safety belt).
for m in $(mount | awk -v d="$SDCARD_DEV" '$1 ~ d {print $3}'); do
    echo "Unmounting $m"
    sudo umount "$m" || true
done

echo
echo "== Partitioning as GPT single partition =="
sudo parted -s "$SDCARD_DEV" mklabel gpt
sudo parted -s "$SDCARD_DEV" mkpart primary ext4 0% 100%
sudo partprobe "$SDCARD_DEV" || true
sleep 2

# Partition device path — mmcblk0 -> mmcblk0p1, sda -> sda1, etc.
if [[ "$SDCARD_DEV" =~ mmcblk|nvme ]]; then
    PART="${SDCARD_DEV}p1"
else
    PART="${SDCARD_DEV}1"
fi

echo
echo "== Formatting $PART as ext4 (label=$LABEL) =="
sudo mkfs.ext4 -F -L "$LABEL" -m 0 "$PART"

echo
echo "== Mounting at $MOUNT =="
sudo mkdir -p "$MOUNT"
sudo mount "$PART" "$MOUNT"
sudo chown "$USER":"$USER" "$MOUNT"
mkdir -p "$MOUNT/tiles"

echo
echo "== Done =="
df -h "$MOUNT"
ls -la "$MOUNT"
echo
echo "Set MBTILES_PATH=${MOUNT}/tiles/map.mbtiles in your environment."
