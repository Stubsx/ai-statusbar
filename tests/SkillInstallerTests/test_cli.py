import json
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
CLI = ROOT / "AIStatusBar/Resources/Skills/lingmou-data/scripts/lingmou-data"


class LingmouDataCliTests(unittest.TestCase):
    def setUp(self):
        self.snapshot = {
            "collected_at": 2_000_000_000,
            "updated_at": "test",
            "tools": [{
                "key": "codex", "name": "Codex", "state": "idle", "busy_count": 0,
                "quota": {"windows": [{"label": "5 小时", "used_percent": 25, "resets_at": 2_000_000_100}]},
            }],
            "usage": {
                "date": "2033-05-18", "total": {"input": 10, "output": 20, "cache": 30},
                "tools": {"codex": {"input": 10, "output": 20, "cache": 30}},
                "models": {"model-a": {"input": 10, "output": 20, "cache": 30}},
                "weekly": {"total": {"input": 40, "output": 50, "cache": 60}, "tools": {}},
                "monthly": {"total": {"input": 70, "output": 80, "cache": 90}, "tools": {}},
                "speed": {
                    "models": [{"model": "model-a", "generation_tps": 12.5, "generation_samples": 2}],
                    "recent": [{"tool": "codex", "model": "model-a", "finished_at": 2_000_000_000,
                                "output_tokens": 10}],
                    "sessions": [{"tool": "codex", "session_id": "session-a", "tps": 10,
                                  "metric_kind": "effective", "request_count": 1}],
                },
            },
            "usage_merged": {
                "date": "2033-05-18", "total": {"input": 100, "output": 200, "cache": 300},
                "tools": {}, "models": {},
            },
            "cost": {
                "source": "test", "usd_to_cny": 7,
                "local": {"today": {"amount_usd": 1.25, "priced_tokens": 60, "total_tokens": 60}},
            },
        }
        self.tempdir = tempfile.TemporaryDirectory()
        self.input_path = Path(self.tempdir.name) / "snapshot.json"
        self.input_path.write_text(json.dumps(self.snapshot), encoding="utf-8")

    def tearDown(self):
        self.tempdir.cleanup()

    def run_cli(self, *arguments, expected=0):
        result = subprocess.run(
            [str(CLI), *arguments, "--input", str(self.input_path)],
            text=True, capture_output=True, check=False,
        )
        self.assertEqual(result.returncode, expected, result.stderr)
        return result

    def test_summary_and_usage_json(self):
        summary = json.loads(self.run_cli("summary", "--json").stdout)
        self.assertEqual(summary["usage"]["total"]["output"], 20)
        self.assertEqual(summary["usage"]["scope"], "local")
        usage = json.loads(self.run_cli("usage", "--period", "7d", "--json").stdout)
        self.assertEqual(usage["total"]["input"], 40)

    def test_merged_usage_is_explicit(self):
        usage = json.loads(self.run_cli("usage", "--merged", "--json").stdout)
        self.assertEqual(usage["scope"], "merged")
        self.assertEqual(usage["total"]["output"], 200)

    def test_speed_filters_and_limits(self):
        records = json.loads(self.run_cli(
            "speed", "--view", "recent", "--tool", "cod", "--limit", "1", "--json"
        ).stdout)
        self.assertEqual(len(records), 1)
        self.assertEqual(records[0]["model"], "model-a")

    def test_cost_is_an_estimate(self):
        result = self.run_cli("cost")
        self.assertIn("$1.2500 USD", result.stdout)
        self.assertIn("不是订阅或服务商实际账单", result.stdout)

    def test_invalid_limit_fails(self):
        self.run_cli("speed", "--limit", "0", expected=1)

    def test_raw_returns_complete_snapshot(self):
        raw = json.loads(self.run_cli("raw").stdout)
        self.assertEqual(raw, self.snapshot)


if __name__ == "__main__":
    unittest.main()
