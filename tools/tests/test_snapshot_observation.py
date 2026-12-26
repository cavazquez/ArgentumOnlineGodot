import importlib.util
import ssl
import unittest
from pathlib import Path

path = Path(__file__).resolve().parents[1] / "snapshot_observation.py"
spec = importlib.util.spec_from_file_location("snapshot_observation", path)
probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(probe)


class TimedRedisTests(unittest.TestCase):
    def test_info_is_measured_as_well_as_ping(self):
        class Client:
            def info(self, section):
                return {section: True}

            def ping(self):
                return True

        rows = []
        client = probe.TimedRedis(Client(), rows)
        self.assertEqual(client.info("persistence"), {"persistence": True})
        self.assertTrue(client.ping())
        self.assertEqual([row["command"] for row in rows], ["info", "ping"])
        self.assertTrue(all(row["ok"] and row["seconds"] >= 0 for row in rows))

    def test_failure_is_recorded_and_remains_a_failure(self):
        class Client:
            def ping(self):
                raise TimeoutError("owned test")

        rows = []
        with self.assertRaises(TimeoutError):
            probe.TimedRedis(Client(), rows).ping()
        self.assertFalse(rows[0]["ok"])
        self.assertEqual(rows[0]["error"], "TimeoutError")

    def test_tls_failure_preserves_the_reason_and_blocks_the_snapshot(self):
        def reject():
            error = ssl.SSLCertVerificationError()
            error.verify_code, error.verify_message = 85, "Missing Authority Key Identifier"
            raise error

        observation = probe.SnapshotObservation(None)
        self.assertFalse(observation.sample("tls_game_ping", reject))
        detail = observation.data["tls_game_ping"][0]
        self.assertEqual(detail["verify_code"], 85)
        self.assertEqual(detail["verify_message"], "Missing Authority Key Identifier")
        with self.assertRaisesRegex(RuntimeError, "tls_game_ping"):
            observation.require_probes()

    def test_only_probes_started_after_save_count_as_post_copy(self):
        observation = probe.SnapshotObservation(None)
        observation.data["copy_finished_at"] = 10.0
        for name in probe.PROBES:
            self.assertTrue(observation.record(name, {"started": 9, "ok": True, "seconds": 2}))
            self.assertTrue(observation.ready[name].is_set())
            self.assertFalse(observation.after[name].is_set())
            self.assertTrue(observation.record(name, {"started": 10, "ok": True, "seconds": 0.1}))
            self.assertTrue(observation.after[name].is_set())

    def test_monitor_start_failure_is_reported_without_private_data(self):
        observation = probe.SnapshotObservation(None)

        def fail():
            raise ValueError("private endpoint")

        observation.monitor("tls_game_ping", fail)
        self.assertTrue(observation.ready["tls_game_ping"].is_set())
        with self.assertRaisesRegex(RuntimeError, "tls_game_ping"):
            observation.require_probes()
        self.assertNotIn("private endpoint", str(observation.data))
