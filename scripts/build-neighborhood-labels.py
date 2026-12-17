#!/usr/bin/env python3
"""Create nationwide point labels from named OSM neighbourhood polygons."""
import json
import sys
from pathlib import Path

import osmium
from shapely import wkb
from shapely.geometry import mapping

source = Path("data/osm/kazakhstan-latest.osm.pbf")
target = Path("data/import/osm-neighborhood-labels.geojson")
wanted = {"neighbourhood", "quarter", "suburb"}
factory = osmium.geom.WKBFactory()
features = []
seen = set()

for obj in osmium.FileProcessor(str(source)).with_areas():
    if not obj.is_area():
        continue
    tags = obj.tags
    place = tags.get("place", "")
    if place not in wanted:
        continue
    names = {key: tags.get(key) for key in
             ("name", "name:ru", "name:kk", "name:en", "name:latin")}
    if not any(names.values()):
        continue
    identity = (obj.from_way(), obj.orig_id())
    if identity in seen:
        continue
    try:
        polygon = wkb.loads(factory.create_multipolygon(obj), hex=True)
        if polygon.is_empty or not polygon.is_valid:
            polygon = polygon.buffer(0)
        point = polygon.representative_point()
        if point.is_empty:
            continue
    except Exception as exc:
        print(f"Skipping invalid area {identity}: {exc}", file=sys.stderr)
        continue
    properties = {key: value for key, value in names.items() if value}
    properties["class"] = place
    properties["osm_id"] = f"{'way' if obj.from_way() else 'relation'}/{obj.orig_id()}"
    features.append({
        "type": "Feature",
        "properties": properties,
        "geometry": mapping(point),
    })
    seen.add(identity)

if not features:
    raise SystemExit("No named OSM neighbourhood polygons were extracted; refusing empty output.")

target.parent.mkdir(parents=True, exist_ok=True)
document = {
    "type": "FeatureCollection",
    "metadata": {
        "source": "OpenStreetMap Kazakhstan PBF",
        "license": "ODbL-1.0",
        "attribution": "© OpenStreetMap contributors",
        "feature_count": len(features),
    },
    "features": features,
}
target.write_text(json.dumps(document, ensure_ascii=False, separators=(",", ":")) + "\n")
print(f"Created {target}: {len(features)} named neighbourhood labels")
for feature in features:
    p = feature["properties"]
    if p.get("name") in {"Самал-1", "Нурсат", "Нұрсәт"} or p.get("name:ru") in {"Самал-1", "Нурсат", "Нұрсәт"}:
        print("CHECK_SHYMKENT_LABEL:", p.get("name:ru") or p.get("name:kk") or p.get("name"), feature["geometry"]["coordinates"])
