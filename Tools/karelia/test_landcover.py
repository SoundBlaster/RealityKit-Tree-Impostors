import unittest
import numpy as np

from landcover import classify, normalized_difference, candidate_components, georeference_candidates


class LandcoverTests(unittest.TestCase):
    def test_normalized_difference_masks_invalid_and_zero_denominator(self):
        result = normalized_difference(np.array([6., 0., np.nan]), np.array([2., 0., 1.]))
        self.assertAlmostEqual(float(result[0]), .5)
        self.assertTrue(np.isnan(result[1:]).all())

    def test_forest_loss_requires_two_valid_dates_and_historical_trees(self):
        world = np.array([10, 10, 10, 80, 90, 30], dtype=np.uint8)
        previous = np.array([.8, .8, .8, .1, .5, .8])
        current = np.array([.2, .2, .7, -.2, .5, .2])
        valid = np.array([True, False, True, True, True, True])
        classes = classify(world, previous, current, valid)
        self.assertEqual(classes.tolist(), [5, 0, 2, 1, 3, 4])

    def test_unknown_worldcover_does_not_become_forest(self):
        classes = classify(np.array([0, 10]), np.array([.8, np.nan]), np.array([.1, .1]),
                           np.array([True, True]))
        self.assertEqual(classes.tolist(), [0, 0])

    def test_old_tree_cover_with_low_current_vegetation_is_not_planted(self):
        classes = classify(np.array([10]), np.array([.25]), np.array([.20]), np.array([True]))
        self.assertEqual(classes.tolist(), [6])

    def test_candidate_components_group_neighbors_without_filling_gaps(self):
        labels = np.array([[5, 5, 0, 0], [0, 5, 0, 5], [0, 0, 0, 5]], dtype=np.uint8)
        components = candidate_components(labels)
        self.assertEqual([c['pixels'] for c in components], [3, 2])
        self.assertAlmostEqual(components[0]['x'], (0.5 + 1.5 + 1.5) / 3)
        self.assertAlmostEqual(components[1]['y'], 2.0)

    def test_candidate_centroid_is_converted_from_north_first_grid(self):
        item = {'x': 1.0, 'y': .5, 'pixels': 3}
        result = georeference_candidates([item], [100, 200, 300, 400], [2, 2],
                                         lambda east, north: (east + 1, north + 2))
        self.assertEqual(result[0]['lon'], 201)
        self.assertEqual(result[0]['lat'], 352)
        self.assertEqual(result[0]['pixels'], 3)


if __name__ == '__main__':
    unittest.main()
