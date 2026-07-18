#!/bin/bash
# Copy an existing MBTiles file onto the mounted SD card.
#
# We already have a Planetiler-built North America MBTiles from the
# Headwaters work — 25 GB, z0-14, OpenMapTiles schema, which is exactly
# what this project's tileserver style expects. No point in rebuilding
# 25 GB from a PBF that already produced it.
#
# Prerequisites:
#   - SD card partitioned + mounted at $DST_DIR (run scripts/format-sd-card.sh)
#   - Source MBTiles readable at $SRC
#
# Cross-platform: bash required. Uses rsync for progress + verify.

set -euo pipefail

SRC="${SRC:-/media/dave/extstorage/TrailCurrent/MapTiles/map.mbtiles}"
DST_DIR="${DST_DIR:-/mnt/unoq-sd/tiles}"
DST="${DST_DIR}/map.mbtiles"

# --- Sanity checks -------------------------------------------------------

if [ ! -f "$SRC" ]; then
    echo "ERROR: source MBTiles not found: $SRC"
    echo
    echo "Set SRC to a valid path, e.g.:"
    echo "  SRC=/media/dave/extstorage/TrailCurrent/Product/TrailCurrentHeadwaters/data/tileserver/map.mbtiles \\"
    echo "    $0"
    exit 1
fi

if [ ! -d "$DST_DIR" ]; then
    echo "ERROR: destination directory not present: $DST_DIR"
    echo "Did you run scripts/format-sd-card.sh yet?"
    exit 1
fi

# Confirm it looks like an SD card mount, not root / by accident.
mnt=$(df --output=target "$DST_DIR" | tail -1)
if [ "$mnt" = "/" ] || [ "$mnt" = "/home" ]; then
    echo "ERROR: $DST_DIR resolves to root/home ($mnt). Refusing to copy 25 GB there."
    exit 1
fi

srcSize=$(stat -c '%s' "$SRC")
avail=$(df --output=avail -B1 "$DST_DIR" | tail -1)
if [ "$avail" -lt "$srcSize" ]; then
    echo "ERROR: not enough space on ${DST_DIR}."
    echo "  need:  $(numfmt --to=iec-i --suffix=B "$srcSize")"
    echo "  avail: $(numfmt --to=iec-i --suffix=B "$avail")"
    exit 1
fi

# --- Copy ----------------------------------------------------------------

echo "== Copying MBTiles =="
echo "  src : $SRC ($(du -h "$SRC" | cut -f1))"
echo "  dst : $DST"
echo "  free: $(df -h "$DST_DIR" | tail -1 | awk '{print $4}') on $mnt"
echo

# rsync gives us a progress bar, resumes if interrupted, and verifies
# size on completion. For byte-level verification add --checksum, but
# that doubles the wall clock — skip by default.
rsync -aP --inplace "$SRC" "$DST"
sync

# --- Verify --------------------------------------------------------------

echo
echo "== Verify =="
if [ "$(stat -c '%s' "$DST")" != "$srcSize" ]; then
    echo "FAIL: destination size does not match source."
    exit 1
fi
echo "Sizes match: $(du -h "$DST" | cut -f1)."

# Quick MBTiles sanity via Python's built-in sqlite3 — no sqlite3 CLI needed.
python3 - "$DST" <<'PY'
import sqlite3, sys
p = sys.argv[1]
conn = sqlite3.connect(f'file:{p}?mode=ro', uri=True, timeout=5)
meta = dict(conn.execute("SELECT name, value FROM metadata").fetchall())
tiles = conn.execute("SELECT COUNT(*), MIN(zoom_level), MAX(zoom_level) FROM tiles").fetchone()
print(f"  name    : {meta.get('name')}")
print(f"  format  : {meta.get('format')}")
print(f"  minzoom : {meta.get('minzoom')}")
print(f"  maxzoom : {meta.get('maxzoom')}")
print(f"  tiles   : {tiles[0]:,} (z{tiles[1]}..z{tiles[2]})")
PY

echo
echo "Done. Point MBTILES_PATH at $DST when you 'docker compose up'."
