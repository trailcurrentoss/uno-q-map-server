// UnoQGnssBridge — STM32U585 sketch for the Arduino Uno Q's MCU.
//
// Talks to a DFRobot Gravity GNSS (DFR1103, Quectel L76K + SD3031 RTC)
// over I²C in "I²C mode" and emits one framed JSON fix per second on
// Serial (USB CDC bridge to the MPU-side Debian).
//
// Wire format (one message per line):
//   {"type":"fix","latE7":418810000,"lonE7":-876300000,"speedMps":2.4,
//    "headingDeg":121.0,"satellites":9,"alt":181.4,"ts":1730000000}
//
// Coordinates travel as signed int32 scaled by 1e7 (MAVLink convention):
//   • Preserves ~1 cm precision at the equator, ±180° fits in int32.
//   • Deterministic across JSON parse/reencode cycles (no float drift).
//   • Divide by 1e7 on the consumer side to get decimal degrees.
// The sign comes from the module's N/S and E/W direction letters — see
// emitFix() for the direction-to-sign conversion.
//
// The MPU-side backend (containers/backend/src/serial-bridge.js) reads
// these lines off /dev/ttyACM0 and forwards them verbatim to the /ws
// websocket that the PWA is listening on.
//
// Hardware — DFRobot Gravity GNSS (DFR1103)
//   • Quectel L76K GNSS + SD3031 RTC on a Gravity PH2.0 4-pin cable.
//   • Wired to the Uno Q header per docs/wiring-diagram.png:
//       Pin 1 (D/T) → SDA
//       Pin 2 (C/R) → SCL
//       Pin 3 (−)   → GND
//       Pin 4 (+)   → 3V3 (or 5V — module accepts either)
//   • Default I²C address is GNSS_DEVICE_ADDR (0x20).
//
// The DFRobot_GNSS library does all the register-mapped I²C reads and
// NMEA parsing for us — this sketch is a thin polling wrapper that
// packages fixes into newline-delimited JSON and streams them to the
// MPU. See https://github.com/DFRobot/DFRobot_GNSS for the library API.

#include <Wire.h>
#include <DFRobot_GNSS.h>
#include <ArduinoJson.h>

static constexpr uint32_t SERIAL_BAUD    = 115200;
static constexpr uint32_t FIX_EMIT_MS    = 1000;
static constexpr uint32_t STATUS_EMIT_MS = 5000;

DFRobot_GNSS_I2C gnss(&Wire, GNSS_DEVICE_ADDR);

uint32_t lastFixMs    = 0;
uint32_t lastStatusMs = 0;
bool     gnssLocked   = false;

// -----------------------------------------------------------------------------
// UTC → Unix epoch. Composes the module's date + time fields into seconds
// since 1970-01-01 UTC. Returns 0 when either field hasn't fixed yet.
// Ignores leap seconds — good enough for a UI clock.
// -----------------------------------------------------------------------------
static uint32_t utcToEpoch(uint16_t y, uint8_t m, uint8_t d,
                           uint8_t hh, uint8_t mm, uint8_t ss) {
    if (y < 1970 || m == 0 || d == 0) return 0;

    int yAdj = y - (m <= 2 ? 1 : 0);
    int mAdj = m + (m <= 2 ? 12 : 0);
    long days = 365L * yAdj + (yAdj / 4) - (yAdj / 100) + (yAdj / 400)
              + (153L * (mAdj - 3) + 2) / 5 + d - 306;
    days -= 719468L;

    return (uint32_t)(days * 86400L + (long)hh * 3600L + (long)mm * 60L + ss);
}

// -----------------------------------------------------------------------------
// Emit one `fix` message. Runs at 1 Hz. Always emits, even before a lock
// so the MPU pipe stays alive — the fields just have zero / missing values
// until the module has a fix.
// -----------------------------------------------------------------------------
static void emitFix() {
    JsonDocument doc;
    doc["type"] = "fix";

    sLonLat_t lat = gnss.getLat();
    sLonLat_t lon = gnss.getLon();
    uint8_t  sats = gnss.getNumSatUsed();

    // The DFRobot library returns unsigned magnitude in decimal degrees
    // plus a direction letter ('N'/'S' or 'E'/'W'). BUT on the DFR1103
    // (L76K) the module's I²C direction registers are SWAPPED relative
    // to what DFRobot's library assumes:
    //
    //   Library reads I2C_LAT_DIS (reg 18) into lat.latDirection
    //     — actually holds the LONGITUDE direction letter
    //   Library reads I2C_LON_DIS (reg 12) into lon.lonDirection
    //     — actually holds the LATITUDE direction letter
    //
    // Verified by exposing latDir/lonDir in every fix message and
    // confirming that a Western-hemisphere unit shows latDir='W' (0x57)
    // and lonDir='N' (0x4E) instead of the reverse. Cross the fields
    // so the sign lines up with the actual coordinate.
    double latDeg = lat.latitudeDegree;
    double lonDeg = lon.lonitudeDegree;
    if (lon.lonDirection == 'S') latDeg = -latDeg;   // register swap
    if (lat.latDirection == 'W') lonDeg = -lonDeg;   // register swap

    // Only publish position when the module actually has a fix.
    // "sats > 0 and coords non-zero" is the reliable signal — before
    // lock, latitudeDegree/lonitudeDegree stay at 0.0.
    if (sats > 0 && (latDeg != 0.0 || lonDeg != 0.0)) {
        // Emit as signed int32 scaled by 1e7 (MAVLink convention).
        // ±180 × 1e7 = ±1.8e9 fits comfortably in int32 (max ±2.1e9).
        doc["latE7"] = (int32_t)round(latDeg * 10000000.0);
        doc["lonE7"] = (int32_t)round(lonDeg * 10000000.0);
        doc["alt"]   = gnss.getAlt();
        // Raw direction bytes for diagnosing hemisphere weirdness.
        doc["latDir"] = (int)lat.latDirection;
        doc["lonDir"] = (int)lon.lonDirection;
        gnssLocked = true;
    }

    // Speed over ground is in knots per the DFRobot API — convert to m/s.
    doc["speedMps"]   = gnss.getSog() * 0.514444;
    doc["headingDeg"] = gnss.getCog();
    doc["satellites"] = sats;

    sTim_t date = gnss.getDate();
    sTim_t utc  = gnss.getUTC();
    uint32_t ts = utcToEpoch(date.year, date.month, date.date,
                             utc.hour, utc.minute, utc.second);
    if (ts) doc["ts"] = ts;

    serializeJson(doc, Serial);
    Serial.write('\n');
}

// -----------------------------------------------------------------------------
// Periodic health beat. Cheaper than emitting satellite counts inside
// every fix message.
// -----------------------------------------------------------------------------
static void emitStatus() {
    JsonDocument doc;
    doc["type"]       = "status";
    doc["gnssLocked"] = gnssLocked;
    doc["satellites"] = gnss.getNumSatUsed();
    doc["gnssMode"]   = gnss.getGnssMode();   // 1..7 per eGnssMode_t
    doc["uptimeMs"]   = millis();

    serializeJson(doc, Serial);
    Serial.write('\n');
}

// -----------------------------------------------------------------------------
// Emit an ad-hoc status frame (used during begin() retries so the MPU
// sees progress instead of silence).
// -----------------------------------------------------------------------------
static void emitInitError(uint32_t attempts) {
    JsonDocument doc;
    doc["type"]       = "status";
    doc["gnssLocked"] = false;
    doc["error"]      = "gnss.begin() failed";
    doc["attempts"]   = attempts;
    serializeJson(doc, Serial);
    Serial.write('\n');
}

void setup() {
    Serial.begin(SERIAL_BAUD);
    // USB CDC on STM32U585 needs a brief wait after enumeration so the
    // first message isn't lost. Bounded so a headless boot with nobody
    // listening isn't blocked forever.
    uint32_t deadline = millis() + 2000;
    while (!Serial && millis() < deadline) delay(10);

    Wire.begin();

    // Boot banner so the MPU-side reader can detect an MCU reset.
    JsonDocument boot;
    boot["type"]   = "boot";
    boot["build"]  = __DATE__ " " __TIME__;
    boot["module"] = "DFR1103";
    serializeJson(boot, Serial);
    Serial.write('\n');

    // Retry begin() indefinitely — the L76K takes ~1-2 s to boot after
    // its own power-on. Emit a periodic error status so the MPU sees
    // us alive during the retry.
    uint32_t attempts = 0;
    while (!gnss.begin()) {
        attempts++;
        if (attempts % 3 == 0) emitInitError(attempts);
        delay(1000);
    }

    gnss.enablePower();
    // Triple-constellation is what DFRobot's own example uses. It costs
    // a bit more power but locks faster in obstructed environments.
    gnss.setGnss(eGPS_BeiDou_GLONASS);
    // The DFR1103 has an on-board RGB LED — leave it on so the demo
    // has a visible "GNSS is happy" indicator on the physical board.
    gnss.setRgbOn();
}

void loop() {
    uint32_t now = millis();

    if (now - lastFixMs >= FIX_EMIT_MS) {
        emitFix();
        lastFixMs = now;
    }
    if (now - lastStatusMs >= STATUS_EMIT_MS) {
        emitStatus();
        lastStatusMs = now;
    }
}
