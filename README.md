# BAKE MAPS

Independent map platform for all of Kazakhstan.

## Current foundation
- Flutter client with MapLibre rendering.
- Initial map screen centered on Kazakhstan.
- BAKE MAPS wordmark displayed inside the map screen.
- OpenStreetMap attribution.
- Separate architecture for OSM data, BAKE-owned corrections, search, routing, tile hosting, and offline maps.

## Temporary prototype source
The first screen currently uses the public MapLibre demo style only to bring up the map client. This is a development placeholder, not a production tile dependency. It will be replaced by BAKE-hosted vector tiles and the BAKE map style.

## Development
- Active branch: `bake-maps-dev`
- Main branch remains the baseline.
- Do not modify BAKE TAXI, BAKE-NAVIGATOR, or the existing Bake repository.
- Do not run GitHub Actions or builds without separate approval.

See [architecture](docs/ARCHITECTURE.md), [roadmap](docs/ROADMAP.md), and [map client](docs/MAP_CLIENT.md).
