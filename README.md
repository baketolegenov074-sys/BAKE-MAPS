# BAKE MAPS

Independent map platform for all of Kazakhstan.

## Current foundation
- Flutter client with MapLibre rendering.
- Initial map screen centered on Kazakhstan.
- BAKE MAPS wordmark displayed inside the map screen.
- OpenStreetMap attribution.
- Kazakhstan OSM extract downloader with checksum verification.
- Local PostGIS development database with separate OSM and BAKE schemas.
- Separate architecture for address search, routing, tile hosting, and offline maps.
- Planetiler PMTiles generation runner for the Kazakhstan extract.
- Martin tile API configuration for self-hosted PMTiles and style files.
- First provisional BAKE MAPS vector style (palette remains subject to owner feedback).

## Temporary prototype map source
The app now includes an in-app import action for a locally stored `kazakhstan.pmtiles` file. On Android, extract the downloaded ZIP first, open BAKE MAPS, and select the `.pmtiles` file. The app copies it into its private storage and loads the bundled BAKE vector style. The public demo style remains the fallback until a local archive is imported.

## Geodata and vector tiles
- [Kazakhstan OSM import pipeline](docs/GEODATA_PIPELINE.md)
- [Vector tile generation and serving](docs/VECTOR_TILES.md)

Downloaded extracts, generated tile archives, local database credentials, and manifests are excluded from Git.

## Development rules
- Active branch: `bake-maps-dev`
- Main branch remains the baseline.
- Do not modify BAKE TAXI, BAKE-NAVIGATOR, or the existing Bake repository.
- Do not run GitHub Actions or builds without separate approval.

## Project documentation
- [Architecture](docs/ARCHITECTURE.md)
- [Roadmap](docs/ROADMAP.md)
- [Map client](docs/MAP_CLIENT.md)
- [OSM data policy](docs/OSM_DATA_POLICY.md)
- [Geodata pipeline](docs/GEODATA_PIPELINE.md)
