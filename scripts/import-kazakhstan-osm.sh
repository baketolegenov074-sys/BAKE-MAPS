#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${ROOT_DIR}/infra/.env"
PBF_FILE="${ROOT_DIR}/data/osm/kazakhstan-latest.osm.pbf"
STYLE_FILE="${ROOT_DIR}/import/osm2pgsql/bake.lua"
MANIFEST_FILE="${ROOT_DIR}/data/osm/manifest.txt"
REQUIRED_VERSION="2.3.1"

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "Missing infra/.env. Copy infra/.env.example and set credentials." >&2
  exit 1
fi
if [[ ! -s "${PBF_FILE}" || ! -f "${MANIFEST_FILE}" ]]; then
  echo "Missing verified Kazakhstan PBF or manifest. Run scripts/download-kazakhstan-osm.sh first." >&2
  exit 1
fi
if ! command -v osm2pgsql >/dev/null 2>&1; then
  echo "osm2pgsql ${REQUIRED_VERSION} must be installed on the import host." >&2
  exit 1
fi

ACTUAL_VERSION="$(osm2pgsql --version | sed -nE 's/.*osm2pgsql ([0-9]+\.[0-9]+\.[0-9]+).*/\1/p' | head -n1)"
if [[ "${ACTUAL_VERSION}" != "${REQUIRED_VERSION}" ]]; then
  echo "Expected osm2pgsql ${REQUIRED_VERSION}; found ${ACTUAL_VERSION:-unknown}." >&2
  exit 1
fi

set -a
# shellcheck disable=SC1090
source "${ENV_FILE}"
set +a

: "${POSTGRES_DB:?POSTGRES_DB is required}"
: "${POSTGRES_USER:?POSTGRES_USER is required}"
: "${POSTGRES_PASSWORD:?POSTGRES_PASSWORD is required}"

PBF_SHA256="$(sha256sum "${PBF_FILE}" | awk '{print $1}')"
if ! grep -Fq "local_sha256=${PBF_SHA256}" "${MANIFEST_FILE}"; then
  echo "PBF SHA-256 does not match the download manifest." >&2
  exit 1
fi

export PGPASSWORD="${POSTGRES_PASSWORD}"
DB_HOST="${POSTGRES_HOST:-127.0.0.1}"
DB_PORT="${POSTGRES_PORT:-5432}"

SCHEMA_EXISTS="$(psql "host=${DB_HOST} port=${DB_PORT} dbname=${POSTGRES_DB} user=${POSTGRES_USER}" \
  -v ON_ERROR_STOP=1 -Atc "SELECT EXISTS (SELECT 1 FROM information_schema.schemata WHERE schema_name = 'osm_import');")"
if [[ "${SCHEMA_EXISTS}" != "t" ]]; then
  echo "Required osm_import schema is missing. Initialize the PostGIS database first." >&2
  exit 1
fi

psql "host=${DB_HOST} port=${DB_PORT} dbname=${POSTGRES_DB} user=${POSTGRES_USER}" \
  -v ON_ERROR_STOP=1 -f "${ROOT_DIR}/infra/init/002-create-import-metadata.sql"

echo "Starting full Kazakhstan OSM import."
echo "Source SHA-256: ${PBF_SHA256}"
echo "osm2pgsql: ${ACTUAL_VERSION}"

osm2pgsql \
  --create \
  --slim \
  --output=flex \
  --style="${STYLE_FILE}" \
  --database="${POSTGRES_DB}" \
  --username="${POSTGRES_USER}" \
  --host="${DB_HOST}" \
  --port="${DB_PORT}" \
  -- \
  "${PBF_FILE}"

SOURCE_URL="$(sed -n 's/^source_url=//p' "${MANIFEST_FILE}" | head -n1)"
FETCHED_AT="$(sed -n 's/^fetched_at_utc=//p' "${MANIFEST_FILE}" | head -n1)"
if [[ -z "${SOURCE_URL}" || -z "${FETCHED_AT}" ]]; then
  echo "The OSM manifest is missing source_url or fetched_at_utc." >&2
  exit 1
fi

psql "host=${DB_HOST} port=${DB_PORT} dbname=${POSTGRES_DB} user=${POSTGRES_USER}" \
  -v ON_ERROR_STOP=1 \
  -v source_url="${SOURCE_URL}" \
  -v fetched_at="${FETCHED_AT}" \
  -v source_sha256="${PBF_SHA256}" \
  -v tool_version="${ACTUAL_VERSION}" \
  -v schema_version="1" <<'SQL'
INSERT INTO osm_import.import_runs
  (source_url, source_fetched_at_utc, source_sha256, osm2pgsql_version, import_schema_version)
VALUES
  (:'source_url', :'fetched_at', :'source_sha256', :'tool_version', :'schema_version');
SQL

unset PGPASSWORD
