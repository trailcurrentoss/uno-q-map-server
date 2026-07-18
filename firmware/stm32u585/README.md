# STM32U585 sketch — UnoQGnssBridge (Phase 2)

The sketch that runs on the Uno Q's MCU. Polls the DFRobot Gravity GNSS
over I²C using DFRobot's own library, emits framed JSON lines on the
USB-CDC serial bridge that appears as `/dev/ttyACM0` on the MPU-side
Debian. The backend container reads those lines and fans them out over
`/ws` to the PWA.

## Hardware

- **GNSS**: **DFRobot Gravity GNSS (DFR1103)** — Quectel L76K + SD3031
  RTC, connected in I²C mode via the included Gravity PH2.0 4-pin
  cable. 3.3–5 V tolerant. Wire per the top-level
  [`docs/wiring-diagram.png`](../../docs/wiring-diagram.png):
  - Pin 4 (+ / VCC) → Uno Q 3V3 (orange)
  - Pin 3 (− / GND) → Uno Q GND (black)
  - Pin 2 (C/R / SCL) → Uno Q SCL (brown)
  - Pin 1 (D/T / SDA) → Uno Q SDA (pink)
- **I²C address** is `GNSS_DEVICE_ADDR` (`0x20`), the DFRobot library's
  default constant. No jumpers to move.
- **No SD card yet** — that's Phase 3.

## Two toolchains, one sketch

The [`UnoQGnssBridge/UnoQGnssBridge.ino`](UnoQGnssBridge/UnoQGnssBridge.ino)
sketch compiles under either toolchain. Both drop App Lab entirely.

### PlatformIO (in VSCodium)

Install the *PlatformIO IDE* extension from Open VSX, open this
directory as a PIO project. From the command palette: **PlatformIO:
Build**, then **Upload**. Or from a terminal:

```bash
pio run                    # build
pio run --target upload    # flash
pio device monitor         # watch the JSON stream
```

The board is currently pinned to a Nucleo U575ZI-Q with an MCU
override — see [`platformio.ini`](platformio.ini) for why and how to
switch if PIO gains a first-class `uno_q` board.

### arduino-cli (in a terminal)

Arduino's own supported CLI. Preferred if PIO's board detection gives
you trouble, since Arduino publishes the Uno Q core themselves.

```bash
# One-time
arduino-cli core update-index
arduino-cli core search unoq          # confirm the exact core name
arduino-cli core install arduino:UnoQ # or whatever the search shows
arduino-cli lib install "DFRobot_GNSS" "ArduinoJson"

# Every build
make build
make upload PORT=/dev/ttyACM0
make monitor PORT=/dev/ttyACM0
```

## What the sketch emits

Newline-delimited JSON on Serial at 115200 baud:

```json
{"type":"boot","build":"Jul 10 2026 11:24:00","module":"DFR1103"}
{"type":"fix","latE7":418810000,"lonE7":-876300000,"speedMps":2.4,"headingDeg":121.0,"satellites":9,"alt":181.4,"ts":1730000000}
{"type":"status","gnssLocked":true,"satellites":9,"gnssMode":7,"uptimeMs":42130}
```

- Coordinates are on the wire as `latE7` / `lonE7` — signed int32
  scaled by 10⁷ (MAVLink convention). Sign comes from the DFRobot
  library's N/S and E/W direction letters. The frontend divides by
  10⁷ to recover decimal degrees.
- `fix` is emitted every 1000 ms — always, even before a lock, so the
  MPU-side pipe stays alive. `latE7`/`lonE7`/`alt` are omitted until
  the module reports satellites and non-zero coordinates.
- `status` is emitted every 5 s. `gnssMode` reflects `eGnssMode_t`:
  1=GPS, 2=BeiDou, 3=GPS+BeiDou, 4=GLONASS, 5=GPS+GLONASS,
  6=BeiDou+GLONASS, 7=GPS+BeiDou+GLONASS (the sketch defaults to 7).
- `boot` is emitted once at startup so the MPU reader can detect an
  MCU reset and reset its own state.
- During module warm-up the sketch emits `status` frames with an
  `"error":"gnss.begin() failed"` field every 3 s of retries.

## Testing without a GNSS attached

`gnss.begin()` will fail forever — the sketch will emit periodic
`status` frames with `"error":"gnss.begin() failed"` and the backend
will treat that as "no MCU-side GNSS" and fall back to the synthetic
Chicago-loop emitter. The map dot still moves; you'll just see the
demo path instead of a real fix.

## Debugging

- **Nothing on the serial line:** check power and I²C wiring per
  the wiring diagram. The module needs 3.3–5 V at the "+" pin, and
  the DFRobot library expects the address at `GNSS_DEVICE_ADDR` (0x20).
- **`gnss.begin() failed` frames keep coming:** the module isn't
  responding on I²C. Common causes: SDA/SCL swapped, no power at the
  Gravity connector, or the module is stuck in UART mode (some DFR1103
  revisions have a jumper — check the DFRobot wiki for your board).
- **`boot` message repeats every few seconds:** the MCU is resetting.
  Usually a USB power draw problem — try powering the Uno Q via a
  higher-current USB-C supply.
- **Position stays at `(0.0, 0.0)`:** the module needs an unobstructed
  sky view. Cold start can take 30-60 s indoors near a window; longer
  with no clear sky.
