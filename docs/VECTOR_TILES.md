# BAKE MAPS — vector tile pipeline

## Chosen components

- **Planetiler 0.11.2** — pinned OSM-to-vector-tile generator.
- **OpenMapTiles schema** — initial interoperable layer model; the BAKE style remains independently designed.
- **PMTiles** — compact, immutable archive for regional/country datasets.
- **Martin 2.1.0** — self-hosted tile API for local PMTiles archives.
- **MapLibre** — client renderer; style and data are kept separate.

Planetiler's default profile is OpenMapTiles. This gives the first map a broad base of roads, water, land cover, buildings, boundaries, places and POIs. Because the schema is OpenMapTiles-derived, public map attribution must credit both OpenStreetMap contributors and OpenMapTiles. Review the applicable schema/license terms before deployment.

## Build Kazakhstan archive

Prerequisites:
- Verified `data/osm/kazakhstan-latest.osm.pbf` and `data/osm/manifest.txt`.
- Docker with enough memory and free SSD space.
- The runner pins `ghcr.io/onthegomap/planetiler:0.11.2`.

From repository root:

```bash
bash scripts/build-kazakhstan-tiles.sh
```

Defaults:
- Output: `data/tiles/kazakhstan.pmtiles`
- Zoom range: 0–15
- Planetiler JVM heap: 4 GB
- Container memory limit: 8 GB

Override with environment variables, for example:

```bash
PLANETILER_MEMORY=6g PLANETILER_CONTAINER_MEMORY=10g MAX_ZOOM=16 bash scripts/build-kazakhstan-tiles.sh
```

The runner verifies the PBF SHA-256 against the downloader manifest and refuses to overwrite an existing archive. It does not download or replace the Kazakhstan OSM PBF. Planetiler may download the small auxiliary Natural Earth and water datasets required by its default OpenMapTiles profile; the Kazakhstan PBF itself is always read from the locally verified file. The build requires additional temporary disk space; check available storage before a full-country run. The archive is generated locally and is never committed to Git.

## Serve the archive locally

The `martin` service in `infra/docker-compose.yml` mounts `data/tiles` read-only and serves PMTiles on port 3000. After generating the archive:

```bash
docker compose -f infra/docker-compose.yml up -d martin
```

Martin discovers `kazakhstan.pmtiles` from the mounted directory and exposes the source as `/kazakhstan`. The TileJSON endpoint is `http://localhost:3000/kazakhstan`.

## BAKE MAPS style

The first provisional style is `styles/bake-maps.json`. It is deliberately a restrained neutral draft so the rendering pipeline can be connected before the final visual design is chosen. Road hierarchy, background, water, land use and buildings are separated into independent style layers. The final colors, road emphasis, label typography, POI symbols and night theme will be refined from the owner's feedback.

The style currently points at the local Martin endpoint. It is a development preview, not a public production URL. Production deployment must use BAKE-controlled HTTPS tile hosting and local/packaged font and sprite assets.

## Limits of this stage

- No PMTiles archive has been generated.
- No tile server has been started.
- The draft style has not been rendered or visually tested.
- Address search and routing are separate pipelines; vector tiles do not replace either one.
