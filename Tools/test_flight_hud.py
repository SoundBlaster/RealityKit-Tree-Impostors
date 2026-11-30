import unittest
from analyze_flight_hud import analyze


class FlightHUDTests(unittest.TestCase):
    def test_completed_flight_discards_edge_blocks_and_uses_frame_intervals(self):
        lines = [
            'metal-HUD: 90,1,2,100,100\n',
            'FLIGHT_MEASUREMENT_BEGIN uptime=10\n',
            'metal-HUD: 100,1,2,50,40\n',  # May include warmup.
            'metal-HUD: 101,1,2,10,4,20,8\n',
            'metal-HUD: 103,1,2,10,6,10,2\n',
            'metal-HUD: 105,1,2,80,70\n',  # May include post-measurement.
            'FLIGHT_MEASUREMENT_END uptime=80\n',
            'BENCHMARK_JSON {"mode":"flight","measurementSeconds":70}\n',
        ]
        result = analyze(lines)
        self.assertEqual(result['hudFrames'], 4)
        self.assertAlmostEqual(result['hudFps'], 80)
        self.assertEqual(result['presentInterval']['medianMs'], 10)
        self.assertEqual(result['presentInterval']['p95Ms'], 20)
        self.assertEqual(result['gpuTime']['meanMs'], 5)
        self.assertEqual(result['framesOver16_67ms'], 1)

    def test_incomplete_flight_is_rejected(self):
        with self.assertRaisesRegex(ValueError, 'completed flight'):
            analyze(['FLIGHT_MEASUREMENT_BEGIN uptime=10\n', 'metal-HUD: 1,2,3,8,7\n'])

    def test_too_few_blocks_is_rejected(self):
        with self.assertRaisesRegex(ValueError, 'not enough HUD blocks'):
            analyze(['FLIGHT_MEASUREMENT_BEGIN uptime=10\n', 'metal-HUD: 1,2,3,8,7\n',
                     'FLIGHT_MEASUREMENT_END uptime=20\n', 'BENCHMARK_JSON {"mode":"flight","measurementSeconds":70}\n'])

    def test_overlapping_counters_are_reported_without_discarding_samples(self):
        result = analyze(['FLIGHT_MEASUREMENT_BEGIN uptime=10\n',
                          'metal-HUD: 0,1,2,1,1\n', 'metal-HUD: 1,1,2,8,7,9,8\n',
                          'metal-HUD: 2,1,2,9,7\n', 'metal-HUD: 3,1,2,1,1\n',
                          'FLIGHT_MEASUREMENT_END uptime=20\n', 'BENCHMARK_JSON {"mode":"flight","measurementSeconds":70}\n'])
        self.assertEqual(result['hudFrames'], 3)
        self.assertEqual(result['counterOverlapEstimate'], 1)


if __name__ == '__main__':
    unittest.main()
