# Classic CAN on the Uno Q's STM32U585

The Uno Q's STM32U585 has an FDCAN1 peripheral on `PA11` (RX) / `PA12`
(TX), which are the Arduino `D5` and `D4` header pins. The stock
Arduino Zephyr core does **not** enable the CAN driver or route those
pins to the peripheral, so a bare sketch that calls `can_send()` will
fail to link and, if it did link, would silently drive PWM out of the
same pins.

Enabling CAN is a two-part job:

1. **One-time core patch** - append CAN entries to the Uno Q variant's
   `.conf` and `.overlay` in the Arduino Zephyr core, then let
   `arduino-cli` rebuild the core.
2. **Sketch** - use Zephyr's `<zephyr/drivers/can.h>` API directly.
   There is no wrapper Arduino library for this yet.

Only **classic CAN 2.0** is enabled here. `CONFIG_CAN_FD_MODE` stays
off; the FDCAN peripheral runs in its non-FD mode with
`can_frame.flags = 0`. FD mode is documented as not working on this
core as of the source forum thread and is not needed for this project.

## Files

- [UnoQCanExample/UnoQCanExample.ino](UnoQCanExample/UnoQCanExample.ino)
  - a standalone loopback demo. Sends `DE AD BE EF 11 22 33 44` at
  ID `0x123` once per 100 ms and prints incoming frames on the same ID.
- [zephyr-core-overrides/](zephyr-core-overrides/) - the conf and
  overlay fragments plus a one-shot installer script.

## Applying the core overrides

```bash
cd firmware/stm32u585/zephyr-core-overrides
./apply-can-overrides.sh
```

The script:

- auto-detects the latest `~/.arduino15/packages/arduino/hardware/zephyr/*`
  install (pass a path as `$1` to override),
- backs up the existing `.conf` and `.overlay` with a timestamp suffix,
- appends the CAN blocks only if they aren't already present (idempotent),
- deletes stale build objects so the next compile rebuilds the core.

## Building and flashing

```bash
arduino-cli compile --fqbn arduino:zephyr:unoq_mcu \
    firmware/stm32u585/UnoQCanExample --clean

arduino-cli upload --fqbn arduino:zephyr:unoq_mcu \
    --port /dev/ttyACM0 firmware/stm32u585/UnoQCanExample

arduino-cli monitor --port /dev/ttyACM0 -c baudrate=115200
```

Adjust the FQBN if `arduino-cli core search unoq` reports a different
variant name.

## Wiring

The STM32U585's FDCAN pins are single-ended and need an external
transceiver (SN65HVD230, TCAN332, MCP2551 at 5V, etc.):

| Uno Q pin | STM32 pin | Transceiver pin | Notes |
|-----------|-----------|-----------------|-------|
| D4        | PA12      | TXD             | CAN_TX from MCU into transceiver |
| D5        | PA11      | RXD             | CAN_RX from transceiver to MCU |
| 3V3       | -         | VCC             | check transceiver spec - some are 5V-only |
| GND       | -         | GND             | |

Terminate the bus with 120 Ω across CANH/CANL at each physical end,
not in between.

## Verifying

- **`CAN up at 500000 bps, filter=<n>`** on the serial monitor - the
  peripheral came up and accepted the RX filter.
- **`TX failed (-11)`** repeatedly - no CAN ack. The bus needs at
  least one other active, correctly-terminated node before the U585
  will consider a frame successfully transmitted. Attach a second
  device (another Uno Q, a Teensy running FlexCAN_T4, a `can-utils`
  USB adapter) at the same bitrate to close the loop.
- **`RX: ID=0x123 DLC=8 Flags=0x0 Data: ...`** - the peer's frames
  are landing in the msgq. This is the "success" line the forum
  thread verified against a Teensy 4.1.

## Watch-outs

- **Pin conflict with PWM on D5/PA11.** The stock overlay lists
  PA11 as a PWM pin (`TIM1_CH4`). Zephyr does not enforce exclusive
  muxing yet ([ArduinoCore-zephyr PR #269](https://github.com/arduino/ArduinoCore-zephyr/pull/269)),
  so both declarations coexist. Do not call `analogWrite(5, ...)` in
  a sketch that also uses CAN, or the pin will be pulled off the
  FDCAN mux.
- **Core rebuild is mandatory** after applying overrides. Use
  `--clean` on the first compile or the change won't take effect.
- **Not for CAN FD.** `CONFIG_CAN_FD_MODE` is deliberately off. If
  a future need for FD comes up, see the forum thread's discussion -
  it never worked cleanly on this core at the time the fix landed.

## Reference

- Forum thread with the working configuration:
  https://forum.arduino.cc/t/trying-to-get-fdcan-working-on-the-uno-q/1431867/
  (Merlin513, post #11 confirmed classic CAN working against a Teensy 4.1)
- Zephyr CAN API: https://docs.zephyrproject.org/latest/hardware/peripherals/can/controller.html
- Open PR for exclusive pin muxing:
  https://github.com/arduino/ArduinoCore-zephyr/pull/269
