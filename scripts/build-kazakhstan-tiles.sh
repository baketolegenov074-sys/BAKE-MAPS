#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PBF_FILE="${ROOT_DIR}/data/osm/kazakhstan-latest.osm.pbf"
MANIFEST_FILE="${ROOT_DIR}/data/osm/manifest.txt"
OUTPUT_DIR="${ROOT_DIR}/data/tiles"
OUTPUT_FILE="${OUTPUT_DIR}/kazakhstan.pmtiles"

PLANETILER_IMAGE="${PLANETILER_IMAGE:-ghcr.io/onthegomap/planetiler:0.11.2}"
PLANETILER_MEMORY="${PLANETILER_MEMORY:-4g}"
CONTAINER_MEMORY="${PLANETILER_CONTAINER_MEMORY:-8g}"
MIN_ZOOM="${MIN_ZOOM:-0}"
MAX_ZOOM="${MAX_ZOOM:-15}"

if ! command -v docker >/dev/null 2>&1; then
  echo "Docker is required to run the pinned Planetiler image." >&2
  exit 1
fi
if [[ ! -s "${PBF_FILE}" || ! -f "${MANIFEST_FILE}" ]]; then
  echo "Verified Kazakhstan PBF and manifest are required. Run scripts/download-kazakhstan-osm.sh first." >&2
  exit 1
fi

PBF_SHA256="$(sha256sum "${PBF_FILE}" | awk '{print $1}')"
if ! grep -Fq "local_sha256=${PBF_SHA256}" "${MANIFEST_FILE}"; then
  echo "PBF SHA-256 does not match the download manifest." >&2
  exit 1
fi

mkdir -p "${OUTPUT_DIR}"
if [[ -e "${OUTPUT_FILE}" ]]; then
  echo "Output already exists: ${OUTPUT_FILE}" >&2
  echo "Move it aside or remove it explicitly before rebuilding." >&2
  exit 1
fi

echo "Generating Kazakhstan vector tiles with ${PLANETILER_IMAGE}"
echo "Input SHA-256: ${PBF_SHA256}"
echo "Zoom range: ${MIN_ZOOM}-${MAX_ZOOM}"
echo "Output: ${OUTPUT_FILE}"

docker run --rm \
  --memory="${CONTAINER_MEMORY}" \
  -e "JAVA_TOOL_OPTIONS=-Xmx${PLANETILER_MEMORY}" \
  -v "${ROOT_DIR}/data:/data" \
  "${PLANETILER_IMAGE}" \
  --osm-path=/data/osm/kazakhstan-latest.osm.pbf \
  --output=/data/tiles/kazakhstan.pmtiles \
  --minzoom="${MIN_ZOOM}" \
  --maxzoom="${MAX_ZOOM}"

if [[ ! -s "${OUTPUT_FILE}" ]]; then
  echo "Planetiler returned without creating a non-empty PMTiles archive." >&2
  exit 1
fi

BUILD_SHA256="$(sha256sum "${OUTPUT_FILE}" | awk '{print $1}')"
BUILD_SIZE="$(du -h "${OUTPUT_FILE}" | awk '{print $1}')"
BUILT_AT="$(date -u +'%Y-%m-%dT%H:%M:%SZ')"
cat > "${OUTPUT_DIR}/kazakhstan.manifest.txt" <<EOF
source_pbf=kazakhstan-latest.osm.pbf
source_sha256=${PBF_SHA256}
generator=Planetiler
generator_image=${PLANETILER_IMAGE}
profile=OpenMapTiles
tile_format=PMTiles
min_zoom=${MIN_ZOOM}
max_zoom=${MAX_ZOOM}
built_at_utc=${BUILT_AT}
archive_size=${BUILD_SIZE}
archive_sha256=${BUILD_SHA256}
attribution=© OpenStreetMap contributors; © OpenMapTiles
EOF

echo "PMTiles archive created: ${OUTPUT_FILE} (${BUILD_SIZE})"
echo "Build manifest: ${OUTPUT_DIR}/kazakhstan.manifest.txt"
