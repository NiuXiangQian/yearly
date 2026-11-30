#!/usr/bin/env python3
"""Build the offline gazetteer from the public sources in docs/storage-and-metadata.md."""

import argparse
from collections import defaultdict
import csv
import json
import math
from pathlib import Path
import re
import sqlite3
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "backend"))
from app.capture_geography import administrative_place, normalize_name, valid_coordinate


def features(path):
    return json.loads(path.read_text(encoding="utf-8"))["features"]


def country_rows(path):
    for feature in features(path):
        p = feature["properties"]
        code = p["ADM0_A3"]
        iso2 = p["ISO_A2_EH"]
        if iso2 in ("-99", None):
            continue
        yield iso2, code, [p.get(key) for key in ("NAME_ZH", "NAME_EN", "NAME", "NAME_ZHT", "NAME_JA", "NAME_LONG")]


def city_rows(path):
    for feature in features(path):
        p = feature["properties"]
        lon, lat = feature["geometry"]["coordinates"]
        names = [p.get(key) for key in ("NAME_ZH", "NAME_EN", "NAME", "NAME_ZHT", "NAME_JA", "NAMEALT")]
        radius = min(25_000, max(2_000, round(math.sqrt(max(0, p.get("POP_MAX") or 0)) * 8)))
        yield "city", p["ADM0_A3"], lat, lon, radius, names


PLACE_RADII = {
    "amusement-park": 1_100, "archaeological-site": 700, "beach": 650, "botanical-garden": 750,
    "fortification": 750, "garden": 500, "island": 1_500, "mountain": 2_500, "lake": 1_500,
    "neighbourhood": 550, "park": 950, "palace": 550, "theme-park": 1_100, "zoo": 850,
}

# These points add coverage for a specific building and a neighbourhood.
# The radii represent nearby capture locations rather than administrative boundaries.
SUPPLEMENTAL_PLACES = (
    # Getty CONA 700089730
    ("landmark", "CHN", 39.8822, 116.4066, 200, ("祈年殿", "Hall of Prayer for Good Harvests")),
    # GeoNames 1865047
    ("neighbourhood", "JPN", 35.71691, 139.79575, 800, ("浅草", "Asakusa", "淺草")),
)
LANDMARK_ALIASES = {"Q243": ("埃菲尔铁塔", "艾菲尔铁塔", "埃菲爾鐵塔")}


def landmark_rows(path, countries):
    with path.open(encoding="utf-8", newline="") as source:
        for p in csv.DictReader(source):
            candidates = countries.get(p["country_iso2"])
            if not candidates or not p["latitude"] or not p["longitude"]:
                continue
            category = p["category"]
            if category in {"locality", "town", "village", "restaurant", "street"}:
                continue
            if category in {"building", "attraction", "statue", "fountain"} and int(p["sitelinks"] or 0) < 3:
                continue
            lat, lon = float(p["latitude"]), float(p["longitude"])
            country = candidates[0]
            if len(candidates) > 1 and (actual := administrative_place(lat, lon, "country")) and actual[0] in candidates:
                country = actual[0]
            names = [p["name_zh"], p["name_en"], p["name_ja"], *LANDMARK_ALIASES.get(p["wikidata_id"], ())]
            if category == "park" and p["name_zh"].endswith("公园"):
                names.append(p["name_zh"].removesuffix("公园"))
            if category == "tower" and p["name_zh"].endswith("铁塔"):
                names.append(p["name_zh"].removesuffix("铁塔") + "塔")
            kind = "mountain" if category == "mountain" else "landmark"
            yield kind, country, lat, lon, PLACE_RADII.get(category, 280), names


def heritage_rows(path):
    """Read TSV results of the documented Wikidata World Heritage query."""
    with path.open(encoding="utf-8") as source:
        next(source)
        for line in source:
            _, coord, zh, en = line.rstrip("\r\n").split("\t")
            match = re.search(r"Point\(([^ ]+) ([^ )]+)\)", coord, re.IGNORECASE)
            if not match:
                continue
            lon, lat = map(float, match.groups())
            if valid_coordinate(lat, lon) is None:
                continue
            country = administrative_place(lat, lon, "country")
            if not country:
                continue
            names = [json.JSONDecoder().raw_decode(label)[0] for label in (zh, en) if label.startswith('"')]
            if names:
                # The World Heritage entry name can include a descriptive subtitle.
                short_names = [re.split(r"\s+-\s+|[：:]|(?<=[\u3400-\u9fff])-(?=[\u3400-\u9fff])|, ", name, maxsplit=1)[0].strip()
                               for name in names]
                names = [*short_names, *names]
                mountain = names[0].endswith("山")
                yield ("mountain" if mountain else "landmark"), country[0], lat, lon, (2_500 if mountain else 800), names


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("countries", type=Path)
    parser.add_argument("cities", type=Path)
    parser.add_argument("landmarks", type=Path)
    parser.add_argument("heritage", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    countries = list(country_rows(args.countries))
    codes = defaultdict(list)
    for iso2, code, _ in countries:
        codes[iso2].append(code)
    all_rows = [("country", code, 0, 0, 0, names) for _, code, names in countries]
    all_rows.extend(city_rows(args.cities))
    all_rows.extend(landmark_rows(args.landmarks, codes))
    all_rows.extend(heritage_rows(args.heritage))
    all_rows.extend(SUPPLEMENTAL_PLACES)
    seen = set()
    with sqlite3.connect(args.output) as db:
        db.executescript("""
            CREATE TABLE place (
                id INTEGER PRIMARY KEY, kind TEXT NOT NULL, country TEXT NOT NULL,
                latitude REAL NOT NULL, longitude REAL NOT NULL, radius INTEGER NOT NULL,
                name TEXT NOT NULL, aliases TEXT NOT NULL
            );
            CREATE INDEX place_latitude ON place(latitude);
            CREATE TABLE place_name (name TEXT NOT NULL, place_id INTEGER NOT NULL,
                                     PRIMARY KEY (name, place_id)) WITHOUT ROWID;
        """)
        for kind, country, lat, lon, radius, raw_names in sorted(all_rows, key=lambda p: p[:5]):
            if valid_coordinate(lat, lon) is None:
                continue
            names = tuple(dict.fromkeys(n.strip() for n in raw_names if n and 2 <= len(n.strip()) <= 120))
            if not names:
                continue
            key = (kind, country, round(lat, 5), round(lon, 5), normalize_name(names[0]))
            if key in seen:
                continue
            seen.add(key)
            entry = db.execute("INSERT INTO place VALUES (NULL, ?, ?, ?, ?, ?, ?, ?)",
                               (kind, country, round(lat, 6), round(lon, 6), radius, names[0], "\t".join(names[1:])))
            db.executemany("INSERT INTO place_name VALUES (?, ?)",
                           [(n, entry.lastrowid) for n in sorted({normalize_name(name) for name in names})])
        db.commit()
        db.execute("VACUUM")
        print(f"{len(seen)} locations")


if __name__ == "__main__":
    main()
