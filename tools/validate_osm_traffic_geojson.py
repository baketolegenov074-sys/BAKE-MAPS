#!/usr/bin/env python3
"""Validate a BAKE MAPS review-only OSM GeoJSON export before any import."""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

ALLOWED_TYPES = {
    "traffic_signal",
    "pedestrian_crossing",
    "road_lane_or_marking_metadata",
}
ALLOWED_GEOMETRIES = {"Point", "LineString", "MultiLineString"}
ALLOWED_STATUSES = {"needs_review"}
ALLOWED_LICENSES = {"ODbL-1.0"}


def fail(message: str, errors: list[str]) -> None:
    errors.append(message)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("file", nargs="?", default="data/import/osm-shymkent-traffic.geojson")
    args = parser.parse_args()
    path = Path(args.file)
    errors: list[str] = []

    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except Exception as exc:
        print(f"ERROR: cannot read GeoJSON: {exc}")
        return 2

    if data.get("type") != "FeatureCollection":
        fail("Root type must be FeatureCollection", errors)
    metadata = data.get("metadata") or {}
    if metadata.get("license") not in ALLOWED_LICENSES:
        fail("Missing or unsupported OSM license metadata", errors)
    if "© OpenStreetMap contributors" not in metadata.get("attribution", ""):
        fail("Missing OSM attribution", errors)
    if metadata.get("verification_status") != "needs_review":
        fail("Dataset must remain needs_review", errors)

    features = data.get("features")
    if not isinstance(features, list) or not features:
        fail("Feature collection is empty or invalid", errors)
        features = []

    seen: set[str] = set()
    for index, feature in enumerate(features):
        props = feature.get("properties") or {}
        fid = str(feature.get("id") or "")
        if not fid.startswith("osm:") or fid in seen:
            fail(f"Feature {index}: missing/duplicate OSM feature id", errors)
        seen.add(fid)
        if props.get("source_kind") != "osm":
            fail(f"Feature {index}: source_kind must be osm", errors)
        if props.get("verification_status") not in ALLOWED_STATUSES:
            fail(f"Feature {index}: unsafe verification status", errors)
        if props.get("source_license") not in ALLOWED_LICENSES:
            fail(f"Feature {index}: missing ODbL source license", errors)
        if props.get("feature_type") not in ALLOWED_TYPES:
            fail(f"Feature {index}: unknown feature_type", errors)
        if not props.get("source_ref") or not props.get("source_url"):
            fail(f"Feature {index}: missing source reference", errors)

        geom = feature.get("geometry") or {}
        if geom.get("type") not in ALLOWED_GEOMETRIES:
            fail(f"Feature {index}: unsupported geometry", errors)
            continue
        coords = geom.get("coordinates")
        points = [coords] if geom.get("type") == "Point" else coords
        if not isinstance(points, list) or not points:
            fail(f"Feature {index}: empty coordinates", errors)
            continue
        for point in points:
            if not isinstance(point, list) or len(point) < 2:
                fail(f"Feature {index}: malformed coordinate", errors)
                break
            lon, lat = point[0], point[1]
            if not isinstance(lon, (int, float)) or not isinstance(lat, (int, float)):
                fail(f"Feature {index}: non-numeric coordinate", errors)
                break
            if not (-180 <= lon <= 180 and -90 <= lat <= 90):
                fail(f"Feature {index}: coordinate outside WGS84 bounds", errors)
                break

    if errors:
        print(f"FAILED: {len(errors)} validation issue(s)")
        for error in errors[:100]:
            print(f"- {error}")
        return 1

    print(f"OK: {len(features)} features; OSM attribution and ODbL present; all records remain needs_review.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
