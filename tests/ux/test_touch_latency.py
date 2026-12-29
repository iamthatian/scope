import unittest

from touch_latency import measure


class LiftTiming(unittest.TestCase):
    def setUp(self):
        self.run_data = dict(route="board", start=5, last=7, touchEnd=None, sessionEnd=6.1,
                             pid=77, hz=60, frames=120, stable=6.025, secondsPerTick=0.001, offset=10)

    def test_late_callback_cannot_mask_a_miss(self):
        result = measure(self.run_data, [(88, 16025), (77, 11000), (77, 16000)])
        self.assertEqual(result[7:10], ["25.000", "100.000", False])

    def test_no_proxy_on_missing_or_ambiguous_lift(self):
        for events in [[], [(88, 16000)], [(77, 16000), (77, 16001)]]:
            with self.assertRaises(ValueError):
                measure(self.run_data, events)

    def test_direct_touch_and_early_preview(self):
        self.run_data.update(route="canvas", touchEnd=6.04, sessionEnd=None)
        result = measure(self.run_data, [])
        self.assertEqual(result[7:10], ["-15.000", "", True])


if __name__ == "__main__":
    unittest.main()
