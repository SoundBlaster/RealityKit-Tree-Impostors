import unittest
from pathlib import Path
import numpy as np
from PIL import Image
from bake_lake import BANDS, FRAMES, TILE, slope_frames, pack_atlas


class LakeAtlasTests(unittest.TestCase):
    def test_motion_wraps_continuously_with_periodic_spatial_gutters(self):
        for i, band in enumerate(BANDS):
            frames = slope_frames(i, band, [0, 1, FRAMES - 1, FRAMES])
            np.testing.assert_array_equal(frames[0], frames[3])
            first = frames[0].astype(float)
            forward = np.abs(first - frames[1]).mean()
            self.assertGreater(forward, 1)
            self.assertLess(np.abs(first - frames[2]).mean(), forward * 1.2)
            np.testing.assert_array_equal(first[:, 0], first[:, -2])
            np.testing.assert_array_equal(first[0, :], first[-2, :])
            self.assertGreater(first[..., 0].std(), 9)

    def test_packaged_atlas_matches_the_bake(self):
        path = Path(__file__).resolve().parents[2] / 'Resources/Karelia/lake-waves.png'
        atlas = np.array(Image.open(path))
        self.assertEqual(atlas.shape, (len(BANDS) * 8 * (TILE + 2), 8 * (TILE + 2), 3))
        np.testing.assert_array_equal(atlas, pack_atlas())
