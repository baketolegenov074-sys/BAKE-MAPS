CREATE EXTENSION IF NOT EXISTS postgis;
CREATE EXTENSION IF NOT EXISTS hstore;

CREATE SCHEMA IF NOT EXISTS osm_import;
CREATE SCHEMA IF NOT EXISTS bake_data;
CREATE SCHEMA IF NOT EXISTS address_search;
CREATE SCHEMA IF NOT EXISTS routing;
CREATE SCHEMA IF NOT EXISTS tile_build;

COMMENT ON SCHEMA osm_import IS
  'Imported OpenStreetMap source data. Preserve source attribution and import metadata.';
COMMENT ON SCHEMA bake_data IS
  'BAKE-owned corrections and additional map features. Never overwrite from OSM imports.';
COMMENT ON SCHEMA address_search IS
  'Derived address and place search indexes. Rebuildable from source data.';
COMMENT ON SCHEMA routing IS
  'Routing graph and routing-related derived data.';
COMMENT ON SCHEMA tile_build IS
  'Intermediate data used to build BAKE vector tiles.';
