#!/bin/bash
# Install boot-time configuration for the Uno Q.
#
# What lands where:
#   /etc/udev/rules.d/50-unoq-usb-host.rules
#     — Sets the USB-C role switch to "host" the moment the kernel
#       exposes its sysfs entry. Runs before any systemd targets, so
#       hub-attached devices (SD reader, USB SSD, USB-Ethernet, etc.)
#       enumerate in time for local-fs.target's mounts.
#
#   /etc/fstab (LABEL=UNOQ_TILES line)
#     — Ensured to include nofail + x-systemd.device-timeout=30s so a
#       missing card doesn't block boot but a slow-enumerating card is
#       still caught. Does NOT reference the udev rule as a dep — the
#       udev rule fires independently.
#
# Run once on the Uno Q:
#   scp -r firmware/boot-config arduino@unoq.local:~/
#   ssh arduino@unoq.local 'bash ~/boot-config/install.sh'
#
# History note:
#   An earlier version of this installer used a systemd oneshot service
#   with `Before=local-fs.target` + fstab `x-systemd.requires`. That
#   created a boot-time ordering cycle (sysinit → local-fs → service →
#   sysinit) which systemd resolved by dropping the service. Neither
#   the role switch nor the mount happened. Switched to a pure udev
#   rule which has no such ordering trap.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "== UnoQ boot-config installer =="

# --- udev rule ------------------------------------------------------------
echo "installing usb-host role switch udev rule..."
sudo install -m 0644 -o root -g root \
    "${HERE}/50-unoq-usb-host.rules" \
    /etc/udev/rules.d/50-unoq-usb-host.rules

echo "reloading udev + triggering role switch device..."
sudo udevadm control --reload
sudo udevadm trigger --action=change --subsystem-match=usb_role_switch || true
sleep 1
echo "  role after trigger: $(cat /sys/class/usb_role/4e00000.usb-role-switch/role 2>/dev/null || echo '(sysfs missing)')"

# --- MCU reset service ---------------------------------------------------
echo "installing MCU-reset-on-boot service..."
sudo install -m 0644 -o root -g root \
    "${HERE}/unoq-mcu-reset.service" \
    /etc/systemd/system/unoq-mcu-reset.service
sudo systemctl daemon-reload
sudo systemctl enable unoq-mcu-reset.service

# --- Retire the old systemd service if it's installed --------------------
if [ -f /etc/systemd/system/unoq-usb-host.service ]; then
    echo "removing legacy systemd service (replaced by udev rule)..."
    sudo systemctl disable --now unoq-usb-host.service 2>/dev/null || true
    sudo rm -f /etc/systemd/system/unoq-usb-host.service
    sudo rm -f /etc/systemd/system/basic.target.wants/unoq-usb-host.service
    sudo systemctl daemon-reload
fi

# --- fstab ---------------------------------------------------------------
echo "ensuring fstab UNOQ_TILES entry has sane USB-aware timings..."
FSTAB_LINE='LABEL=UNOQ_TILES /mnt/unoq-sd ext4 defaults,noatime,nofail,x-systemd.device-timeout=30s 0 2'
if ! grep -qE '^\s*LABEL=UNOQ_TILES\b' /etc/fstab; then
    echo "$FSTAB_LINE" | sudo tee -a /etc/fstab >/dev/null
    echo "  added fstab entry"
else
    # Rewrite in place so we drop any stale x-systemd.requires from the
    # earlier service-based install.
    sudo sed -i "s|^\s*LABEL=UNOQ_TILES.*|$FSTAB_LINE|" /etc/fstab
    echo "  refreshed fstab entry"
fi
sudo systemctl daemon-reload

# Try mounting now — non-fatal if the SD isn't attached at install time.
sudo mkdir -p /mnt/unoq-sd
sudo mount /mnt/unoq-sd 2>/dev/null || echo "  (SD not attached right now; will mount on next insertion / boot)"

echo
echo "== Done =="
echo "  Reboot to verify. After boot:"
echo "    cat /sys/class/usb_role/4e00000.usb-role-switch/role   # should print 'host'"
echo "    mount | grep unoq-sd                                    # should show sda1 or sdb1 mounted"
