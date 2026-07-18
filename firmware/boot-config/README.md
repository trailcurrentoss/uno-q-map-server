# Uno Q boot-time configuration

Two boot-time reliability items that came out of session experience:

1. **USB role switch** — the Uno Q's single USB-C port is a role-swap
   port. When it's connected to a hub, a PD supply, or a laptop, the
   role can end up as `device` (peripheral to something upstream) or
   `host` (able to enumerate USB devices like SD readers) depending on
   what the counterparty declares during connection. In our demo, we
   need `host` so a hub-attached microSD reader shows up as `/dev/sda1`
   and the MBTiles file becomes visible.

   Symptom of the wrong role: `lsusb` empty, `lsblk` shows only
   `mmcblk0` (internal eMMC), fstab entry for `LABEL=UNOQ_TILES`
   times out because no `sda` block device ever appears.

   Fix: `50-unoq-usb-host.rules` (a udev rule) writes `host` into the
   role sysfs attribute the moment the kernel exposes it. No systemd
   ordering to worry about — udev runs before any target the mount
   would depend on.

   (An earlier version of this dir used a systemd `oneshot` service
   with `Before=local-fs.target` + a fstab `x-systemd.requires` on
   that service. That produced a boot-time ordering cycle that
   systemd resolved by silently dropping the service, and then the
   mount got dropped too because it required the service. Udev
   sidesteps the whole trap.)

2. **fstab USB-aware timings** — a bare `defaults,noatime` mount line
   will fail at boot if the USB SD reader hasn't enumerated yet. We
   need `nofail` (don't block the boot on this mount) and
   `x-systemd.device-timeout=30s` (wait up to 30 s for the device to
   appear). No dependency on the udev rule is needed — udev fires
   before the mount ever gets attempted.

3. **MCU reset after boot** — after an MPU reboot, the STM32U585
   sketch is still resident in flash but its Serial output sometimes
   doesn't reach `arduino-router` (the router's `/dev/ttyHS1` open
   races the sketch's own Serial init on the internal bridge).
   Symptom: `nc 127.0.0.1 7500` returns nothing, the map's HUD stays
   on "GPS stale" even though the module's LED shows a fix.

   Fix: `unoq-mcu-reset.service` runs `arduino-reset` after
   `arduino-router.service` is active. The MCU boots into its sketch
   with the router's serial already open, so the connection
   establishes cleanly.

## Install

```bash
scp -r firmware/boot-config arduino@unoq.local:~/
ssh arduino@unoq.local 'bash ~/boot-config/install.sh'
```

## Verify after a reboot

```bash
ssh arduino@unoq.local 'cat /sys/class/usb_role/4e00000.usb-role-switch/role'   # host
ssh arduino@unoq.local 'lsblk | grep sd; mount | grep unoq-sd; ls /mnt/unoq-sd/tiles/*.mbtiles'
```

If the role is still `device` after boot, the udev rule didn't match. Check
with:

```bash
sudo udevadm test /sys/class/usb_role/4e00000.usb-role-switch 2>&1 | grep -A2 unoq
```
