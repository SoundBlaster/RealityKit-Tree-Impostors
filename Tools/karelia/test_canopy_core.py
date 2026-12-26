import unittest
from canopy_core import HEADER, generate, largest_rectangle


class CoreTests(unittest.TestCase):
    def test_gap_and_empty(self):
        self.assertEqual(largest_rectangle([[1, 1, 0, 1], [1, 1, 0, 1]]), (0, 0, 2, 2))
        self.assertEqual(largest_rectangle([[0]]), (0, 0, 0, 0))

    def test_atlas_matches_shader(self):
        self.assertEqual(generate(), HEADER.read_text())
