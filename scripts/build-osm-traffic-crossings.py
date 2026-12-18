#!/usr/bin/env python3
"""Extract nationwide OSM traffic signals and pedestrian crossings to app GeoJSON."""
import json
import os
from pathlib import Path

import osmium

PBF = Path("data/osm/kazakhstan-latest.osm.pbf")
OUTPUT = Path("data/import/osm-shymkent-traffic.geojson")
features = []
counts = {"traffic_signal_nodes": 0, "crossing_nodes": 0, "crossing_ways": 0}


def add_feature(osm_type, osm_id, feature_type, geometry, tags):
    features.append({
        "type": "Feature",
        "id": f"{osm_type}/{osm_id}/{feature_type}",
        "geometry": geometry,
        "properties": {
            "feature_type": feature_type,
            "osm_type": osm_type,
            "osm_id": int(osm_id),
            "name": tags.get("name", ""),
            "crossing": tags.get("crossing", ""),
            "crossing_signals": tags.get("crossing:signals", ""),
        },
    })


class TrafficHandler(osmium.SimpleHandler):
    def node(self, node):
        tags = dict(node.tags)
        if not node.location.valid():
            return
        point = {
            "type": "Point",
            "coordinates": [node.location.lon, node.location.lat],
        }
        if tags.get("highway") == "traffic_signals":
            add_feature("node", node.id, "traffic_signal", point, tags)
            counts["traffic_signal_nodes"] += 1
        if tags.get("highway") == "crossing":
            add_feature("node", node.id, "pedestrian_crossing", point, tags)
            counts["crossing_nodes"] += 1

    def way(self, way):
        tags = dict(way.tags)
        if tags.get("highway") != "footway" or tags.get("footway") != "crossing":
            return
        coordinates = [
            [node.location.lon, node.location.lat]
            for node in way.nodes
            if node.location.valid()
        ]
        if len(coordinates) < 2:
            return
        add_feature(
            "way",
            way.id,
            "pedestrian_crossing",
            {"type": "LineString", "coordinates": coordinates},
            tags,
        )
        counts["crossing_ways"] += 1


if not PBF.is_file():
    raise SystemExit(f"OSM extract not found: {PBF}")

handler = TrafficHandler()
handler.apply_file(str(PBF), locations=True, idx="sparse_mem_array")

OUTPUT.parent.mkdir(parents=True, exist_ok=True)
document = {
    "type": "FeatureCollection",
    "metadata": {
        "coverage": "Kazakhstan",
        "source": "Geofabrik Kazakhstan OSM PBF",
        "license": "ODbL-1.0",
        "attribution": "© OpenStreetMap contributors",
        "verification_status": "generated_from_kazakhstan_pbf",
        "counts": counts,
    },
    "features": features,
}
temporary = OUTPUT.with_suffix(".geojson.tmp")
temporary.write_text(
    json.dumps(document, ensure_ascii=False, separators=(",", ":")) + "\n",
    encoding="utf-8",
)
os.replace(temporary, OUTPUT)
print("NATIONWIDE_OSM_TRAFFIC_CROSSINGS:", json.dumps(counts, sort_keys=True))
print("FEATURES_TOTAL:", len(features))
print("OUTPUT_BYTES:", OUTPUT.stat().st_size)
if not features:
    raise SystemExit("No traffic signals or pedestrian crossings were found; refusing to replace the app data.")
