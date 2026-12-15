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

## Flex import profile

The import profile is `import/osm2pgsql/bake.lua`. It separates source objects into:
- `osm_import.roads` — OSM ways with `highway`.
- `osm_import.buildings` — buildings and address-bearing polygons.
- `osm_import.address_points` — address-bearing OSM nodes.
- `osm_import.pois` — common amenity, shop, tourism, leisure and service features.
- `osm_import.landuse` — landuse, natural and riverbank polygons.

Original OSM tags are retained as JSONB, along with OSM object type/ID, name and geometry. This is a source import, not a normalized address index. Relations are processed where osm2pgsql can provide polygon geometry; incomplete or invalid geometries are not fabricated.

The runner is `scripts/import-kazakhstan-osm.sh`. After a successful import it appends the source URL, source timestamp, PBF SHA-256, tool version and import schema version to `osm_import.import_runs` (created by `infra/init/002-create-import-metadata.sql`). This provenance table is separate from osm2pgsql-managed tables and survives their rebuilds. It:
1. Requires the downloaded PBF and manifest.
2. verifies the local SHA-256 against the manifest.
3. requires osm2pgsql **2.3.1** and refuses other versions.
4. reads database credentials from `infra/.env`.
5. runs a full flex import into the dedicated `osm_import` schema.

Install osm2pgsql 2.3.1 and the PostgreSQL client on the import host before running. Start PostGIS separately using the commands above. The import is a large, resource-intensive operation and is not run automatically by this repository change.

Run from the repository root only after reviewing database capacity and confirming the PBF is present:

```bash
bash scripts/import-kazakhstan-osm.sh
```

A full `--create` import replaces the osm2pgsql-managed tables in `osm_import`; it does not write to `bake_data`, `address_search`, `routing`, or `tile_build`. Do not run it against a database containing manually maintained tables in `osm_import`.

## Attribution and licensing

OpenStreetMap data is © OpenStreetMap contributors and is available under the Open Database License (ODbL). BAKE MAPS must provide visible attribution and meet ODbL obligations for derivative databases and publicly used adapted databases. Keep provenance for every imported dataset and separate independently created BAKE data. Review the OSM Foundation attribution and ODbL guidance before public deployment.

## Current boundary

This stage adds a reproducible source download and an explicit flex import profile. It does not download the PBF, start Docker, run an import, deploy a public server, publish tiles, or start GitHub Actions.
