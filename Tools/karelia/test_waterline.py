import unittest
import numpy as np

from build_waterline import displaced_distance, shoreline_field, summer_water_signal


class WaterlineTests(unittest.TestCase):
    def test_noise_stays_at_the_edge_and_is_fixed_in_map_coordinates(self):
        z, x = np.mgrid[0:160:2, 0:120:2]
        dist = x - 60.0
        shifted = displaced_distance(dist, 570000 + x, 7090000 - z)
        delta = shifted - dist
        self.assertLessEqual(abs(delta).max(), 1.25)
        np.testing.assert_array_equal(shifted[abs(dist) >= 10], dist[abs(dist) >= 10])
        self.assertGreater(np.ptp(delta[:, 30]), 0.45)
        np.testing.assert_array_equal(shifted[10:30], displaced_distance(
            dist[10:30], 570000 + x[10:30], 7090000 - z[10:30]))

    def test_clear_water_refines_the_old_mask_and_invalid_pixels_keep_it(self):
        n = 160
        z, x = np.mgrid[:n, :n]
        old = np.clip((x - 100) / 20, 0, 1)
        signal = (x - 70.25) / 50
        valid = np.ones_like(old, dtype=bool)
        valid[70:92, 65:92] = False
        water = shoreline_field(signal, valid, old, 2, 570000 + x*2, 7090000-z*2)
        self.assertGreater(water[45, 87], 0.90)
        self.assertLess(water[45, 62], 0.10)
        np.testing.assert_array_equal(water[~valid], old[~valid])
        np.testing.assert_array_equal(water[0], old[0])

    def test_dark_lake_with_negative_ndwi_stays_connected(self):
        scl = np.full((32, 40), 4)
        scl[:, :20] = 6
        green = np.full(scl.shape, 0.02)
        nir = np.full(scl.shape, 0.17)
        green[:, :20], nir[:, :20] = 0.004, 0.007
        signal, limit = summer_water_signal(green, nir, scl, np.ones_like(scl, dtype=bool))
        self.assertTrue((signal[:, :19] > 0).all())
        self.assertTrue((signal[:, 21:] < 0).all())
        self.assertTrue(0.007 < limit < 0.17)
