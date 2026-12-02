"""Build Karelia's offline road index, schematic buildings and regional map from an OSM PBF."""

import argparse
from collections import Counter, defaultdict
import json
import math
from pathlib import Path
import struct

CELL = 64
WIDTHS = {
    "motorway": 11,
    "trunk": 9,
    "primary": 8,
    "secondary": 7,
    "tertiary": 6,
    "unclassified": 5,
    "residential": 5,
    "living_street": 4,
    "service": 3.5,
    "track": 3.5,
    "road": 4,
}


def road_kind(surface):
    if surface == "asphalt":
        return 1
    if surface in {
        "unpaved",
        "ground",
        "dirt",
        "earth",
        "mud",
        "gravel",
        "compacted",
        "fine_gravel",
        "sand",
        "grass",
        "pebblestone",
        "woodchips",
        "clay",
        "rock",
    }:
        return 2
    if surface in {
        "paved",
        "concrete",
        "concrete:lanes",
        "concrete:plates",
        "paving_stones",
        "cobblestone",
        "sett",
        "metal",
        "wood",
    }:
        return 4
    return 3


def eligible_road(tags):
    return (
        tags.get("highway", "").removesuffix("_link") in WIDTHS
        and tags.get("area") != "yes"
        and tags.get("tunnel", "no") == "no"
    )


def clip(a, b, lo_x, lo_z, hi_x, hi_z):
    start, end = 0.0, 1.0
    for v, delta, lo, hi in ((a[0], b[0] - a[0], lo_x, hi_x), (a[1], b[1] - a[1], lo_z, hi_z)):
        if not delta:
            if v < lo or v > hi:
                return None
            continue
        first, last = sorted(((lo - v) / delta, (hi - v) / delta))
        start, end = max(start, first), min(end, last)
        if end <= start:
            return None
    return tuple((a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1])) for t in (start, end))


class RoadTiles:
    def __init__(self, extent):
        self.side = math.ceil(extent / CELL)
        self.cells = defaultdict(list)

    def add(self, a, b, half_width, kind):
        if a == b:
            return
        margin = min(31, half_width + 5)
        # Break very long straight ways into short spans before iterating their bounding box.
        if math.dist(a, b) > 3 * CELL:
            m = ((a[0] + b[0]) / 2, (a[1] + b[1]) / 2)
            self.add(a, m, half_width, kind)
            self.add(m, b, half_width, kind)
            return
        ranges = [
            range(
                max(0, math.floor((min(a[i], b[i]) - margin) / CELL)),
                min(self.side - 1, math.floor((max(a[i], b[i]) + margin) / CELL)) + 1,
            )
            for i in (0, 1)
        ]
        for z in ranges[1]:
            for x in ranges[0]:
                ox, oz = x * CELL, z * CELL
                line = clip(a, b, ox - margin, oz - margin, ox + CELL + margin, oz + CELL + margin)
                if line:
                    v = [round(2 * (coord - base + 32)) for pt in line for coord, base in zip(pt, (ox, oz))]
                    self.cells[z * self.side + x].append(bytes(v + [round(4 * half_width), kind]))

    def encode(self):
        blob = bytearray(struct.pack("<4sII", b"KRD1", self.side, len(self.cells)))
        for cell, refs in sorted(self.cells.items()):
            blob.extend(struct.pack("<IH", cell, len(refs)))
            blob.extend(b"".join(refs))
        return blob


def clipped_face(poly, a, b, limit):
    out = []
    last = poly[-1]
    before = a * last[0] + b * last[1] - limit
    for curr in poly:
        after = a * curr[0] + b * curr[1] - limit
        if (before > 0) != (after > 0):
            t = before / (before - after)
            out.append(tuple(u + t * (v - u) for u, v in zip(last, curr)))
        if after <= 0:
            out.append(curr)
        last, before = curr, after
    return out


def write_ribbons(lines, folder, meta):
    """Clip ribbons to DEM triangle planes and store indexed 2 km chunks in map metres."""
    from itertools import groupby

    tiles = defaultdict(bytearray)
    extent = meta["extent_m"]
    coarse = meta["height_step_m"]
    relief = json.loads((folder / "shore-relief.json").read_text())
    x0, z0 = relief["column"] * coarse, relief["row"] * coarse
    span = relief["cells"] * coarse

    def faces(poly, step, kind):
        xs, zs, _ = zip(*poly)
        for row in range(
            max(0, math.floor(min(zs) / step)), min(math.ceil(extent / step), math.ceil(max(zs) / step))
        ):
            for col in range(
                max(0, math.floor(min(xs) / step)), min(math.ceil(extent / step), math.ceil(max(xs) / step))
            ):
                x, z = col * step, row * step
                part = poly
                for a, b, c in [(-1, 0, -x), (1, 0, x + step), (0, -1, -z), (0, 1, z + step)]:
                    if part:
                        part = clipped_face(part, a, b, c)
                if len(part) < 3:
                    continue
                if step == coarse and x0 <= x < x0 + span and z0 <= z < z0 + span:
                    faces(part, relief["step"], kind)
                    continue
                tx, tz = int(x // 2000), int(z // 2000)
                for sign in (-1, 1):
                    tri = clipped_face(part, sign, sign, sign * (x + z + step))
                    pts = [
                        (
                            round((px - tx * 2000) * 16),
                            round((pz - tz * 2000) * 16),
                            round(max(-1, min(1, v)) * 127),
                        )
                        for px, pz, v in tri
                    ]
                    if len(set(v[:2] for v in pts)) < 3:
                        continue
                    target = tiles[(tx, tz)]
                    target.extend(bytes((len(pts), kind)))
                    for vx, vz, across in pts:
                        target.extend(struct.pack("<HHb", vx, vz, across))

    def stroke(path, tag, kind):
        if len(path) < 2:
            return
        width = WIDTHS[tag] * 0.5 + 0.35
        normals = []
        for a, b in zip(path, path[1:]):
            length = math.dist(a, b)
            normals.append((-(b[1] - a[1]) / length, (b[0] - a[0]) / length))
        edges = []
        for i, (x, z) in enumerate(path):
            a = normals[max(0, i - 1)]
            b = normals[min(i, len(normals) - 1)]
            dx, dz = a[0] + b[0], a[1] + b[1]
            factor = width / max(0.5, dx * b[0] + dz * b[1])
            edges.append(((x + dx * factor, z + dz * factor, 1.0), (x - dx * factor, z - dz * factor, -1.0)))
        for (a, b), (c, d) in zip(edges, edges[1:]):
            faces([a, b, d, c], coarse, kind)

    for (tag, kind), batch in groupby(lines, key=lambda it: it[1:]):
        path = []
        for (a, b), _, _ in batch:
            if a == b:
                continue
            if not path or path[-1] != a:
                stroke(path, tag, kind)
                path = [a]
            path.append(b)
        stroke(path, tag, kind)
    with (folder / "road-ribbons.bin").open("wb") as out:
        out.write(struct.pack("<4sI", b"KRM1", len(tiles)))
        for (x, z), data in sorted(tiles.items()):
            out.write(struct.pack("<HHI", x, z, len(data)))
            out.write(data)


def build(pbf, folder, source):
    import osmium
    from PIL import Image, ImageDraw
    from pyproj import Transformer
    from shapely.geometry import Polygon

    meta = json.loads((folder / "manifest.json").read_text())
    xmin, _, _, ymax = meta["bounds_m"]
    extent = meta["extent_m"]
    west, south, east, north = meta["bbox_lonlat"]
    transform = Transformer.from_crs(4326, meta["crs"], always_xy=True).transform

    def point(lon, lat):
        x, y = transform(lon, lat)
        return (x - xmin, ymax - y)

    tiles = RoadTiles(extent)
    places, houses, lines = [], [], []
    counts = Counter()
    processor = (
        osmium.FileProcessor(str(pbf))
        .with_locations()
        .with_filter(osmium.filter.KeyFilter("highway", "place", "building"))
    )
    stamp = processor.header.get("osmosis_replication_timestamp")
    for obj in processor:
        if obj.is_node():
            kind = obj.tags.get("place")
            if kind not in {"town", "city", "village", "hamlet", "isolated_dwelling"}:
                continue
            name = obj.tags.get("name:ru") or obj.tags.get("name")
            if not name or not (west <= obj.lon <= east and south <= obj.lat <= north):
                continue
            x, z = point(obj.lon, obj.lat)
            if 0 <= x < extent and 0 <= z < extent:
                places.append(
                    dict(
                        id=obj.id, name=name, kind=kind, x=round(x - extent / 2, 1), z=round(z - extent / 2, 1)
                    )
                )
            continue
        if not obj.is_way():
            continue
        road = eligible_road(obj.tags)
        building = obj.tags.get("building")
        if not road and (
            not building
            or building in {"no", "ruins", "construction", "roof", "greenhouse", "garage", "garages", "shed"}
        ):
            continue
        locs = [(n.lon, n.lat) for n in obj.nodes if n.location.valid()]
        if len(locs) < 2 or len(locs) != len(obj.nodes):
            continue
        lons, lats = zip(*locs)
        if max(lons) < west or min(lons) > east or max(lats) < south or min(lats) > north:
            continue
        xs, ys = transform(lons, lats)
        path = [(x - xmin, ymax - y) for x, y in zip(xs, ys)]
        if road:
            tag = obj.tags.get("highway").removesuffix("_link")
            kind = road_kind(obj.tags.get("surface", ""))
            half = WIDTHS[tag] / 2
            added = False
            for a, b in zip(path, path[1:]):
                part = clip(a, b, 0, 0, extent, extent)
                if not part:
                    continue
                tiles.add(*part, half, kind)
                lines.append((part, tag, kind))
                added = True
            if added:
                counts[kind] += 1
        elif len(path) >= 4 and path[0] == path[-1]:
            rect = Polygon(path).minimum_rotated_rectangle
            if rect.geom_type != "Polygon":
                continue
            coords = list(rect.exterior.coords)
            pivot = rect.centroid
            x, z = pivot.x, pivot.y
            if not (0 <= x < extent and 0 <= z < extent):
                continue
            a, b, c = coords[:3]
            length, width = math.dist(a, b), math.dist(b, c)
            if width > length:
                a, b = b, c
                length, width = width, length
            if width < 3 or length < 4 or width > 54 or length > 160:
                continue
            yaw = math.atan2(b[1] - a[1], b[0] - a[0])
            try:
                levels = float(obj.tags.get("building:levels", "1"))
                height = min(24, max(3, 3 * levels))
            except ValueError:
                height = 3
            flat = (
                building in {"apartments", "industrial", "commercial", "retail", "school", "hospital"}
                or width > 17
                or height > 7
            )
            houses.append(
                [
                    round(x - extent / 2, 1),
                    round(z - extent / 2, 1),
                    round(length, 1),
                    round(width, 1),
                    round(yaw, 4),
                    round(height, 1),
                    int(flat),
                ]
            )
            dx, dz = math.cos(yaw) * length / 2, math.sin(yaw) * length / 2
            tiles.add((x - dx, z - dz), (x + dx, z + dz), width / 2, 5)
    write_ribbons(lines, folder, meta)
    # Generalised cartographic symbols for views where individual carriageways are subpixel.
    scale = 4096 / extent
    overview = Image.new("RGB", (4096, 4096))
    draw = ImageDraw.Draw(overview)
    colors = {1: (255, 0, 0), 2: (0, 255, 0), 3: (0, 0, 160), 4: (185, 0, 0)}
    for part, tag, kind in sorted(lines, key=lambda line: WIDTHS[line[1]]):
        if tag in {"track", "service", "residential", "living_street"}:
            continue
        draw.line(
            [(round(x * scale), round(z * scale)) for x, z in part],
            fill=colors[kind],
            width=3 if WIDTHS[tag] >= 8 else 2,
        )
    for place in places:
        x, z = (place["x"] + extent / 2) * scale, (place["z"] + extent / 2) * scale
        radius = 8 if place["kind"] in {"city", "town"} else 4
        draw.ellipse((x - radius, z - radius, x + radius, z + radius), fill=(255, 255, 255))
    overview.resize((2048, 2048), Image.Resampling.LANCZOS).save(folder / "roads-overview.png")
    (folder / "roads.bin").write_bytes(tiles.encode())
    priority = {"city": 0, "town": 1, "village": 2, "hamlet": 3, "isolated_dwelling": 4}
    places.sort(key=lambda p: (priority[p["kind"]], p["name"], p["id"]))
    result = dict(
        source=source,
        timestamp=stamp,
        license="ODbL-1.0",
        attribution="© OpenStreetMap contributors",
        surfaceWays=dict(counts),
        places=places,
        buildings=houses,
    )
    (folder / "settlements.json").write_text(
        json.dumps(result, ensure_ascii=False, separators=(",", ":")) + "\n"
    )
    print(
        f"{sum(counts.values())} ways {counts}, {len(places)} named places, {len(houses)} schematic buildings, {len(tiles.cells)} cells, OSM {stamp}"
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pbf", type=Path)
    parser.add_argument("folder", type=Path)
    parser.add_argument("--source", required=True, help="URL of the dated OSM PBF")
    args = parser.parse_args()
    build(args.pbf, args.folder, args.source)
