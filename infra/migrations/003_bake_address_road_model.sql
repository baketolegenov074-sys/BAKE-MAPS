-- BAKE MAPS migration 003: canonical address and road data model.
-- Apply manually after reviewing the target PostGIS database.
-- This file does not import OSM data or populate BAKE tables.

BEGIN;

CREATE TABLE IF NOT EXISTS bake_data.addresses (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  country_code CHAR(2) NOT NULL DEFAULT 'KZ',
  region_name TEXT,
  city_name TEXT NOT NULL,
  district_name TEXT,
  locality_name TEXT,
  street_name TEXT,
  street_names JSONB NOT NULL DEFAULT '{}'::jsonb,
  house_number TEXT NOT NULL,
  building_part TEXT,
  postal_code TEXT,
  address_label TEXT,
  location GEOMETRY(Point, 4326) NOT NULL,
  building_geom GEOMETRY(MultiPolygon, 4326),
  source_kind TEXT NOT NULL CHECK (source_kind IN ('osm','field_survey','official','user_report','other')),
  source_ref TEXT,
  source_dataset TEXT,
  source_license TEXT,
  source_observed_at TIMESTAMPTZ,
  verification_status TEXT NOT NULL DEFAULT 'needs_review'
    CHECK (verification_status IN ('imported','needs_review','verified','rejected','superseded')),
  confidence NUMERIC(4,3) CHECK (confidence IS NULL OR confidence BETWEEN 0 AND 1),
  verified_at TIMESTAMPTZ,
  verification_note TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (jsonb_typeof(street_names) = 'object')
);

CREATE INDEX IF NOT EXISTS addresses_location_gix
  ON bake_data.addresses USING GIST (location);
CREATE INDEX IF NOT EXISTS addresses_building_gix
  ON bake_data.addresses USING GIST (building_geom);
CREATE INDEX IF NOT EXISTS addresses_city_house_idx
  ON bake_data.addresses (city_name, house_number);
CREATE INDEX IF NOT EXISTS addresses_names_gin
  ON bake_data.addresses USING GIN (street_names);
CREATE INDEX IF NOT EXISTS addresses_status_idx
  ON bake_data.addresses (verification_status);

CREATE TABLE IF NOT EXISTS bake_data.building_entrances (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  address_id BIGINT NOT NULL REFERENCES bake_data.addresses(id) ON DELETE CASCADE,
  entrance_label TEXT,
  entrance_type TEXT NOT NULL DEFAULT 'unknown'
    CHECK (entrance_type IN ('pedestrian','vehicle','service','courtyard','unknown')),
  location GEOMETRY(Point, 4326) NOT NULL,
  access_note TEXT,
  source_kind TEXT NOT NULL CHECK (source_kind IN ('osm','field_survey','official','user_report','other')),
  source_ref TEXT,
  verification_status TEXT NOT NULL DEFAULT 'needs_review'
    CHECK (verification_status IN ('imported','needs_review','verified','rejected','superseded')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS building_entrances_location_gix
  ON bake_data.building_entrances USING GIST (location);
CREATE INDEX IF NOT EXISTS building_entrances_address_idx
  ON bake_data.building_entrances (address_id);

CREATE TABLE IF NOT EXISTS bake_data.road_segments (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  road_name TEXT,
  road_names JSONB NOT NULL DEFAULT '{}'::jsonb,
  road_class TEXT NOT NULL,
  geom GEOMETRY(LineString, 4326) NOT NULL,
  oneway TEXT NOT NULL DEFAULT 'unknown'
    CHECK (oneway IN ('yes','no','-1','unknown')),
  access_rules JSONB NOT NULL DEFAULT '{}'::jsonb,
  surface TEXT,
  max_speed_kph SMALLINT CHECK (max_speed_kph IS NULL OR max_speed_kph BETWEEN 1 AND 200),
  seasonal BOOLEAN NOT NULL DEFAULT FALSE,
  source_kind TEXT NOT NULL CHECK (source_kind IN ('osm','field_survey','official','user_report','other')),
  source_ref TEXT,
  source_dataset TEXT,
  source_license TEXT,
  verification_status TEXT NOT NULL DEFAULT 'needs_review'
    CHECK (verification_status IN ('imported','needs_review','verified','rejected','superseded')),
  verified_at TIMESTAMPTZ,
  verification_note TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (jsonb_typeof(road_names) = 'object'),
  CHECK (jsonb_typeof(access_rules) = 'object')
);
CREATE INDEX IF NOT EXISTS road_segments_geom_gix
  ON bake_data.road_segments USING GIST (geom);
CREATE INDEX IF NOT EXISTS road_segments_class_idx
  ON bake_data.road_segments (road_class);
CREATE INDEX IF NOT EXISTS road_segments_status_idx
  ON bake_data.road_segments (verification_status);

CREATE TABLE IF NOT EXISTS bake_data.road_access_restrictions (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  road_segment_id BIGINT NOT NULL REFERENCES bake_data.road_segments(id) ON DELETE CASCADE,
  restriction_type TEXT NOT NULL
    CHECK (restriction_type IN ('no_entry','no_turn','height_limit','weight_limit','width_limit','closure','private','other')),
  applies_to JSONB NOT NULL DEFAULT '{}'::jsonb,
  restriction_value NUMERIC,
  valid_from TIMESTAMPTZ,
  valid_until TIMESTAMPTZ,
  description TEXT,
  source_kind TEXT NOT NULL CHECK (source_kind IN ('osm','field_survey','official','user_report','other')),
  source_ref TEXT,
  verification_status TEXT NOT NULL DEFAULT 'needs_review'
    CHECK (verification_status IN ('imported','needs_review','verified','rejected','superseded')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (jsonb_typeof(applies_to) = 'object'),
  CHECK (valid_until IS NULL OR valid_from IS NULL OR valid_until > valid_from)
);
CREATE INDEX IF NOT EXISTS road_restrictions_segment_idx
  ON bake_data.road_access_restrictions (road_segment_id);
CREATE INDEX IF NOT EXISTS road_restrictions_validity_idx
  ON bake_data.road_access_restrictions (valid_from, valid_until);

CREATE TABLE IF NOT EXISTS bake_data.change_log (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  entity_type TEXT NOT NULL CHECK (entity_type IN ('address','entrance','road_segment','road_restriction')),
  entity_id BIGINT NOT NULL,
  action TEXT NOT NULL CHECK (action IN ('created','updated','verified','rejected','superseded')),
  changed_by TEXT,
  change_reason TEXT NOT NULL,
  before_data JSONB,
  after_data JSONB,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS bake_change_log_entity_idx
  ON bake_data.change_log (entity_type, entity_id, created_at DESC);

COMMENT ON TABLE bake_data.addresses IS
  'Canonical BAKE address records; preserve source provenance and verification status.';
COMMENT ON TABLE bake_data.building_entrances IS
  'Verified or pending building entrances and vehicle access points; never infer from building centroid.';
COMMENT ON TABLE bake_data.road_segments IS
  'BAKE road network segments with direction, access, provenance and verification status.';
COMMENT ON TABLE bake_data.road_access_restrictions IS
  'Time-aware restrictions attached to road segments; only verified restrictions should affect production routing.';
COMMENT ON TABLE bake_data.change_log IS
  'Audit history for BAKE-owned address and road corrections.';

COMMIT;
