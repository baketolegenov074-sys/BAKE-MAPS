-- BAKE MAPS migration 004: traffic controls, pedestrian crossings and road markings.
-- Additive only. Does not import external data or modify the Flutter map.
-- Review and apply manually to the target PostGIS database.

BEGIN;

CREATE SCHEMA IF NOT EXISTS bake_data;

CREATE TABLE IF NOT EXISTS bake_data.traffic_signals (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  signal_type TEXT NOT NULL DEFAULT 'traffic_signals',
  name TEXT,
  direction TEXT,
  intersection_name TEXT,
  location GEOMETRY(Point, 4326) NOT NULL,
  source_kind TEXT NOT NULL CHECK (source_kind IN ('osm','official','field_survey','user_report','other')),
  source_ref TEXT,
  source_dataset TEXT,
  source_license TEXT,
  source_url TEXT,
  source_observed_at TIMESTAMPTZ,
  verification_status TEXT NOT NULL DEFAULT 'needs_review'
    CHECK (verification_status IN ('imported','needs_review','verified','rejected','superseded')),
  confidence NUMERIC(4,3) CHECK (confidence IS NULL OR confidence BETWEEN 0 AND 1),
  verification_note TEXT,
  verified_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS traffic_signals_location_gix
  ON bake_data.traffic_signals USING GIST (location);
CREATE INDEX IF NOT EXISTS traffic_signals_status_idx
  ON bake_data.traffic_signals (verification_status);

CREATE TABLE IF NOT EXISTS bake_data.pedestrian_crossings (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  crossing_type TEXT NOT NULL DEFAULT 'unmarked',
  signalized BOOLEAN,
  tactile_paving BOOLEAN,
  surface TEXT,
  location GEOMETRY(Geometry, 4326) NOT NULL,
  source_kind TEXT NOT NULL CHECK (source_kind IN ('osm','official','field_survey','user_report','other')),
  source_ref TEXT,
  source_dataset TEXT,
  source_license TEXT,
  source_url TEXT,
  source_observed_at TIMESTAMPTZ,
  verification_status TEXT NOT NULL DEFAULT 'needs_review'
    CHECK (verification_status IN ('imported','needs_review','verified','rejected','superseded')),
  confidence NUMERIC(4,3) CHECK (confidence IS NULL OR confidence BETWEEN 0 AND 1),
  verification_note TEXT,
  verified_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (GeometryType(location) IN ('POINT','LINESTRING','MULTILINESTRING'))
);
CREATE INDEX IF NOT EXISTS pedestrian_crossings_location_gix
  ON bake_data.pedestrian_crossings USING GIST (location);
CREATE INDEX IF NOT EXISTS pedestrian_crossings_status_idx
  ON bake_data.pedestrian_crossings (verification_status);

CREATE TABLE IF NOT EXISTS bake_data.road_markings (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  marking_type TEXT NOT NULL,
  road_segment_id BIGINT REFERENCES bake_data.road_segments(id) ON DELETE SET NULL,
  lane_number SMALLINT CHECK (lane_number IS NULL OR lane_number > 0),
  direction TEXT,
  geom GEOMETRY(Geometry, 4326) NOT NULL,
  source_kind TEXT NOT NULL CHECK (source_kind IN ('osm','official','field_survey','user_report','other')),
  source_ref TEXT,
  source_dataset TEXT,
  source_license TEXT,
  source_url TEXT,
  source_observed_at TIMESTAMPTZ,
  verification_status TEXT NOT NULL DEFAULT 'needs_review'
    CHECK (verification_status IN ('imported','needs_review','verified','rejected','superseded')),
  confidence NUMERIC(4,3) CHECK (confidence IS NULL OR confidence BETWEEN 0 AND 1),
  verification_note TEXT,
  verified_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (GeometryType(geom) IN ('POINT','LINESTRING','MULTILINESTRING','POLYGON','MULTIPOLYGON'))
);
CREATE INDEX IF NOT EXISTS road_markings_geom_gix
  ON bake_data.road_markings USING GIST (geom);
CREATE INDEX IF NOT EXISTS road_markings_segment_idx
  ON bake_data.road_markings (road_segment_id);
CREATE INDEX IF NOT EXISTS road_markings_status_idx
  ON bake_data.road_markings (verification_status);

COMMIT;
