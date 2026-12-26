#!/usr/bin/env python3
"""Build BAKE-MAPS / BAKE-NAVIGATOR offline address database from OSM.

Usage:
  python -m pip install osmium
  python tools/build_addresses_db.py kazakhstan-latest.osm.pbf -o addresses.db

The output uses SQLite FTS5 when available, plus a portable B-tree token index
and integer geographic grid for Android devices whose SQLite lacks FTS5.
"""
from __future__ import annotations

import argparse
import math
import re
import sqlite3
import sys
from pathlib import Path
from typing import Iterable

try:
    import osmium
except ImportError as exc:
    raise SystemExit("Install pyosmium first: python -m pip install osmium") from exc

CELL_DEGREES = 0.0015
KAZAKH_FOLD = str.maketrans({
    "ә": "а", "ғ": "г", "қ": "к", "ң": "н", "ө": "о",
    "ұ": "у", "ү": "у", "һ": "х", "і": "и", "ё": "е",
})
WORD_ALIASES = {
    "ул": "улица", "улица": "улица", "көше": "улица", "көшесі": "улица",
    "кошеси": "улица", "пр": "проспект", "просп": "проспект",
    "проспект": "проспект", "даңғылы": "проспект", "дангылы": "проспект",
    "мкр": "микрорайон", "мкрн": "микрорайон", "микрорайон": "микрорайон",
    "шағын": "микрорайон", "шағын ауданы": "микрорайон",
    "жм": "жилой массив", "жилмассив": "жилой массив",
}
ROAD_HIGHWAYS = {
    "motorway", "trunk", "primary", "secondary", "tertiary", "unclassified",
    "residential", "living_street", "service", "pedestrian", "track",
    "road", "footway", "cycleway", "path", "steps", "bridleway",
}
POI_TAGS = {
    ("amenity", "school"): "Школа",
    ("amenity", "hospital"): "Больница",
    ("amenity", "clinic"): "Поликлиника",
    ("amenity", "doctors"): "Медцентр",
    ("office", "government"): "ЦОН / госучреждение",
    ("shop", "mall"): "ТРЦ",
    ("amenity", "marketplace"): "Рынок",
    ("shop", "marketplace"): "Рынок",
}

def normalize(value: str) -> str:
    value = value.lower().translate(KAZAKH_FOLD).replace("ж/м", " жилой массив ")
    value = re.sub(r"[^0-9a-zа-я]+", " ", value)
    words = [WORD_ALIASES.get(word, word) for word in value.split() if word not in {"дом", "д"}]
    return " ".join(words)

def tag_name(tags) -> str:
    for key in ("name:ru", "name", "name:kk", "official_name", "short_name", "alt_name"):
        value = tags.get(key)
        if value and value.strip():
            return value.strip()
    return ""

def polygon_centroid(points: list[tuple[float, float]]) -> tuple[float, float] | None:
    if not points:
        return None
    if len(points) < 3:
        return (sum(p[0] for p in points) / len(points),
                sum(p[1] for p in points) / len(points))
    ring = points if points[0] == points[-1] else points + [points[0]]
    twice_area = cx = cy = 0.0
    for (lat1, lon1), (lat2, lon2) in zip(ring, ring[1:]):
        cross = lon1 * lat2 - lon2 * lat1
        twice_area += cross
        cx += (lon1 + lon2) * cross
        cy += (lat1 + lat2) * cross
    if abs(twice_area) < 1e-14:
        return (sum(p[0] for p in points) / len(points),
                sum(p[1] for p in points) / len(points))
    return (cy / (3.0 * twice_area), cx / (3.0 * twice_area))

def classify(tags) -> tuple[str, str]:
    place = tags.get("place", "")
    if place in {"city", "town", "village", "hamlet", "municipality", "isolated_dwelling"}:
        return "place", ""
    if place in {"suburb", "neighbourhood", "quarter"}:
        return "suburb", ""
    if tags.get("addr:housenumber") and (
        tags.get("addr:street") or tags.get("addr:place") or tags.get("building") or tags.get("name")
    ):
        return "house", ""
    for (key, value), label in POI_TAGS.items():
        if tags.get(key) == value:
            return "poi", label
    worship_name = " ".join(tags.get(key, "") for key in ("name", "name:ru", "name:kk")).lower()
    if tags.get("amenity") == "place_of_worship" and (
        tags.get("religion") in {"muslim", "islam"} or tags.get("denomination") == "sunni"
        or any(word in worship_name for word in ("мечеть", "мешіт", "mosque", "masjid"))
    ):
        return "poi", "Мечеть"
    if tags.get("highway") in ROAD_HIGHWAYS and tag_name(tags):
        return "street", ""
    return "", ""

def record_for(tags, lat: float, lon: float, osm_id: str,
               line_geometry: list[tuple[float, float]] | None = None):
    kind, poi_label = classify(tags)
    if not kind:
        return None
    name = tag_name(tags)
    street = tags.get("addr:street", "") or (name if kind == "street" else "")
    number = tags.get("addr:housenumber", "")
    place_name = tags.get("addr:place", "")
    district = (tags.get("addr:suburb", "") or tags.get("addr:neighbourhood", "")
                or tags.get("addr:district", "") or tags.get("is_in:suburb", "") or place_name)
    city = tags.get("addr:city", "") or tags.get("is_in:city", "") or tags.get("addr:town", "")
    if kind == "house":
        base = street or place_name or name
        if street and number:
            title = f"ул. {street}, {number}"
        elif place_name and number:
            title = f"мкр. {place_name}, {number}"
        elif base and number:
            title = f"{base}, {number}"
        else:
            title = number or base
        subtitle = ", ".join(v for v in (district, city) if v)
    elif kind == "street":
        title, subtitle = name, ", ".join(v for v in (district, city) if v)
    elif kind == "suburb":
        title, subtitle = name, city
        district = name
    elif kind == "place":
        title, subtitle = name, tags.get("place", "")
        city = name
    else:
        title = name or poi_label
        subtitle = ", ".join(v for v in (street, district, city) if v)
        name = title
    if not title:
        return None

    if kind == "house":
        names = [title, street, place_name, number, "ул" if street else "", "мкр" if place_name or district else ""]
    elif kind == "street":
        names = [name, f"улица {name}", f"ул {name}", f"{name} көшесі"]
    elif kind == "suburb":
        names = [title, name, f"микрорайон {name}", f"мкр {name}", f"шағын ауданы {name}"]
    else:
        names = [title, name, street, number, place_name, district, city,
                 tags.get("name:ru", ""), tags.get("name:kk", ""),
                 tags.get("official_name", ""), tags.get("short_name", ""), tags.get("alt_name", "")]
    search_text = " ".join(dict.fromkeys(normalize(v) for v in names if v))
    tokens = sorted(set(search_text.split()))
    priority = {"house": 100, "poi": 80, "street": 55, "suburb": 45, "place": 35}[kind]
    return {
        "type": kind, "city": city, "district": district, "street": street,
        "housenumber": number, "name": name, "display_title": title,
        "subtitle": subtitle, "lat": lat, "lon": lon, "priority": priority,
        "search_text": search_text, "lat_cell": math.floor(lat / CELL_DEGREES),
        "lon_cell": math.floor(lon / CELL_DEGREES), "osm_id": osm_id,
        "tokens": tokens,
    }

SCHEMA = """
PRAGMA page_size=4096;
PRAGMA journal_mode=WAL;
PRAGMA synchronous=NORMAL;
PRAGMA temp_store=MEMORY;
CREATE TABLE places(
 id INTEGER PRIMARY KEY, type TEXT NOT NULL, city TEXT, district TEXT, street TEXT,
 housenumber TEXT, name TEXT, display_title TEXT NOT NULL, subtitle TEXT,
 lat REAL NOT NULL, lon REAL NOT NULL, priority INTEGER NOT NULL,
 search_text TEXT NOT NULL, lat_cell INTEGER NOT NULL, lon_cell INTEGER NOT NULL,
 osm_id TEXT UNIQUE
);
CREATE INDEX places_grid_idx ON places(lat_cell, lon_cell);
CREATE INDEX places_type_idx ON places(type, priority DESC);
CREATE TABLE place_tokens(
 token TEXT NOT NULL, place_id INTEGER NOT NULL REFERENCES places(id),
 PRIMARY KEY(token, place_id)
) WITHOUT ROWID;
CREATE TABLE place_grid(
 lat_cell INTEGER NOT NULL, lon_cell INTEGER NOT NULL, place_id INTEGER NOT NULL REFERENCES places(id),
 PRIMARY KEY(lat_cell,lon_cell,place_id)
) WITHOUT ROWID;
"""

class OSMHandler(osmium.SimpleHandler):
    def __init__(self, db: sqlite3.Connection, commit_every: int = 20000):
        super().__init__()
        self.db = db
        self.commit_every = commit_every
        self.count = 0
        self.place_cursor = db.cursor()
        self.token_cursor = db.cursor()
        self.grid_cursor = db.cursor()
        self.street_groups = {}

    def save(self, tags, lat: float, lon: float, osm_id: str,
             line_geometry: list[tuple[float, float]] | None = None):
        record = record_for(tags, lat, lon, osm_id, line_geometry)
        if record is None:
            return
        if record["type"] == "street":
            key = (record["city"].strip().casefold(), record["district"].strip().casefold(),
                   record["name"].strip().casefold())
            if not key[0] and not key[1]:
                key += (round(lat / 0.05), round(lon / 0.05))
            group = self.street_groups.setdefault(key, {
                "record": record, "lat_sum": 0.0, "lon_sum": 0.0, "count": 0, "cells": set()
            })
            group["lat_sum"] += lat
            group["lon_sum"] += lon
            group["count"] += 1
            if line_geometry:
                for a, b in zip(line_geometry, line_geometry[1:]):
                    mean_lat = (a[0] + b[0]) * 0.5
                    dx = (b[1]-a[1])*111320.0*math.cos(math.radians(mean_lat))
                    dy = (b[0]-a[0])*110540.0
                    steps = max(1, math.ceil(math.hypot(dx,dy)/180.0))
                    for i in range(steps+1):
                        t=i/steps
                        la=a[0]+(b[0]-a[0])*t; lo=a[1]+(b[1]-a[1])*t
                        group["cells"].add((math.floor(la/CELL_DEGREES),math.floor(lo/CELL_DEGREES)))
            return
        try:
            self.place_cursor.execute("""
              INSERT OR IGNORE INTO places(
                type,city,district,street,housenumber,name,display_title,subtitle,
                lat,lon,priority,search_text,lat_cell,lon_cell,osm_id
              ) VALUES(
                :type,:city,:district,:street,:housenumber,:name,:display_title,:subtitle,
                :lat,:lon,:priority,:search_text,:lat_cell,:lon_cell,:osm_id
              )
            """, record)
            if self.place_cursor.rowcount:
                place_id = self.place_cursor.lastrowid
                self.token_cursor.executemany(
                    "INSERT OR IGNORE INTO place_tokens(token,place_id) VALUES(?,?)",
                    ((token, place_id) for token in record["tokens"])
                )
                cells = {(record["lat_cell"], record["lon_cell"])}
                self.grid_cursor.executemany(
                    "INSERT OR IGNORE INTO place_grid(lat_cell,lon_cell,place_id) VALUES(?,?,?)",
                    ((lat_cell, lon_cell, place_id) for lat_cell, lon_cell in cells)
                )
                self.count += 1
                if self.count % self.commit_every == 0:
                    self.db.commit()
                    print(f"Imported {self.count:,} objects", file=sys.stderr)
        except sqlite3.Error as exc:
            raise RuntimeError(f"SQLite write failed for {osm_id}: {exc}") from exc

    def flush_streets(self):
        for group in self.street_groups.values():
            r=group["record"]
            r["lat"]=group["lat_sum"]/group["count"]; r["lon"]=group["lon_sum"]/group["count"]
            r["lat_cell"]=math.floor(r["lat"]/CELL_DEGREES); r["lon_cell"]=math.floor(r["lon"]/CELL_DEGREES)
            r["osm_id"]="street-group/"+str(abs(hash((r["city"],r["district"],r["name"],r["lat_cell"],r["lon_cell"]))))
            self.place_cursor.execute("""INSERT OR IGNORE INTO places(
              type,city,district,street,housenumber,name,display_title,subtitle,lat,lon,priority,
              search_text,lat_cell,lon_cell,osm_id) VALUES(
              :type,:city,:district,:street,:housenumber,:name,:display_title,:subtitle,:lat,:lon,
              :priority,:search_text,:lat_cell,:lon_cell,:osm_id)""",r)
            if self.place_cursor.rowcount:
                pid=self.place_cursor.lastrowid
                self.token_cursor.executemany("INSERT OR IGNORE INTO place_tokens(token,place_id) VALUES(?,?)",
                                              ((t,pid) for t in r["tokens"]))
                cells=group["cells"] or set()
                cells.add((r["lat_cell"],r["lon_cell"]))
                self.grid_cursor.executemany("INSERT OR IGNORE INTO place_grid(lat_cell,lon_cell,place_id) VALUES(?,?,?)",
                                             ((a,b,pid) for a,b in cells))
                self.count+=1
        self.street_groups.clear()
        self.db.commit()
        print(f"Grouped street objects: {self.count:,} total objects",file=sys.stderr)

    def node(self, node):
        if node.location.valid():
            self.save(node.tags, node.location.lat, node.location.lon, f"node/{node.id}")

    def way(self, way):
        kind, _ = classify(way.tags)
        if not kind:
            return
        points = []
        for node in way.nodes:
            try:
                if node.location.valid():
                    points.append((node.location.lat, node.location.lon))
            except Exception:
                pass
        if kind == "street" and points:
            center = (sum(p[0] for p in points) / len(points),
                      sum(p[1] for p in points) / len(points))
        else:
            center = polygon_centroid(points)
        if center:
            self.save(way.tags, center[0], center[1], f"way/{way.id}",
                      points if kind in {"street", "suburb", "place"} else None)

    def area(self, area):
        # Pyosmium emits assembled multipolygon areas (including relation buildings).
        tags = area.tags
        kind, _ = classify(tags)
        if not kind or kind == "street":
            return
        points = []
        try:
            for ring in area.outer_rings():
                for node in ring:
                    if node.location.valid():
                        points.append((node.location.lat, node.location.lon))
                break
        except Exception:
            return
        center = polygon_centroid(points)
        if center:
            # Area IDs use a separate encoded ID space. Convert back to the
            # original OSM way/relation ID to deduplicate closed ways correctly.
            osm_id = f"way/{area.orig_id()}" if area.from_way() else f"relation/{area.orig_id()}"
            self.save(tags, center[0], center[1], osm_id, points if kind in {"suburb", "place"} else None)

def _point_in_polygon(lat: float, lon: float, points: list) -> bool:
    inside = False
    if len(points) < 3:
        return False
    j = len(points) - 1
    for i in range(len(points)):
        xi, yi = float(points[i][0]), float(points[i][1])
        xj, yj = float(points[j][0]), float(points[j][1])
        if ((yi > lat) != (yj > lat)) and lon < (xj - xi) * (lat - yi) / (yj - yi) + xi:
            inside = not inside
        j = i
    return inside


def _distance_m(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    radius = 6371000.0
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dlat, dlon = math.radians(lat2 - lat1), math.radians(lon2 - lon1)
    a = math.sin(dlat / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dlon / 2) ** 2
    return 2 * radius * math.asin(math.sqrt(a))


def assign_missing_districts(db: sqlite3.Connection) -> int:
    """Attach unlabelled houses to the OSM neighbourhood polygon containing them."""
    houses = db.execute("""
      SELECT id,lat,lon,lat_cell,lon_cell FROM places
      WHERE type='house' AND (district IS NULL OR district='')
    """)
    update = db.cursor()
    changed = 0
    for house_id, lat, lon, lat_cell, lon_cell in houses:
        # The polygon bbox cells make the containing suburb a short indexed lookup.
        candidates = db.execute("""
          SELECT DISTINCT p.name,p.city,p.lat,p.lon
          FROM place_grid g JOIN places p ON p.id=g.place_id
          WHERE p.type='suburb'
            AND g.lat_cell BETWEEN ? AND ? AND g.lon_cell BETWEEN ? AND ?
        """, (lat_cell - 10, lat_cell + 10, lon_cell - 10, lon_cell + 10)).fetchall()
        best_name = best_city = None
        best_distance = float("inf")
        for name, city, sub_lat, sub_lon in candidates:
            if not name:
                continue
            distance = _distance_m(lat, lon, sub_lat, sub_lon)
            if distance < best_distance:
                best_distance, best_name, best_city = distance, name, city
        # Polygon containment wins; for point-only neighbourhoods use a cautious
        # 900 m centroid limit to avoid assigning a distant district incorrectly.
        if best_name and best_distance <= 900:
            current = db.execute(
                "SELECT search_text,street,housenumber,city FROM places WHERE id=?",
                (house_id,)
            ).fetchone()
            old_search, street, house_number, current_city = current
            district_aliases = " ".join(normalize(value) for value in (
                f"микрорайон {best_name}", f"мкр {best_name}",
                f"жилой массив {best_name}", f"ж/м {best_name}",
            ))
            new_search = (old_search + " " + district_aliases).strip()
            new_city = current_city or best_city
            new_title = f"мкр. {best_name}, {house_number}" if not street else None
            new_subtitle = ", ".join(v for v in (best_name, new_city) if v)
            update.execute("""
              UPDATE places SET district=?,
                city=CASE WHEN city IS NULL OR city='' THEN ? ELSE city END,
                display_title=CASE WHEN street IS NULL OR street='' THEN ? ELSE display_title END,
                subtitle=?, search_text=?
              WHERE id=?
            """, (best_name, best_city, new_title, new_subtitle, new_search, house_id))
            db.executemany(
                "INSERT OR IGNORE INTO place_tokens(token,place_id) VALUES(?,?)",
                ((token, house_id) for token in sorted(set(new_search.split())))
            )
            changed += 1
            if changed % 5000 == 0:
                db.commit()
                print(f"Assigned neighbourhoods to {changed:,} houses", file=sys.stderr)
    db.commit()
    return changed


def create_fts(db: sqlite3.Connection) -> bool:
    try:
        db.execute("""
          CREATE VIRTUAL TABLE places_fts USING fts5(
            search_text, content='places', content_rowid='id',
            tokenize='unicode61 remove_diacritics 0'
          )
        """)
        db.execute("INSERT INTO places_fts(rowid,search_text) SELECT id,search_text FROM places")
        return True
    except sqlite3.OperationalError as exc:
        print(f"FTS5 unavailable in build SQLite ({exc}); B-tree token fallback remains enabled.",
              file=sys.stderr)
        return False

def main():
    parser = argparse.ArgumentParser(description="Build BAKE offline geocoder SQLite database.")
    parser.add_argument("input", type=Path, help="OSM .osm or .osm.pbf file")
    parser.add_argument("-o", "--output", type=Path, default=Path("addresses.db"))
    args = parser.parse_args()
    if not args.input.is_file():
        parser.error(f"Input file not found: {args.input}")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    temp = args.output.with_name(args.output.name + ".building")
    if temp.exists():
        temp.unlink()
    db = sqlite3.connect(temp)
    try:
        db.executescript(SCHEMA)
        handler = OSMHandler(db)
        print(f"Reading {args.input} ...", file=sys.stderr)
        handler.apply_file(str(args.input), locations=True, idx="sparse_file_array")
        handler.flush_streets()
        db.commit()
        district_count = assign_missing_districts(db)
        print(f"Assigned neighbourhoods to {district_count:,} houses", file=sys.stderr)
        has_fts = create_fts(db)
        db.commit()
        db.execute("PRAGMA optimize")
        db.execute("PRAGMA journal_mode=DELETE")
        db.commit()
        db.execute("VACUUM")
        db.execute("PRAGMA optimize")
        db.commit()
        count = db.execute("SELECT COUNT(*) FROM places").fetchone()[0]
        token_count = db.execute("SELECT COUNT(*) FROM place_tokens").fetchone()[0]
        category_counts = dict(db.execute("SELECT type,COUNT(*) FROM places GROUP BY type").fetchall())
        print("Category counts: " + ", ".join(f"{k}={v:,}" for k,v in sorted(category_counts.items())))
        db.close()
        if args.output.exists():
            backup = args.output.with_name(args.output.name + ".previous")
            if backup.exists():
                backup.unlink()
            args.output.replace(backup)
            print(f"Previous DB preserved: {backup}", file=sys.stderr)
        temp.replace(args.output)
        print(f"Created {args.output}: {count:,} objects, {token_count:,} indexed tokens")
        print(f"FTS5: {'yes' if has_fts else 'no (B-tree token fallback)'}")
        print(f"Size: {args.output.stat().st_size / (1024 * 1024):.1f} MiB")
    except Exception:
        try:
            db.close()
        except Exception:
            pass
        raise
    finally:
        if temp.exists():
            temp.unlink()

if __name__ == "__main__":
    main()
