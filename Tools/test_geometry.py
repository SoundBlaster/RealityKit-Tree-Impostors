import math
import unittest

from geometry import blend_frames, direction_to_uv, uv_to_direction, strip_bounds, reproject_depth, ground_center_offset, focused_weights, ground_pivot_offset, anchor_camera_frame, plane_vertical_bounds
from build_metadata import metadata_rows


class GeometryTests(unittest.TestCase):
    def test_plane_covers_reprojected_tiles_at_high_elevation(self):
        root, frame_cos, view_cos = 0.46, 0.141, 0.316
        bottom, top = plane_vertical_bounds([(root, frame_cos, 1.0)], view_cos)
        self.assertLessEqual(bottom * frame_cos / view_cos + root, 0)
        self.assertGreaterEqual(top * frame_cos / view_cos + root, 1)
        self.assertLess(bottom, -0.5)
        self.assertGreater(top, 1.0)

    def test_bake_axis_stays_over_the_declared_trunk_base_for_asymmetric_crown(self):
        # Root at (3, -1) is not the center of the [-1, 4] x [-2, 1] crown.
        offset = ground_pivot_offset(-0.2, (3, -1))
        self.assertEqual(offset, (-3, 1, 0.2))
        lower, upper = (-4, -1, 0), (1, 2, 6)
        center, radius = anchor_camera_frame(lower, upper)
        self.assertEqual(center, (0, 0, 3))
        self.assertAlmostEqual(radius, math.sqrt(29))
        for x in (lower[0], upper[0]):
            for y in (lower[1], upper[1]):
                for z in (lower[2], upper[2]):
                    self.assertLessEqual(math.dist((x, y, z), center), radius + 1e-9)

    def test_focused_weights_emphasize_nearest_without_a_boundary_jump(self):
        focused = focused_weights((0.8, 0.2, 0.0))
        self.assertGreater(focused[0], 0.8)
        self.assertAlmostEqual(sum(focused), 1.0)
        a = focused_weights((0.5 - 1e-7, 0.5 + 1e-7, 0.0))
        b = focused_weights((0.5 + 1e-7, 0.5 - 1e-7, 0.0))
        self.assertLess(max(abs(x - y) for x, y in zip(a, b)), 1e-5)
        def aggregate(u, v):
            frames = blend_frames(u, v, 8)
            weights = focused_weights([frame[2] for frame in frames])
            values = {}
            for (x, y, _), weight in zip(frames, weights):
                values[(x, y)] = values.get((x, y), 0) + weight
            return values
        left = aggregate((2.5 + 0.4) / 8, (3.5 + 0.6 - 1e-8) / 8)
        right = aggregate((2.5 + 0.4) / 8, (3.5 + 0.6 + 1e-8) / 8)
        for key in left.keys() | right.keys():
            self.assertAlmostEqual(left.get(key, 0), right.get(key, 0), places=6)

    def test_ground_center_offset_centers_the_footprint_and_places_base_at_zero(self):
        offset = ground_center_offset((-1, -3, -0.2), (3, 1, 4.8))
        self.assertEqual(offset, (-1, 1, 0.2))

    def test_reprojection_preserves_aligned_view(self):
        # A parallel view needs no parallax correction even for a deep point.
        uv = reproject_depth((0.2, 0.1), (0, 1, 0), (0, 1, 0),
                             (0.5, 0.5), lambda _uv: 0.3)
        self.assertAlmostEqual(uv[0], 0.7)
        self.assertAlmostEqual(uv[1], 0.6)

    def test_reprojection_aligns_a_point_at_an_oblique_view(self):
        # The target point lies 0.3 units along the viewing ray; its depth
        # projected onto the baked camera is known analytically.
        diagonal = 1 / math.sqrt(2)
        frame = (diagonal, diagonal, 0)
        baked_depth = 0.1 * diagonal
        uv = reproject_depth((0.2, 0.1), (0, 1, 0), frame,
                             (0.5, 0.5), lambda _uv: baked_depth)
        self.assertAlmostEqual(uv[0], 0.5 + 0.5 * diagonal)
        self.assertAlmostEqual(uv[1], 0.6)

    def test_metadata_bounds_round_out_and_empty_rows_stay_empty(self):
        frame = {'row': 0, 'col': 0, 'rootUV': [0.333, 0.7], 'direction': [0.8, 0, 0.6],
                 'stripBoundsPixelsBottomUp': [(1, 98), None] + [None] * 6}
        rows = metadata_rows({'grid': 1, 'tileSize': 256, 'centerHeight': 2.7, 'orthoScale': 5.83, 'frames': [frame]})
        self.assertLessEqual(rows[0][0][0] / 255, 1 / 256)
        self.assertGreaterEqual(rows[0][0][1] / 255, 98 / 256)
        self.assertGreater(rows[0][1][0], rows[0][1][1])
        self.assertAlmostEqual(rows[1][0][0] / 255, 0.333, delta=1 / 255)
        self.assertAlmostEqual(rows[1][0][1] / 255, 0.7, delta=1 / 255)
        self.assertAlmostEqual(rows[1][0][2] / 255, 2.7 / 5.83, delta=1 / 255)
        self.assertAlmostEqual(rows[1][7][0] / 255, 0.6, delta=1 / 255)
    def test_blend_selects_exact_sample_and_normalized_weights(self):
        for u, v in ((0.0, 0.0), (1.0, 1.0), (0.24, 0.71), (0.5, 0.5)):
            frames = blend_frames(u, v, 8)
            self.assertEqual(len(frames), 3)
            self.assertAlmostEqual(sum(w for _, _, w in frames), 1)
            self.assertTrue(all(0 <= x < 8 and 0 <= y < 8 and w >= 0 for x, y, w in frames))
        self.assertEqual(blend_frames(2.5 / 8, 6.5 / 8, 8)[0], (2, 6, 1))

    def test_blend_is_continuous_across_cell_diagonal(self):
        def aggregate(result):
            merged = {}
            for x, y, weight in result:
                merged[(x, y)] = merged.get((x, y), 0) + weight
            return merged
        left = aggregate(blend_frames((2.5 + 0.4) / 8, (3.5 + 0.6 - 1e-8) / 8, 8))
        right = aggregate(blend_frames((2.5 + 0.4) / 8, (3.5 + 0.6 + 1e-8) / 8, 8))
        for key in left.keys() | right.keys():
            self.assertAlmostEqual(left.get(key, 0), right.get(key, 0), places=6)
    def test_round_trip_across_hemisphere(self):
        for direction in ((0, 0, 1), (1, 0, 0), (0, -1, 0), (0.4, -0.2, 0.7), (-0.7, 0.3, 0.1)):
            length = math.sqrt(sum(x * x for x in direction))
            expected = tuple(x / length for x in direction)
            actual = uv_to_direction(*direction_to_uv(direction))
            for a, b in zip(actual, expected):
                self.assertAlmostEqual(a, b, places=6)

    def test_atlas_domain_has_no_lower_hemisphere(self):
        for x in range(9):
            for y in range(9):
                d = uv_to_direction(x / 8, y / 8)
                self.assertGreaterEqual(d[2], -1e-10)
                self.assertAlmostEqual(sum(a * a for a in d), 1)

    def test_strip_bounds_preserve_empty_and_edge_pixels(self):
        rows = [[0, 1, 0, 0], [0, 0, 0, 1], [0, 0, 0, 0], [1, 0, 0, 0]]
        self.assertEqual(strip_bounds(rows, 2), [(1, 4), (0, 1)])
        self.assertEqual(strip_bounds([[0, 0], [0, 0]], 2), [None, None])


if __name__ == '__main__':
    unittest.main()
