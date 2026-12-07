"""Offline tests: guards, budget, ledger, watcher maths. No network, no UI. Run: python3 -m unittest -v"""
import datetime as dt
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

os.environ["NOTCH_GROK_HOME"] = tempfile.mkdtemp()
import notch_grok as ng  # noqa: E402

FACTS = "Planned block: Deep work, 09:30 to 12:00, today. Now 10:42.\nOff-task in this block: 12m (YouTube 12m)."


class Guards(unittest.TestCase):
    def test_grounded_rewrite_passes(self):
        self.assertEqual(ng.check(FACTS, "12m on YouTube", "1h 18m left", "12 minutes of YouTube.", "Close it, 1h 18m left."), "")

    def test_invented_number_is_rejected(self):
        self.assertIn("number not in the facts", ng.check(FACTS, "12m on YouTube", "1h 18m left",
                                                          "45 minutes gone.", "Close YouTube."))

    def test_too_long_is_rejected(self):
        self.assertEqual(ng.check(FACTS, "a", "b", "Close it.", " ".join(["word"] * 20)), "too long for the island")


class Budget(unittest.TestCase):
    def setUp(self):
        ng.LEDGER.unlink(missing_ok=True)

    def test_ledger_books_cost_in_usd_ticks(self):
        usd = ng.record("grok-4.7", {"cost_in_usd_ticks": 92_460_000, "input_tokens": 1}, 1.0)
        self.assertAlmostEqual(usd, 0.009246)
        self.assertAlmostEqual(ng.spent()[0], 0.009246)

    def test_price_table_fallback(self):
        usd = ng.record("grok-4.20-0309-non-reasoning", {"input_tokens": 1000, "output_tokens": 100}, 1.0)
        self.assertAlmostEqual(usd, (1000 * 12500 + 100 * 25000) * 1e-10)

    def test_cap_blocks_the_call_before_it_is_made(self):
        with mock.patch.dict(os.environ, {"XAI_API_KEY": "test", "NOTCH_GROK_DAY_USD": "0.001"}), \
                mock.patch.object(ng, "grok", side_effect=AssertionError("must not be called")):
            self.assertEqual(ng.voice(FACTS, "draft", "text"), ("draft", "text", ""))

    def test_rejected_rewrite_falls_back_to_the_draft(self):
        with mock.patch.dict(os.environ, {"XAI_API_KEY": "test"}), \
                mock.patch.object(ng, "grok", return_value=("45 minutes gone.", "Close it.", 0.001, 1.0)):
            self.assertEqual(ng.voice(FACTS, "draft", "text"), ("draft", "text", ""))

    def test_presets(self):
        self.assertEqual(ng.resolve_model("fast"), "grok-4.20-0309-non-reasoning")
        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop("NOTCH_GROK_MODEL", None)
            self.assertEqual(ng.resolve_model(), "grok-4.7")
        self.assertIsNone(ng.effort_for("grok-4.20-0309-non-reasoning"))


class Watcher(unittest.TestCase):
    def test_runs_merge_consecutive_samples(self):
        t = dt.datetime(2026, 1, 1, 10, 0)
        s = [(t + dt.timedelta(seconds=30 * i), n) for i, n in enumerate(["", "YouTube", "YouTube", "", "X"])]
        r = ng.runs(s, 30)
        self.assertEqual([(n, (b - a).seconds) for a, b, n in r], [("YouTube", 60), ("X", 30)])

    def test_off_task_hosts_match_subdomains(self):
        plan = {"off_task": {"apps": ["Steam"], "hosts": {"youtube.com": "YouTube"}}}
        self.assertEqual(ng.off_task_name(plan, "Safari", "m.youtube.com"), "YouTube")
        self.assertEqual(ng.off_task_name(plan, "Steam", ""), "Steam")
        self.assertEqual(ng.off_task_name(plan, "Xcode", ""), "")


if __name__ == "__main__":
    unittest.main()
