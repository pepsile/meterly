import unittest

from test_codex_limits import USAGE


class CostRecalculationTests(unittest.TestCase):
    def test_gemini_thoughts_are_priced_as_output(self):
        name = "Gemini 3.5 Flash"
        model = {
            "name": name,
            "in": 100,
            "out": 20,
            "cached": 30,
            "thoughts": 40,
            "cost": 0.0,
        }
        result = {"gemini": {"ranges": {"today": {"models": [model], "cost": 0.0}}}}

        USAGE._recalc_costs(result)

        price = USAGE._raw_price(USAGE._pricing_id(name))
        expected = (
            100 * price["in"]
            + 30 * price["cache_read"]
            + 60 * price["out"]
        ) / 1_000_000
        self.assertGreater(expected, 0)
        self.assertAlmostEqual(model["cost"], expected, places=6)
        self.assertAlmostEqual(result["gemini"]["ranges"]["today"]["cost"], expected, places=6)


    def test_deepseek_harness_preserves_timestamp_aware_cost(self):
        model = {
            "name": "Deepseek V4 Pro",
            "in": 1_000_000,
            "out": 1_000_000,
            "cr": 1_000_000,
            "cw": 0,
            "reason": 0,
            "cost": 5.324,
        }
        result = {
            "deepseek_harness": {
                "ranges": {"today": {"models": [model], "cost": 5.324}},
            },
        }

        USAGE._recalc_costs(result)

        self.assertEqual(model["cost"], 5.324)
        self.assertEqual(result["deepseek_harness"]["ranges"]["today"]["cost"], 5.324)


if __name__ == "__main__":
    unittest.main()
