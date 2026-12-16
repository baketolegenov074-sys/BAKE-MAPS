#!/usr/bin/env python3
"""Export Shymkent traffic infrastructure from OpenStreetMap to reviewable GeoJSON.

No database writes are performed. Every feature remains needs_review.
Requires Python 3.10+ and network access to an Overpass API instance.
"""
from __future__ import annotations

import argparse
import json
import time
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

OVERPASS_ENDPOINTS = (
    "https://overpass-api.de/api/interpreter",
    "https://overpass.kumi.systems/api/interpreter",
)

QUERY = r"""
[out:json][timeout:180];
area["name"="Шымкент"]["boundary"="administrative"]->.city;
(
  node(area.city)["highway"="traffic_signals"];
  node(area.city)["highway"="crossing"];
  node(area.city)["crossing"];
  node(area.city)["crossing:markings"];
  way(area.city)["highway"="crossing"];
  way(area.city)["footway"="crossing"];
  way(area.city)["lanes"];
  way(area.city)["turn:lanes"];
  way(area.city)["turn:lanes:forward"];
  way(area.city)["turn:lanes:backward"];
  way(area.city)["lane_markings"];
  way(area.city)["road_marking"];
);
out center geom;
"""


def request_overpass() -> dict:
    body = urllib.parse.urlencode({"data": QUERY}).encode()
    errors = []
    for endpoint in OVERPASS_ENDPOINTS:
        req = urllib.request.Request(
            endpoint, data=body,
            headers={"User-Agent": "BAKE-MAPS-data-import/0.1 (review-only)"},
        )
        try:
            with urllib.request.urlopen(req, timeout=210) as response:
                return json.load(response)
        except Exception as exc:
            errors.append(f"{endpoint}: {exc}")
            time.sleep(2)
    raise RuntimeError("All Overpass endpoints failed: " + " | ".join(errors))


def geometry(element: dict):
    kind = element.get("type")
    if kind == "node":
        return {"type": "Point", "coordinates": [element["lon"], element["lat"]]}
    points = element.get("geometry") or []
    if len(points) < 2:
        center = element.get("center")
        if center:
            return {"type": "Point", "coordinates": [center["lon"], center["lat"]]}
        return None
    return {"type": "LineString", "coordinates": [[p["lon"], p["lat"]] for p in points]}


def classify(tags: dict) -> str:
    if tags.get("highway") == "traffic_signals":
        return "traffic_signal"
    if tags.get("highway") == "crossing" or tags.get("footway") == "crossing" or "crossing" in tags:
        return "pedestrian_crossing"
    return "road_lane_or_marking_metadata"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", default="data/import/osm-shymkent-traffic.geojson")
    args = parser.parse_args()

    payload = request_overpass()
    timestamp = datetime.now(timezone.utc).isoformat()
    features = []
    skipped = 0

    for element in payload.get("elements", []):
        geom = geometry(element)
        if geom is None:
            skipped += 1
            continue
        tags = element.get("tags", {})
        osm_type = element["type"]
        osm_id = element["id"]
        features.append({
            "type": "Feature",
            "id": f"osm:{osm_type}/{osm_id}",
            "geometry": geom,
            "properties": {
                "feature_type": classify(tags),
                "source_kind": "osm",
                "source_ref": f"{osm_type}/{osm_id}",
                "source_dataset": "OpenStreetMap via Overpass API",
                "source_license": "ODbL-1.0",
                "source_url": f"https://www.openstreetmap.org/{osm_type}/{osm_id}",
                "retrieved_at": timestamp,
                "verification_status": "needs_review",
                "tags": tags,
            },
        })

    collection = {
        "type": "FeatureCollection",
        "name": "BAKE MAPS — Shymkent OSM traffic review",
        "metadata": {
            "source": "OpenStreetMap contributors",
            "license": "ODbL-1.0",
            "attribution": "© OpenStreetMap contributors",
            "retrieved_at": timestamp,
            "query_scope": "OSM administrative area named Шымкент",
            "verification_status": "needs_review",
            "note": "Review-only export. Not production data; no database or map changes.",
            "osm_base_timestamp": payload.get("osm3s", {}).get("timestamp_osm_base"),
            "feature_count": len(features),
            "skipped_without_geometry": skipped,
        },
        "features": features,
    }

    output = Path(args.output)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(collection, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"Wrote {len(features)} features to {output}; skipped {skipped}.")


if __name__ == "__main__":
    main()
