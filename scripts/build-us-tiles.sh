#!/bin/bash
# Build the UnoQ example's map data: continental US at z0-12 plus a
# Chicago metro overlay at z13-15, merged into a single MBTiles that
# lands on the SD card at $OUT_FILE.
#
# Tool: Planetiler. It's the modern successor to the OpenMapTiles
# PostGIS pipeline — same schema, dramatically faster, single Java
# process, no Postgres to babysit.
#
# Rough wall-clock budget (adjust for your machine):
#   Download NA PBF (~15 GB)        30 min - 3 h
#   Planetiler CONUS z0-12          1 - 2 h
#   Planetiler Chicago z13-15       10 - 20 min
#   Merge + copy to SD              5 - 15 min
#
# Rerun-safe: each step skips its work if the output already exists.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# -------------------------------------------------------------------------
# Config — override any of these via env.
# -------------------------------------------------------------------------
WORK_DIR="${WORK_DIR:-${REPO_ROOT}/.build-us}"
SD_MOUNT="${SD_MOUNT:-/mnt/unoq-sd}"
OUT_FILE="${OUT_FILE:-${SD_MOUNT}/tiles/map.mbtiles}"

# Continental US coarse layer.
US_MIN_ZOOM="${US_MIN_ZOOM:-0}"
US_MAX_ZOOM="${US_MAX_ZOOM:-12}"
US_BBOX="${US_BBOX:--125,24,-66,49}"   # minlon,minlat,maxlon,maxlat

# Chicago metro fine-detail overlay.
CHI_MIN_ZOOM="${CHI_MIN_ZOOM:-13}"
CHI_MAX_ZOOM="${CHI_MAX_ZOOM:-15}"
CHI_BBOX="${CHI_BBOX:--88.30,41.55,-87.45,42.10}"

NA_PBF_URL="https://download.geofabrik.de/north-america-latest.osm.pbf"
IL_PBF_URL="https://download.geofabrik.de/north-america/us/illinois-latest.osm.pbf"

PLANETILER_JAR_URL="https://github.com/onthegomap/planetiler/releases/latest/download/planetiler.jar"
PLANETILER_JAR="${WORK_DIR}/planetiler.jar"

# -------------------------------------------------------------------------
banner() { echo; echo "== $* =="; }
have()   { command -v "$1" >/dev/null 2>&1; }

for tool in curl java sqlite3; do
    have "$tool" || { echo "ERROR: '$tool' not on PATH."; exit 1; }
done

mkdir -p "${WORK_DIR}"
cd "${WORK_DIR}"

# -------------------------------------------------------------------------
# 1. Planetiler
# -------------------------------------------------------------------------
banner "1/6 Planetiler"
if [ ! -f "${PLANETILER_JAR}" ]; then
    echo "Downloading planetiler.jar..."
    curl -L --fail --show-error -o "${PLANETILER_JAR}" "${PLANETILER_JAR_URL}"
else
    echo "planetiler.jar already present."
fi

# -------------------------------------------------------------------------
# 2. North America PBF
# -------------------------------------------------------------------------
banner "2/6 North America PBF"
if [ ! -f north-america-latest.osm.pbf ]; then
    echo "Downloading North America extract from Geofabrik (~15 GB)..."
    curl -L --fail --show-error \
        --continue-at - \
        -o north-america-latest.osm.pbf \
        "${NA_PBF_URL}"
else
    echo "North America PBF already present ($(du -h north-america-latest.osm.pbf | cut -f1))."
fi

# -------------------------------------------------------------------------
# 3. Illinois PBF (for the Chicago overlay)
# -------------------------------------------------------------------------
banner "3/6 Illinois PBF"
if [ ! -f illinois-latest.osm.pbf ]; then
    echo "Downloading Illinois extract from Geofabrik (~300 MB)..."
    curl -L --fail --show-error \
        -o illinois-latest.osm.pbf \
        "${IL_PBF_URL}"
else
    echo "Illinois PBF already present."
fi

# -------------------------------------------------------------------------
# 4. Build CONUS z0-12
# -------------------------------------------------------------------------
banner "4/6 CONUS z${US_MIN_ZOOM}-${US_MAX_ZOOM}"
if [ ! -f us-z0-12.mbtiles ]; then
    echo "Running Planetiler on North America PBF, clipped to CONUS bbox..."
    java -Xmx8g -jar "${PLANETILER_JAR}" \
        --osm-path=north-america-latest.osm.pbf \
        --bounds="${US_BBOX}" \
        --minzoom="${US_MIN_ZOOM}" \
        --maxzoom="${US_MAX_ZOOM}" \
        --output=us-z0-12.mbtiles \
        --force
else
    echo "us-z0-12.mbtiles already present ($(du -h us-z0-12.mbtiles | cut -f1))."
fi

# -------------------------------------------------------------------------
# 5. Build Chicago z13-15 overlay
# -------------------------------------------------------------------------
banner "5/6 Chicago z${CHI_MIN_ZOOM}-${CHI_MAX_ZOOM}"
if [ ! -f chicago-z13-15.mbtiles ]; then
    echo "Running Planetiler on Illinois PBF, clipped to Chicago metro bbox..."
    java -Xmx6g -jar "${PLANETILER_JAR}" \
        --osm-path=illinois-latest.osm.pbf \
        --bounds="${CHI_BBOX}" \
        --minzoom="${CHI_MIN_ZOOM}" \
        --maxzoom="${CHI_MAX_ZOOM}" \
        --output=chicago-z13-15.mbtiles \
        --force
else
    echo "chicago-z13-15.mbtiles already present."
fi

# -------------------------------------------------------------------------
# 6. Merge and install
# -------------------------------------------------------------------------
banner "6/6 Merge and install"

# Start from the CONUS file — bigger, so we INSERT the overlay into it
# rather than the other way around.
cp us-z0-12.mbtiles merged.mbtiles

echo "Attaching Chicago overlay and inserting z13-15 tiles..."
sqlite3 merged.mbtiles <<SQL
ATTACH DATABASE 'chicago-z13-15.mbtiles' AS chi;
INSERT OR REPLACE INTO tiles
    (zoom_level, tile_column, tile_row, tile_data)
    SELECT zoom_level, tile_column, tile_row, tile_data FROM chi.tiles;

-- Bump the merged max zoom so tileserver-gl knows to expose z13-15.
UPDATE metadata SET value='${CHI_MAX_ZOOM}' WHERE name='maxzoom';

-- Refresh center/bounds metadata to keep both regions visible.
UPDATE metadata SET value='${US_BBOX}' WHERE name='bounds';
DETACH DATABASE chi;
VACUUM;
SQL

echo "Merged file:"
du -h merged.mbtiles

if [ ! -d "$(dirname "${OUT_FILE}")" ]; then
    echo "Creating ${OUT_FILE%/*}"
    mkdir -p "$(dirname "${OUT_FILE}")"
fi

echo "Copying to ${OUT_FILE}..."
mv merged.mbtiles "${OUT_FILE}"
sync

echo
echo "Done. Point MBTILES_PATH at ${OUT_FILE} when you 'docker compose up'."
du -h "${OUT_FILE}"
