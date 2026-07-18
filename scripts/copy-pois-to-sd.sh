#!/bin/bash
# Copy the POI SQLite index built by scripts/build-poi-index.sh onto
# the SD card. Mirrors the flow of copy-mbtiles-to-sd.sh.
#
# Prerequisites:
#   - SD card mounted at $DST_DIR (run scripts/format-sd-card.sh)
#   - Source pois.sqlite present at $SRC (default: data/tileserver/pois.sqlite)

set -euo pipefail

SRC="${SRC:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/data/tileserver/pois.sqlite}"
DST_DIR="${DST_DIR:-/mnt/unoq-sd/tiles}"
DST="${DST_DIR}/pois.sqlite"

if [ ! -f "$SRC" ]; then
    echo "ERROR: source POI index not found: $SRC"
    echo "Run scripts/build-poi-index.sh first."
    exit 1
fi

if [ ! -d "$DST_DIR" ]; then
    echo "ERROR: destination directory missing: $DST_DIR"
    echo "Did you run scripts/format-sd-card.sh yet?"
    exit 1
fi

mnt=$(df --output=target "$DST_DIR" | tail -1)
if [ "$mnt" = "/" ] || [ "$mnt" = "/home" ]; then
    echo "ERROR: $DST_DIR resolves to root/home ($mnt). Refusing to copy."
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

echo "== Copying POI index =="
echo "  src : $SRC ($(du -h "$SRC" | cut -f1))"
echo "  dst : $DST"
echo "  free: $(df -h "$DST_DIR" | tail -1 | awk '{print $4}') on $mnt"
echo

rsync -aP --inplace "$SRC" "$DST"
sync

echo
echo "== Verify =="
if [ "$(stat -c '%s' "$DST")" != "$srcSize" ]; then
    echo "FAIL: destination size does not match source."
    exit 1
fi
echo "Sizes match: $(du -h "$DST" | cut -f1)."

python3 - "$DST" <<'PY'
import sqlite3, sys
p = sys.argv[1]
conn = sqlite3.connect(f'file:{p}?mode=ro', uri=True, timeout=5)
try:
    total = conn.execute("SELECT COUNT(*) FROM pois").fetchone()[0]
    rows  = conn.execute("SELECT p.name FROM pois_fts f JOIN pois p ON p.id=f.rowid WHERE pois_fts MATCH 'coffee' LIMIT 3").fetchall()
    print(f"  POIs indexed: {total:,}")
    print(f"  'coffee' hits (sample): {', '.join(r[0] for r in rows) or '(none)'}")
finally:
    conn.close()
PY

echo
echo "Done. When you redeploy, set POI_DB_PATH=$DST in .env or the deploy environment."
