import unittest
import numpy as np
from canopy import coverage_percent


class CanopyTests(unittest.TestCase):
    def test_fraction_and_missing_data(self):
        heights = np.array([[0, 3, 255, 255], [4, 2, 255, 255],
                            [3, 3, 7, 255], [3, 3, 255, 255]], dtype=np.uint8)
        result = coverage_percent(heights, samples=2)
        np.testing.assert_array_equal(result, [[50, 255], [100, 255]])

    def test_partial_valid_and_bad_shape(self):
        self.assertEqual(coverage_percent([[3, 3], [0, 255]], samples=2)[0, 0], 67)
        with self.assertRaises(ValueError):
            coverage_percent([[1, 2, 3]], samples=2)


if __name__ == '__main__':
    unittest.main()
