# Phase 3 — Serving map tiles from the microSD card on the MCU

Phase 2 gets us live GPS from the STM32U585 over USB-CDC. The other
half of the "dual-brain" story is serving map tiles from a microSD
card attached to the MCU's SPI bus — showcasing that the Uno Q's
Arduino side isn't just a peripheral controller, it can own real
storage. This document lays out the three architectures I'd consider,
what each gets right, and where each falls down. You pick one and I
build it.

## The problem

The tileserver-gl container currently reads `map.mbtiles` from a
bind-mounted host path. On the Uno Q that host path resolves to the
microSD card. If we want the SD card on the MCU's SPI instead of on
the MPU directly, we need a way to make MPU-side reads of that file
transparently reach the MCU.

Constraints in play:

- **Header SPI is disabled on the MPU side** (qupfw locks SE0 as I²C).
  So we can't just wire the SD card to the MPU's SPI header — the SD
  card must live on the MCU.
- **USB-CDC bandwidth**: STM32U585 USB CDC-ACM tops out around 1-2
  MB/s effective throughput, and each request has ~1-2 ms of
  round-trip latency on top of SPI + Flash cycles.
- **Map viewport bandwidth**: a single pan pulls 10-30 vector tiles
  at 20-80 KB each. That's ~500 KB - 2 MB of tile data for one pan.
  At 1-2 MB/s, that's a visible pause per pan.
- **tileserver-gl expects SQLite**: MBTiles is a SQLite database, and
  tileserver-gl uses SQLite's random-read API to fetch tiles by
  `zoom_level / tile_column / tile_row`. It doesn't have a plugin
  interface for a custom storage backend.

## Option A — Pre-extract tiles to `z/x/y.pbf` files, serve over CDC

Convert the MBTiles into a directory of individual `.pbf` files at
build time, ship them onto the SD card as flat files, have the MCU's
FatFs read them by filename over its SPI SD card, and pipe individual
tiles across USB-CDC on demand. The MPU-side backend runs a small
HTTP tile server (`/tiles/{z}/{x}/{y}.pbf`) that translates each
request to a bridge query and streams the response back.

**MCU wire protocol** (line-delimited, but binary payloads framed):

```
Request:  GET z x y\n
Response: OK <length>\n
          <length bytes of raw PBF>
```

**Pros**

- Simple. MCU code stays small — FatFs read of a file whose path is
  computed from `{z, x, y}`.
- No SQLite needed on the MCU.
- Cacheable at the MPU: the backend can maintain an LRU of recently
  fetched tiles in RAM so repeated views don't re-cross the bridge.
- We drop tileserver-gl entirely (the MPU backend becomes the
  tile HTTP endpoint the frontend already talks to via nginx).

**Cons**

- Loses the tileserver-gl style/font/sprite serving. We'd have to
  serve those ourselves — the fonts are already 100 MB of glyph PBFs
  and the style JSON references them by URL. Doable but non-trivial.
- Filesystem bloats: Chicago at z0-14 is ~150K tiles, so 150K files
  on the SD card. FatFs handles this but directory listings are slow.
  Fix by sharding: `/tiles/14/4181/xxxx.pbf`.
- Latency-per-tile is dominated by the CDC round-trip. Even with 200
  µs SPI reads, each tile is ~10-20 ms of wall-clock, and a 20-tile
  pan is 200-400 ms of blank tiles.

**Cost estimate**: ~4 hours for the MCU protocol + FatFs reader, ~4
hours for the MPU HTTP tile+style+glyph server, ~2 hours for the
extraction script and pipe testing. **~10 hours total.**

## Option B — Expose the SD card as an NBD-like block device

The MCU exposes SD-card blocks (raw 512-byte sectors) over USB-CDC as
a block server. On the MPU, a small userland driver connects to that
server via `nbd-client` — or, more likely, we ship a custom driver
that presents the block server as a FUSE block device. The MPU then
mounts the block device as if it were a local drive, tileserver-gl
reads `map.mbtiles` from it exactly as it does today, SQLite's page
cache absorbs the round-trip latency.

**Pros**

- Zero MPU-side application code changes. tileserver-gl reads a
  filesystem; SQLite handles all random access.
- SQLite's page cache masks a lot of the round-trip cost — after the
  first pan the working set fits in RAM.
- Same architecture would work for any file storage need, not just
  MBTiles.

**Cons**

- MCU-side complexity: an NBD-style protocol needs sector reads,
  sector writes (or explicit read-only mode), and correct error
  reporting for FUSE.
- USB-CDC framing gets fiddly — every read is a `read block N` /
  response pair, and buffering across the driver / kernel / FUSE
  boundary can misbehave.
- If SQLite decides to journal or write, we've either got to expose
  writes across the bridge or explicitly mount read-only. Read-only
  is the sane default.
- FUSE + NBD adds a real MPU-side driver dependency the demo would
  need to install. Not zero-friction.

**Cost estimate**: ~6 hours for the MCU block server, ~8 hours for
the MPU FUSE driver + integration testing. **~14 hours total.**

## Option C — MCU is a controller, SD card is on the MPU's USB port

Punt on the "SD card physically on the MCU" story and put a
USB-attached SD card reader on the QRB2210's USB-C. The MCU keeps
the GNSS. The MPU mounts the SD card at `/mnt/tiles/` directly. The
tileserver-gl container reads `map.mbtiles` from the mount as it
already does. The "dual-brain" story is: MCU handles real-time
sensor input (GNSS), MPU handles application code + storage.

**Pros**

- Zero new code. Works today with the Phase 1 codebase — just
  physical wiring change.
- Fast: direct USB-SD access is 20-40 MB/s, no bridge overhead.
- Demo still shows off both cores: MCU real-time GNSS is the "clever
  bit," the SD card is just storage.

**Cons**

- Doesn't showcase "the MCU can own storage." That was the original
  aspiration and the reason the SD card was going through SPI in the
  first place.
- Uses an extra USB port on the MPU, which is limited.
- Loses the story about working around the qupfw SPI conflict — the
  workaround is compelling because it demonstrates the Uno Q's design
  can absorb this bug, and if we don't put the SD card on the MCU,
  we don't get to tell that story.

**Cost estimate**: **0 hours of code.**

## Recommendation

**Option A** if the demo goal is "show off the MCU owning storage
across the bridge, cleanly, with a visible tradeoff." The pauses
during pan are honest — this is what the bandwidth budget looks
like, and the MBTiles is stored on the SD card exactly the way the
demo advertises. Perfect for a blog post / video where you can
narrate the tradeoff.

**Option B** if you want the demo to feel snappy and the MCU-owns-
storage story is worth the FUSE integration cost. Best for a
production reference; harder to explain in a video.

**Option C** if the goal is a polished map that works end-to-end
today, and the MCU-owns-storage narrative is negotiable.

I'd default to **Option A** — it matches the "here's how the dual-
brain actually works" pedagogical framing best, and it fails
transparently in an interesting way that we can talk about. If you
want snappiness over honesty, tell me and I'll build B or C instead.

## Whichever we pick

- The Chicago MBTiles from Phase 1 (`scripts/build-chicago-mbtiles.sh`)
  stays the source of truth — Options A and B both feed from it.
- The frontend needs zero changes — it just talks to nginx, which
  routes to the right upstream.
- The GNSS bridge from Phase 2 remains untouched.
