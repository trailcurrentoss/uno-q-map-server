#!/bin/bash
# Extract named POIs and places from an OpenStreetMap PBF into a SQLite
# database with FTS5 full-text search + R-tree spatial index. Ships to
# the SD card alongside map.mbtiles to give the map a search box that
# works offline over the entire tile-covered region.
#
# Runtime: 10-30 min for a US state, 1-3 h for North America.
# Output size: ~5-10 GB for North America (varies with feature density).
#
# Requirements on the dev laptop:
#   - Docker
#   - ~50 GB free space in $WORK_DIR (intermediate GeoJSON is large)
#
# What gets indexed:
#   - Every node/way with a name= tag AND one of:
#       amenity, shop, tourism, leisure, historic, natural, place,
#       aeroway, railway=station, sport, healthcare
#   - Admin boundaries (place=city|town|village|hamlet)
#   - Named parks, campgrounds, waterways, mountains
#
# What's NOT indexed:
#   - Individual street addresses (that's a Nominatim-shaped problem)
#   - Roads (too many, would swamp results)
#   - Buildings unless named

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

WORK_DIR="${WORK_DIR:-${REPO_ROOT}/.build-poi}"
OUT_FILE="${OUT_FILE:-${REPO_ROOT}/data/tileserver/pois.sqlite}"
SRC_PBF="${SRC_PBF:-/media/dave/extstorage/TrailCurrent/north-america-latest.osm.pbf}"

banner() { echo; echo "== $* =="; }

for tool in docker python3 sqlite3; do
    command -v "$tool" >/dev/null 2>&1 || {
        echo "ERROR: $tool required on PATH" >&2
        # sqlite3 CLI is optional — pyosmium script uses the sqlite3 Python module.
        if [ "$tool" = "sqlite3" ]; then
            echo "  (CLI is only used for the summary at the end; script continues)"
        else
            exit 1
        fi
    }
done

if [ ! -f "$SRC_PBF" ]; then
    echo "ERROR: source PBF not found at $SRC_PBF" >&2
    echo "Set SRC_PBF=/path/to/your.osm.pbf and rerun." >&2
    exit 1
fi

mkdir -p "$WORK_DIR" "$(dirname "$OUT_FILE")"

# ---------------------------------------------------------------------------
# Stage 1 — filter the PBF to a much smaller "named-features" PBF.
# ---------------------------------------------------------------------------
# We keep only nodes/ways with a name tag AND at least one categorization
# tag. osmium tags-filter does this in one pass over the PBF.
banner "1/3 filtering PBF to named POI features"
FILTERED_PBF="${WORK_DIR}/poi-features.osm.pbf"

if [ ! -f "$FILTERED_PBF" ]; then
    docker run --rm \
        -v "$(dirname "$SRC_PBF"):/src:ro" \
        -v "$WORK_DIR:/work" \
        stefda/osmium-tool:latest \
        osmium tags-filter \
            --overwrite \
            --output /work/poi-features.osm.pbf \
            "/src/$(basename "$SRC_PBF")" \
            n/name \
            w/name \
            n/amenity w/amenity \
            n/shop w/shop \
            n/tourism w/tourism \
            n/leisure w/leisure \
            n/historic w/historic \
            n/place \
            n/aeroway w/aeroway \
            n/railway=station,halt,tram_stop \
            n/sport w/sport \
            n/healthcare w/healthcare \
            n/natural=peak,volcano,waterfall,cave_entrance \
            w/natural=water,wood,beach
    echo "  filtered PBF: $(du -h "$FILTERED_PBF" | cut -f1)"
else
    echo "  reusing existing filtered PBF"
fi

# ---------------------------------------------------------------------------
# Stage 2 — read the filtered PBF with pyosmium, write directly to SQLite.
# ---------------------------------------------------------------------------
banner "2/3 building SQLite (FTS5 + R-tree)"
BUILD_SCRIPT="${WORK_DIR}/build.py"

cat > "$BUILD_SCRIPT" <<'PYEOF'
#!/usr/bin/env python3
"""Read the filtered POI PBF and populate a SQLite database with:
    - pois:      row data
    - pois_fts:  FTS5 virtual table on (name, category, subcategory)
    - pois_rtree: R-tree spatial index for bbox filtering

Run inside the osmium docker image which has pyosmium already installed.
"""
import os
import sqlite3
import sys

import osmium

OUT = os.environ.get("OUT", "/work/pois.sqlite")
PBF = os.environ.get("PBF", "/work/poi-features.osm.pbf")

CATEGORY_TAGS = [
    "amenity", "shop", "tourism", "leisure", "historic",
    "place", "aeroway", "railway", "sport", "healthcare",
    "natural",
]

conn = sqlite3.connect(OUT)
conn.executescript(
    """
    PRAGMA journal_mode = OFF;
    PRAGMA synchronous  = OFF;
    PRAGMA temp_store   = MEMORY;
    PRAGMA cache_size   = -262144;   -- 256 MiB page cache during load

    DROP TABLE IF EXISTS pois;
    DROP TABLE IF EXISTS pois_fts;
    DROP TABLE IF EXISTS pois_rtree;

    CREATE TABLE pois (
        id           INTEGER PRIMARY KEY,
        osm_id       INTEGER,
        osm_type     TEXT,   -- 'n' or 'w'
        name         TEXT NOT NULL,
        category     TEXT,   -- 'amenity', 'shop', ...
        subcategory  TEXT,   -- 'cafe', 'restaurant', ...
        lat          REAL NOT NULL,
        lon          REAL NOT NULL
    );

    CREATE VIRTUAL TABLE pois_fts USING fts5(
        name, category, subcategory,
        content='pois',
        content_rowid='id',
        tokenize='unicode61 remove_diacritics 2'
    );

    CREATE VIRTUAL TABLE pois_rtree USING rtree(
        id,
        min_lat, max_lat,
        min_lon, max_lon
    );
    """
)


class POIHandler(osmium.SimpleHandler):
    def __init__(self):
        super().__init__()
        self.rows = []
        self.n = 0

    def flush(self):
        if not self.rows:
            return
        conn.executemany(
            "INSERT INTO pois (osm_id, osm_type, name, category, subcategory, lat, lon) "
            "VALUES (?, ?, ?, ?, ?, ?, ?)",
            self.rows,
        )
        conn.executemany(
            "INSERT INTO pois_fts (rowid, name, category, subcategory) VALUES (last_insert_rowid() - ? + 1, ?, ?, ?)",
            [(len(self.rows) - i, r[2], r[3], r[4]) for i, r in enumerate(self.rows)],
        )
        # rtree: we know the ids are contiguous since we just inserted them.
        first_id = conn.execute(
            "SELECT id FROM pois ORDER BY id DESC LIMIT ?",
            (len(self.rows),),
        ).fetchall()
        first_id.reverse()
        rtree_rows = [
            (fid[0], r[5], r[5], r[6], r[6])
            for fid, r in zip(first_id, self.rows)
        ]
        conn.executemany(
            "INSERT INTO pois_rtree (id, min_lat, max_lat, min_lon, max_lon) VALUES (?, ?, ?, ?, ?)",
            rtree_rows,
        )
        self.rows.clear()

    def _add(self, osm_type, osm_id, name, tags, lat, lon):
        category, subcategory = "", ""
        for k in CATEGORY_TAGS:
            v = tags.get(k)
            if v:
                category, subcategory = k, v
                break
        self.rows.append((osm_id, osm_type, name, category, subcategory, lat, lon))
        self.n += 1
        if len(self.rows) >= 5000:
            self.flush()
        if self.n % 100_000 == 0:
            print(f"  ...{self.n:>10,} features", flush=True)

    def node(self, n):
        name = n.tags.get("name")
        if not name:
            return
        self._add("n", n.id, name, n.tags, n.location.lat, n.location.lon)

    def area(self, a):
        # Ways with a name — use the centroid.
        name = a.tags.get("name")
        if not name:
            return
        try:
            centroid = a.geometry.centroid
            self._add("w", a.orig_id(), name, a.tags, centroid.lat, centroid.lon)
        except Exception:
            # some areas fail centroid computation; skip
            pass


print(f"reading {PBF}...", flush=True)
h = POIHandler()
# Handle nodes first (fast), then areas (slower — needs way geometry assembly).
h.apply_file(PBF, locations=True)
h.flush()

print(f"inserted {h.n:,} POIs. building indexes...", flush=True)

conn.commit()
# Optimize the FTS5 index for read performance.
conn.execute("INSERT INTO pois_fts(pois_fts) VALUES('optimize')")
conn.execute("ANALYZE")
conn.commit()

# Basic stats
cnt = conn.execute("SELECT COUNT(*) FROM pois").fetchone()[0]
by_cat = conn.execute(
    "SELECT category, COUNT(*) c FROM pois GROUP BY category ORDER BY c DESC LIMIT 10"
).fetchall()
print(f"total POIs: {cnt:,}")
print("top categories:")
for cat, c in by_cat:
    print(f"  {cat or '(none)':>12}: {c:>10,}")

conn.close()
print("done.")
PYEOF

# Run pyosmium on the host. pyosmium isn't packaged in stefda/osmium-tool,
# and its build deps are heavy — easier to install once on the host:
#   pip3 install --user --break-system-packages osmium
if ! python3 -c "import osmium" 2>/dev/null; then
    echo "ERROR: pyosmium not installed. Install with:" >&2
    echo "  pip3 install --user --break-system-packages osmium" >&2
    exit 1
fi
env OUT="$WORK_DIR/pois.sqlite" PBF="$FILTERED_PBF" python3 "$BUILD_SCRIPT"

# Move the resulting file into place.
mv "$WORK_DIR/pois.sqlite" "$OUT_FILE"
echo "  written to: $OUT_FILE"

# ---------------------------------------------------------------------------
# Stage 3 — summary
# ---------------------------------------------------------------------------
banner "3/3 summary"

python3 - <<PYEOF
import os
import sqlite3
p = "$OUT_FILE"
conn = sqlite3.connect(f'file:{p}?mode=ro', uri=True)
print(f"file size:  {os.path.getsize(p)/1e9:.2f} GB")
cnt = conn.execute("SELECT COUNT(*) FROM pois").fetchone()[0]
print(f"POI count:  {cnt:,}")
bbox = conn.execute("SELECT MIN(lat), MAX(lat), MIN(lon), MAX(lon) FROM pois").fetchone()
print(f"bbox:       lat {bbox[0]:.2f} to {bbox[1]:.2f}, lon {bbox[2]:.2f} to {bbox[3]:.2f}")
print()
print("Try a query:")
rows = conn.execute(
    "SELECT p.name, p.subcategory, p.lat, p.lon "
    "FROM pois_fts f JOIN pois p ON p.id = f.rowid "
    "WHERE pois_fts MATCH 'coffee' "
    "LIMIT 5"
).fetchall()
for row in rows:
    print(f"  {row[0]!r:40} ({row[1]}) @ {row[2]:.3f},{row[3]:.3f}")
conn.close()
PYEOF

echo
echo "Next steps:"
echo "  1. Copy to SD card:  ./scripts/copy-pois-to-sd.sh"
echo "  2. Redeploy backend: ./scripts/deploy-to-unoq.sh"
