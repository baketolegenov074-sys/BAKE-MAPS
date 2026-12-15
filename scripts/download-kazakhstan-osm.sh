#!/usr/bin/env bash
set -Eeuo pipefail

GEOfABRIK_BASE="https://download.geofabrik.de/asia/kazakhstan"
HF_BASE="https://huggingface.co/datasets/NoeFlandre/osm-geofabrik-raw-pbf-extracts/resolve/v1.3"
DATA_DIR="${OSM_DATA_DIR:-data/osm}"
PBF_FILE="${DATA_DIR}/kazakhstan-latest.osm.pbf"
TMP_PBF="${PBF_FILE}.part"
TMP_META="${DATA_DIR}/extracts.csv.part"

mkdir -p "$DATA_DIR"
command -v curl >/dev/null 2>&1 || { echo "curl is required" >&2; exit 1; }
command -v sha256sum >/dev/null 2>&1 || { echo "sha256sum is required" >&2; exit 1; }

SOURCE=""
SOURCE_URL=""
EXPECTED_SHA256=""
SNAPSHOT_DATE=""

echo "Trying current Geofabrik Kazakhstan extract..."
if curl --fail --location --retry 2 --connect-timeout 15 --output "$TMP_PBF" "${GEOfABRIK_BASE}/kazakhstan-latest.osm.pbf"; then
  SOURCE="Geofabrik current public extract"
  SOURCE_URL="${GEOfABRIK_BASE}/kazakhstan-latest.osm.pbf"
else
  rm -f "$TMP_PBF"
  echo "Geofabrik unavailable; using the pinned public OSM snapshot mirror..."
  curl --fail --location --retry 3 --connect-timeout 30 --output "$TMP_META" "${HF_BASE}/extracts.csv"
  read -r EXPECTED_SHA256 SNAPSHOT_DATE < <(python3 - "$TMP_META" <<'PY'
import csv, sys
with open(sys.argv[1], newline="", encoding="utf-8") as f:
    for row in csv.DictReader(f):
        if row.get("file") == "kazakhstan-latest.osm.pbf":
            print(row["sha256"], row["osm_timestamp"])
            break
    else:
        raise SystemExit("Kazakhstan extract is absent from the pinned mirror manifest")
PY
)
  curl --fail --location --retry 3 --connect-timeout 30 --output "$TMP_PBF" "${HF_BASE}/kazakhstan-latest.osm.pbf"
  SOURCE="Hugging Face mirror of unchanged Geofabrik extract"
  SOURCE_URL="${HF_BASE}/kazakhstan-latest.osm.pbf"
fi

ACTUAL_SHA256="$(sha256sum "$TMP_PBF" | awk '{print $1}')"
if [[ -n "$EXPECTED_SHA256" && "$EXPECTED_SHA256" != "$ACTUAL_SHA256" ]]; then
  echo "SHA-256 mismatch: mirror file rejected." >&2
  rm -f "$TMP_PBF"
  exit 1
fi

mv "$TMP_PBF" "$PBF_FILE"
rm -f "$TMP_META"
SHA256="$ACTUAL_SHA256"
SIZE="$(du -h "$PBF_FILE" | awk '{print $1}')"
FETCHED_AT="$(date -u +'%Y-%m-%dT%H:%M:%SZ')"

cat > "${DATA_DIR}/manifest.txt" <<EOF
source=$SOURCE
source_url=$SOURCE_URL
fetched_at_utc=$FETCHED_AT
osm_snapshot_timestamp=$SNAPSHOT_DATE
file=kazakhstan-latest.osm.pbf
size=$SIZE
sha256=$SHA256
local_sha256=$SHA256
checksum_validation=SHA-256 verified against pinned mirror manifest when mirror is used
license=Open Database License (ODbL); retain attribution and comply with share-alike requirements
attribution=© OpenStreetMap contributors
EOF

echo "Accepted Kazakhstan extract: $SIZE"
echo "Source: $SOURCE"
echo "SHA-256: $SHA256"
echo "Manifest: ${DATA_DIR}/manifest.txt"
