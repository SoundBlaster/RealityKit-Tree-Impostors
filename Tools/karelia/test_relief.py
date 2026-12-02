"""Contract for real source samples in gaps and the coarse/fine terrain seam."""
import tempfile
import unittest
from pathlib import Path

import numpy as np
import rasterio
from rasterio.transform import from_origin

from relief import fill_height_gaps, blend_edges, forest_surface


class ReliefTests(unittest.TestCase):
    def test_sample_only_missing_vertices_from_source(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'tile.tif'
            with rasterio.open(path, 'w', driver='GTiff', width=3, height=3, count=1,
                               dtype='float32', crs='EPSG:32636', transform=from_origin(999, 2005, 2, 2)) as f:
                f.write(np.arange(10, 19, dtype='float32').reshape(3, 3), 1)
            grid = np.array([[7, 0, 6], [4, 3, 2], [0, 8, 9]], dtype='float32')
            fill_height_gaps(grid, (1000, 2000, 1004, 2004), [str(path)])
            np.testing.assert_array_equal(grid, [[7, 11, 6], [4, 3, 2], [16, 8, 9]])
            grid[0,0] = 0
            with self.assertRaises(ValueError):
                fill_height_gaps(grid, (1000, 2000, 1004, 2004), [])

    def test_feather_hits_every_coarse_edge_and_leaves_interior_measured(self):
        coarse = np.array([[80, 100], [90, 130]], dtype='float32')
        fine = np.full((11, 11), 92, dtype='float32')
        fine[5, 6] = np.nan
        result = blend_edges(fine, coarse, 2, 4)
        np.testing.assert_allclose(result[0], np.linspace(80, 100, 11))
        np.testing.assert_allclose(result[:, -1], np.linspace(100, 130, 11))
        self.assertEqual(result[5, 5], 92)
        self.assertEqual(result[5, 6], 99)

    def test_forest_keeps_a_rounded_summit_and_preserves_open_rock(self):
        axis = np.arange(-50, 51) * 2
        x, z = np.meshgrid(axis, axis)
        hill = 80 + 10 * np.exp(-(x*x + z*z) / (2 * 20**2))
        np.testing.assert_array_equal(forest_surface(hill, np.zeros_like(hill)), hill)
        ground = forest_surface(hill, np.ones_like(hill))
        self.assertLess(ground[50, 50], hill[50, 50])
        self.assertGreater(ground[50, 50], ground[50, 55] + 0.25)
        self.assertGreater(ground[50, 55], ground[50, 60] + 0.25)
