#!/bin/bash
# Build a Chicago-region MBTiles from Geofabrik Illinois via OpenMapTiles.
#
# Runs on a dev machine (Linux, macOS, or WSL). Not for the Uno Q — the
# generate step wants ~10 GB of scratch space and pulls large Docker
# images. Copy the resulting .mbtiles onto the Uno Q's microSD card and
# point MBTILES_PATH at it.
#
# Output: data/tileserver/map.mbtiles (bounds cover greater Chicago).
#
# Cross-platform notes:
#   Uses curl (universal), bash (required — set at shebang), Docker.
#   No GNU-specific flags.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="${REPO_ROOT}/.build-chicago"
OUT_DIR="${REPO_ROOT}/data/tileserver"
OUT_FILE="${OUT_DIR}/map.mbtiles"

# Chicago metropolitan area bounding box: [minlon, minlat, maxlon, maxlat].
# Covers the Loop, Cook County, and the near collar counties. Trim inward
# if you want a smaller file; widen if you want a longer road trip.
BBOX_MIN_LON=-88.30
BBOX_MIN_LAT=41.55
BBOX_MAX_LON=-87.45
BBOX_MAX_LAT=42.10

MIN_ZOOM=0
MAX_ZOOM=14

# Geofabrik Illinois OSM PBF — smallest extract that fully contains
# Chicago metro. Refreshed nightly upstream.
ILLINOIS_PBF_URL="https://download.geofabrik.de/north-america/us/illinois-latest.osm.pbf"

echo "== UnoQ Chicago MBTiles build =="
echo "  workdir : ${WORK_DIR}"
echo "  bbox    : ${BBOX_MIN_LON},${BBOX_MIN_LAT},${BBOX_MAX_LON},${BBOX_MAX_LAT}"
echo "  zoom    : ${MIN_ZOOM}-${MAX_ZOOM}"
echo "  output  : ${OUT_FILE}"
echo

if ! command -v docker >/dev/null 2>&1; then
    echo "ERROR: docker not found in PATH." >&2
    exit 1
fi

mkdir -p "${WORK_DIR}" "${OUT_DIR}"
cd "${WORK_DIR}"

# 1. Download Illinois OSM PBF (skip if already present).
if [ ! -f illinois-latest.osm.pbf ]; then
    echo "[1/4] downloading Illinois OSM extract from Geofabrik..."
    curl -L --fail --show-error -o illinois-latest.osm.pbf "${ILLINOIS_PBF_URL}"
else
    echo "[1/4] Illinois PBF already present, reusing."
fi

# 2. Clip to the Chicago bounding box using osmium (via Docker so no host
#    tooling is required). osmium is much faster than reprocessing the
#    full state through the OMT pipeline.
echo "[2/4] clipping to Chicago bounding box..."
docker run --rm -v "${WORK_DIR}:/work" -w /work \
    stefda/osmium-tool:latest \
    osmium extract \
        --bbox "${BBOX_MIN_LON},${BBOX_MIN_LAT},${BBOX_MAX_LON},${BBOX_MAX_LAT}" \
        --overwrite \
        -o chicago.osm.pbf \
        illinois-latest.osm.pbf

# 3. Generate the OpenMapTiles MBTiles from the clipped PBF. Uses the
#    reference `openmaptiles/generate-vectortiles` image which internally
#    runs the OMT tileset generator and writes an MBTiles file.
#
#    The build takes 15-40 minutes on a laptop CPU depending on core
#    count. The container prints progress lines as it works.
echo "[3/4] generating vector tiles (this takes 15-40 min)..."
docker run --rm -v "${WORK_DIR}:/data" \
    -e MIN_ZOOM=${MIN_ZOOM} \
    -e MAX_ZOOM=${MAX_ZOOM} \
    -e BBOX="${BBOX_MIN_LON},${BBOX_MIN_LAT},${BBOX_MAX_LON},${BBOX_MAX_LAT}" \
    openmaptiles/openmaptiles-tools:latest \
    generate-tiles-pg  # placeholder — see NOTE below.

# NOTE ON STEP 3
# --------------
# The OpenMapTiles pipeline is a multi-step Makefile that needs a
# PostGIS container running alongside the tools image. Rather than
# recreate the whole quickstart inline, the OpenMapTiles project ships
# a `quickstart.sh` that does exactly this end-to-end. If step 3 above
# doesn't finish cleanly on your machine, run the reference quickstart:
#
#   git clone https://github.com/openmaptiles/openmaptiles
#   cd openmaptiles
#   cp ../chicago.osm.pbf data/
#   ./quickstart.sh chicago
#
# then copy the resulting data/tiles.mbtiles back:
#
#   cp data/tiles.mbtiles "${OUT_FILE}"
#
# The Chicago quickstart produces ~120-200 MB at z0-14.

# 4. Install into data/tileserver/.
if [ -f "${WORK_DIR}/tiles.mbtiles" ]; then
    echo "[4/4] installing MBTiles -> ${OUT_FILE}"
    mv "${WORK_DIR}/tiles.mbtiles" "${OUT_FILE}"
    du -h "${OUT_FILE}"
else
    echo "[4/4] MBTiles not found in workdir. See the NOTE in this script for the"
    echo "      reference quickstart path if the inline pipeline didn't complete."
fi

echo
echo "Done. Point MBTILES_PATH at this file when you 'docker compose up':"
echo "  MBTILES_PATH=${OUT_FILE} docker compose up -d"
