# Kazakhstan OSM data pipeline

## Source
Use the public Geofabrik Kazakhstan extract:

- Index: https://download.geofabrik.de/asia/kazakhstan/
- PBF: https://download.geofabrik.de/asia/kazakhstan-latest.osm.pbf
- Checksum: https://download.geofabrik.de/asia/kazakhstan-latest.osm.pbf.md5

The public extract excludes contributor usernames, user IDs, and changeset IDs. Do not use Geofabrik's internal extracts for this project.

## Download and verify

From the repository root:

```bash
bash scripts/download-kazakhstan-osm.sh
```

The script downloads the PBF and Geofabrik MD5 file, rejects a checksum mismatch, calculates a local SHA-256, and writes `data/osm/manifest.txt`. The PBF and manifest are local working data and are not committed to Git.

## Local PostGIS

```bash
cd infra
cp .env.example .env
# Set a unique database password in .env before starting.
docker compose up -d
```

The database initializes separate schemas:
- `osm_import` — imported OSM source data.
- `bake_data` — BAKE-owned edits and additional features.
- `address_search` — rebuildable search indexes.
- `routing` — routing graph and derived data.
- `tile_build` — intermediate tile-generation data.

Do not put BAKE-owned corrections into OSM import tables. Re-importing OSM must never erase BAKE data.

## Import stage

The extract is not yet imported automatically. The next implementation step is a version-pinned osm2pgsql flex import profile, with explicit tables and tag mappings for roads, buildings, address points, landuse, and POIs. Import must be repeatable and record source URL, timestamp, extract checksum, tool version, and schema version.

## Attribution and licensing

OpenStreetMap data is © OpenStreetMap contributors and is available under the Open Database License (ODbL). BAKE MAPS must provide visible attribution and meet ODbL obligations for derivative databases and publicly used adapted databases. Keep provenance for every imported dataset and separate independently created BAKE data. Review the OSM Foundation attribution and ODbL guidance before public deployment.

## Current boundary

This stage only adds a reproducible source download and local database foundation. It does not deploy a public server, publish tiles, run an import, or start GitHub Actions.
