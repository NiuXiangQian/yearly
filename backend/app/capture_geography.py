"""Resolve stored WGS84 coordinates against the bundled public gazetteer."""

from contextlib import closing
from dataclasses import dataclass
from functools import lru_cache
from math import asin, cos, isfinite, radians, sin, sqrt
from pathlib import Path
import re
import sqlite3
import unicodedata

from .map_geography import administrative_place, wrap_longitude

GAZETTEER = Path(__file__).with_name("data") / "map-places.sqlite3"
MOUNTAIN_VIEWPOINT_METERS = 120_000


def normalize_name(value):
    return " ".join(unicodedata.normalize("NFKC", value).casefold().split())


def valid_coordinate(latitude, longitude):
    if latitude is None or longitude is None:
        return None
    try:
        latitude, longitude = float(latitude), float(longitude)
    except (TypeError, ValueError, OverflowError):
        return None
    if isfinite(latitude) and isfinite(longitude) and -90 <= latitude <= 90 and -180 <= longitude <= 180:
        return latitude, wrap_longitude(longitude)
    return None


def distance_m(a, b):
    lat_a, lat_b = radians(a[0]), radians(b[0])
    half_lon = radians(wrap_longitude(b[1] - a[1])) / 2
    value = sin((lat_b - lat_a) / 2) ** 2 + cos(lat_a) * cos(lat_b) * sin(half_lon) ** 2
    return 12_742_000 * asin(sqrt(min(1, value)))


@dataclass(frozen=True)
class Place:
    kind: str
    country: str
    latitude: float
    longitude: float
    radius: int
    name: str
    aliases: tuple[str, ...]

    @property
    def names(self):
        return (self.name, *self.aliases)

    @property
    def coordinate(self):
        return self.latitude, self.longitude


@dataclass(frozen=True)
class CapturePlace:
    country: tuple[str, str] | None
    region: tuple[str, str] | None
    city: Place | None
    nearby: tuple[Place, ...]

    @property
    def area(self):
        names = [p[1] for p in (self.country, self.region) if p]
        if self.city and not any(same_admin_name(self.city.name, name) for name in names):
            names.append(self.city.name + "一带")
        return " · ".join(dict.fromkeys(names))

    @property
    def label(self):
        places = "、".join(place.name for place in self.nearby)
        return "，".join(part for part in (self.area, places + "附近" if places else "") if part)


def same_admin_name(name, admin_name):
    a, b = sorted((normalize_name(name), normalize_name(admin_name)), key=len)
    return a == b or b.startswith(a) and b[len(a):] in ("市", "省", "都", "府", "县", "州", "特别行政区", "自治区")


def place_rows(sql, params):
    with closing(sqlite3.connect(GAZETTEER.as_uri() + "?mode=ro&immutable=1", uri=True)) as db:
        return [Place(kind, country, lat, lon, radius, name, tuple(aliases.split("\t")) if aliases else ())
                for kind, country, lat, lon, radius, name, aliases in db.execute(sql, params)]


@lru_cache(maxsize=1024)
def places_named(normalized_name):
    return tuple(place_rows(
        "SELECT p.kind, p.country, p.latitude, p.longitude, p.radius, p.name, p.aliases "
        "FROM place_name n JOIN place p ON p.id = n.place_id WHERE n.name = ?", (normalized_name,),
    ))


@lru_cache(maxsize=8192)
def capture_place(latitude, longitude):
    point = valid_coordinate(latitude, longitude)
    if point is None:
        return None
    latitude, longitude = point
    country = administrative_place(latitude, longitude, "country")
    region = administrative_place(latitude, longitude, "region")
    # SQL uses a generous bounding box; membership always uses distance on the globe.
    latitude_delta = 0.23
    longitude_delta = min(180, latitude_delta / max(0.001, cos(radians(latitude)))) + 0.01
    west, east = wrap_longitude(longitude - longitude_delta), wrap_longitude(longitude + longitude_delta)
    lon_scope = ("AND longitude BETWEEN ? AND ?" if west <= east else
                 "AND (longitude >= ? OR longitude <= ?)") if longitude_delta < 180 else ""
    bounds = (latitude - latitude_delta, latitude + latitude_delta, west, east)
    places = place_rows(
        "SELECT kind, country, latitude, longitude, radius, name, aliases FROM place "
        "WHERE kind <> 'country' AND latitude BETWEEN ? AND ? " + lon_scope,
        bounds if lon_scope else bounds[:2],
    )
    city = None
    landmarks = []
    for place in sorted(places, key=lambda p: (distance_m(point, p.coordinate), p.name)):
        if country and place.country != country[0]:
            continue
        if distance_m(point, place.coordinate) > place.radius:
            continue
        if place.kind == "city":
            if city is None:
                city = place
        elif all(not set(other.names).intersection(place.names) for other in landmarks):
            landmarks.append(place)
    return CapturePlace(country, region, city, tuple(landmarks[:2]))


@dataclass(frozen=True)
class PlaceTerm:
    places: tuple[Place, ...]
    names: tuple[str, ...]
    countries: frozenset[str]
    patterns: tuple[re.Pattern, ...]

    @classmethod
    def from_name(cls, name):
        places = places_named(normalize_name(name))
        names = tuple(dict.fromkeys(normalize_name(value) for value in (name, *(n for p in places for n in p.names))))
        patterns = []
        for alias in names:
            pattern = re.escape(alias)
            if not re.search(r"[\u3040-\u30ff\u3400-\u9fff]", alias):
                pattern = r"(?<!\w)" + pattern + r"(?!\w)"
            patterns.append(re.compile(pattern))
        return cls(places, names, frozenset(place.country for place in places), tuple(patterns))

    def at_coordinate(self, point, location):
        if location.country and any(p.kind == "country" and p.country == location.country[0] for p in self.places):
            return True
        if any(same_admin_name(name, area[1]) for name in self.names for area in (location.country, location.region) if area):
            return True
        return any(p.kind != "country" and (not location.country or p.country == location.country[0])
                   and distance_m(point, p.coordinate) <= p.radius for p in self.places)

    def contradicts(self, point, location, require_capture):
        if self.countries and location.country and location.country[0] not in self.countries:
            return True
        # A named landmark can be visible at a distance, especially a mountain.
        # A request for the capture site keeps the actual geographic boundary.
        return bool(self.places) and (
            require_capture or all(p.kind != "country" and distance_m(point, p.coordinate) >
                                   (MOUNTAIN_VIEWPOINT_METERS if p.kind == "mountain" else max(15_000, p.radius * 2))
                                   for p in self.places)
        )

    def viewing_distance(self, point, location):
        if not location.country:
            return None
        distances = []
        for p in self.places:
            if p.country != location.country[0] or p.kind not in ("mountain", "landmark"):
                continue
            distance = distance_m(point, p.coordinate)
            # Smaller landmarks need much closer viewpoints if there is no exact name in the caption.
            if distance <= (MOUNTAIN_VIEWPOINT_METERS if p.kind == "mountain" else max(2_000, p.radius * 2)):
                distances.append(distance)
        return min(distances, default=None)

    def in_text(self, value, *, caption=False):
        if not value:
            return False
        for fragment in re.split(r"[。！？；\n]", value):
            fragment = normalize_name(fragment)
            for pattern in self.patterns:
                for match in pattern.finditer(fragment):
                    before = fragment[max(0, match.start() - 24):match.start()]
                    after = fragment[match.end():match.end()+8]
                    if caption and (re.search(r"(?:类似|疑似|可能|仿|像|不是|并非|看不到|未见|resembles?|similar to)[^，,]{0,12}$", before)
                                    or re.match(r"的?(?:风格|式样|般|图案|海报|模型)", after)):
                        continue
                    return True
        return False
