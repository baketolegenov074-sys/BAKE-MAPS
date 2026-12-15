CREATE TABLE IF NOT EXISTS osm_import.import_runs (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  source_url TEXT NOT NULL,
  source_fetched_at_utc TIMESTAMPTZ NOT NULL,
  source_sha256 CHAR(64) NOT NULL,
  osm2pgsql_version TEXT NOT NULL,
  import_schema_version TEXT NOT NULL,
  imported_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

COMMENT ON TABLE osm_import.import_runs IS
  'BAKE MAPS provenance log for completed OSM imports; retained across osm2pgsql table rebuilds.';
