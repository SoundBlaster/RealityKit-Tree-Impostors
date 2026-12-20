import json
from pathlib import Path
import struct
from tempfile import TemporaryDirectory
import unittest

from build_transport import RoadTiles, road_kind, eligible_road, write_ribbons, CELL


class TransportTests(unittest.TestCase):
    def test_surfaces_are_not_invented(self):
        self.assertEqual(road_kind("asphalt"), 1)
        self.assertEqual(road_kind("compacted"), 2)
        self.assertEqual(road_kind("paving_stones"), 4)
        self.assertEqual(road_kind(""), 3)
        self.assertFalse(eligible_road({"highway": "proposed"}))
        self.assertFalse(eligible_road({"highway": "primary", "tunnel": "yes"}))

    def test_unbroken_line_across_cell_and_map_edges(self):
        tiles = RoadTiles(128)
        tiles.add((-20, 65), (160, 65), 3, 2)
        self.assertEqual(set(tiles.cells), {0, 1, 2, 3})
        for index, records in tiles.cells.items():
            start_x, start_z, end_x, end_z, width, kind = records[0]
            self.assertLessEqual(start_x * 0.5 - 32, 0)
            self.assertGreaterEqual(end_x * 0.5 - 32, CELL)
            self.assertEqual(start_z, end_z)
            self.assertEqual(start_z * 0.5 - 32 + (index // 2) * CELL, 65)
            self.assertEqual((width, kind), (12, 2))
        data = tiles.encode()
        self.assertEqual(struct.unpack_from("<4sII", data), (b"KRD1", 2, 4))

    def test_outside_and_degenerate_segments_are_empty(self):
        tiles = RoadTiles(128)
        tiles.add((-80, 5), (-80, 50), 3, 1)
        tiles.add((20, 20), (20, 20), 3, 1)
        self.assertFalse(tiles.cells)

    def test_ribbon_stays_on_its_mapped_centerline_across_terrain_and_chunk_edges(self):
        start, end = (1950, 90), (2070, 160)
        with TemporaryDirectory() as tmp:
            folder = Path(tmp)
            (folder / "shore-relief.json").write_text(json.dumps(dict(column=10, row=10, cells=1, step=2)))
            write_ribbons([((start, end), "residential", 1)], folder, dict(extent_m=4000, height_step_m=200))
            blob = (folder / "road-ribbons.bin").read_bytes()

        magic, chunks = struct.unpack_from("<4sI", blob)
        self.assertEqual((magic, chunks), (b"KRM1", 2))
        offset = 8
        polygons = []
        for expected_x in (0, 1):
            tx, tz, size = struct.unpack_from("<HHI", blob, offset)
            self.assertEqual((tx, tz), (expected_x, 0))
            offset += 8
            stop = offset + size
            while offset < stop:
                count, kind = struct.unpack_from("<BB", blob, offset)
                self.assertEqual(kind, 1)
                offset += 2
                vertices = []
                for _ in range(count):
                    x, z, _ = struct.unpack_from("<HHb", blob, offset)
                    vertices.append((2000 * tx + x / 16, 2000 * tz + z / 16))
                    offset += 5
                xs, zs = zip(*vertices)
                left = (sum(xs) / count // 200) * 200
                top = (sum(zs) / count // 200) * 200
                self.assertTrue(all(left <= x <= left + 200 and top <= z <= top + 200 for x, z in vertices))
                diagonal = [x - left + z - top - 200 for x, z in vertices]
                self.assertTrue(min(diagonal) >= -0.1 or max(diagonal) <= 0.1)
                polygons.append(vertices)
            self.assertEqual(offset, stop)
        self.assertEqual(offset, len(blob))

        def inside(px, pz):
            for polygon in polygons:
                cross = [
                    (b[0] - a[0]) * (pz - a[1]) - (b[1] - a[1]) * (px - a[0])
                    for a, b in zip(polygon, polygon[1:] + polygon[:1])
                ]
                if min(cross) >= -0.01 or max(cross) <= 0.01:
                    return True
            return False

        for t in (0.05, 0.4, 0.5, 0.8, 0.95):
            x = start[0] + t * (end[0] - start[0])
            z = start[1] + t * (end[1] - start[1])
            self.assertTrue(inside(x, z))
            self.assertFalse(inside(x, z + 10))
