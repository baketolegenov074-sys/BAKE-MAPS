#!/usr/bin/env bash
set -Eeuo pipefail

BASE_URL="https://download.geofabrik.de/asia/kazakhstan"
DATA_DIR="${OSM_DATA_DIR:-data/osm}"
PBF_FILE="${DATA_DIR}/kazakhstan-latest.osm.pbf"
MD5_FILE="${PBF_FILE}.md5"
TMP_PBF="${PBF_FILE}.part"
TMP_MD5="${MD5_FILE}.part"

mkdir -p "$DATA_DIR"
command -v curl >/dev/null 2>&1 || { echo "curl is required" >&2; exit 1; }
command -v md5sum >/dev/null 2>&1 || { echo "md5sum is required" >&2; exit 1; }

echo "Downloading public Kazakhstan OSM extract metadata..."
curl --fail --location --retry 3 --output "$TMP_MD5" "${BASE_URL}/kazakhstan-latest.osm.pbf.md5"

echo "Downloading Kazakhstan OSM extract..."
curl --fail --location --retry 3 --output "$TMP_PBF" "${BASE_URL}/kazakhstan-latest.osm.pbf"

EXPECTED="$(awk '{print $1}' "$TMP_MD5")"
ACTUAL="$(md5sum "$TMP_PBF" | awk '{print $1}')"

if [[ -z "$EXPECTED" || "$EXPECTED" != "$ACTUAL" ]]; then
  echo "Checksum mismatch. The downloaded file was not accepted." >&2
  rm -f "$TMP_PBF"
  exit 1
fi

mv "$TMP_PBF" "$PBF_FILE"
mv "$TMP_MD5" "$MD5_FILE"

SHA256="$(sha256sum "$PBF_FILE" | awk '{print $1}')"
SIZE="$(du -h "$PBF_FILE" | awk '{print $1}')"
FETCHED_AT="$(date -u +'%Y-%m-%dT%H:%M:%SZ')"

cat > "${DATA_DIR}/manifest.txt" <<EOF
source=Geofabrik public Kazakhstan extract
source_url=${BASE_URL}/kazakhstan-latest.osm.pbf
fetched_at_utc=${FETCHED_AT}
file=kazakhstan-latest.osm.pbf
size=${SIZE}
geofabrik_md5=${EXPECTED}
local_sha256=${SHA256}
license=Open Database License (ODbL); retain attribution and comply with share-alike requirements
EOF

echo "Accepted Kazakhstan extract: $SIZE"
echo "SHA-256: $SHA256"
echo "Manifest: ${DATA_DIR}/manifest.txt"
