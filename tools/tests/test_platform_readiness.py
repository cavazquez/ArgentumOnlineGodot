"""El arranque frío del renderer software tiene un plazo propio y deja evidencia."""

import importlib.util
import json
import threading
from pathlib import Path
import platform
import sys
import tempfile
import time
import unittest
from unittest.mock import Mock, patch

TOOLS = Path(__file__).parents[1]
spec = importlib.util.spec_from_file_location("platform_readiness_subject", TOOLS / "platform_world.py")
module = importlib.util.module_from_spec(spec)
with patch.object(sys, "path", [str(TOOLS), *sys.path]):
    spec.loader.exec_module(module)


class RunningProcess:
    def poll(self):
        return None


class PlatformReadinessTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        for name in ("server.log", "godot-1.log", "godot-2.log"):
            (self.root / name).write_text("")
        self.world = module.PlatformWorld(
            None, self.root, self.root, ["one", "two"],
            [RunningProcess(), RunningProcess()], RunningProcess(),
        )
        self.world.deadline = 600
        self.world.command = Mock(return_value={"platform_probe": {
            "rendering": True, "audio": True, "input": True, "preferences": True,
        }})
        self.world.passed = Mock()
        self.elapsed = 0

    def advance(self, _seconds):
        self.elapsed += 1
        for index, ready_at in ((1, 95), (2, 110)):
            if self.elapsed == ready_at:
                (self.root / f"godot-{index}.log").write_text("INTEGRATION_WORLD: READY\n")

    def exercise(self, system, machine):
        with patch.object(module.sys, "platform", system), \
             patch.object(platform, "machine", return_value=machine), \
             patch.object(time, "monotonic", side_effect=lambda: self.elapsed), \
             patch.object(time, "sleep", side_effect=self.advance):
            self.world.run({})

    def test_intel_macos_accepts_cold_clients_without_changing_the_command_budget(self):
        self.exercise("darwin", "x86_64")
        proof = json.loads((self.root / "platform-readiness.json").read_text())
        self.assertTrue(proof["passed"])
        self.assertEqual({"1": 95, "2": 110}, proof["ready_seconds"])
        self.assertEqual(110, proof["elapsed_seconds"])
        self.assertFalse(proof["login_budget_changed"])
        self.world.command.assert_any_call(1, "platform_probe", response_timeout=90)

    def test_other_native_targets_still_reject_the_same_slow_start_and_record_the_failure(self):
        for system, machine in (("linux", "x86_64"), ("win32", "AMD64"), ("darwin", "arm64")):
            with self.subTest(system=system, machine=machine):
                self.elapsed = 0
                for index in (1, 2):
                    (self.root / f"godot-{index}.log").write_text("")
                with self.assertRaisesRegex(TimeoutError, "dos clientes nativos"):
                    self.exercise(system, machine)
                proof = json.loads((self.root / "platform-readiness.json").read_text())
                self.assertFalse(proof["passed"])
                self.assertEqual(90, proof["elapsed_seconds"])
                self.assertEqual({}, proof["ready_seconds"])

    def test_both_clients_perform_real_operations_before_during_and_after_snapshot(self):
        """La copia no acredita el tráfico autenticado sin transacciones cruzadas."""
        completed = threading.Event()

        def snapshot(*, before_copy, on_start):
            before_copy()
            started = time.monotonic()
            on_start()
            if not completed.wait(5):
                raise TimeoutError("No se ejercitaron las dos sesiones")
            return {"passed": True, "copy_started_at": started,
                    "copy_finished_at": time.monotonic()}

        inner = Mock()
        inner.verify_live_snapshot.side_effect = snapshot
        self.world.fixture = inner
        self.world.check_processes = Mock()
        samples = []

        def probe(index, phase, operation="session_ping"):
            start = time.monotonic()
            samples.append((index, phase, operation))
            if phase == "snapshot" and index == 2 and operation == "session_swap":
                completed.set()
            return {"client": index, "phase": phase, "operation": operation,
                    "started": start, "finished": time.monotonic(), "latency_ms": 10}

        self.world.probe_session = probe
        proof = self.world.exercise_live_snapshot()
        self.assertTrue(proof["passed"])
        for phase in ("before", "snapshot", "after"):
            for index in (1, 2):
                for operation in ("session_ping", "session_swap"):
                    self.assertIn((index, phase, operation), samples)
        self.assertIn({"client": 1, "operation": "session_swap"},
                      proof["authenticated_operations_overlapping_copy"])
        self.assertTrue((self.root / "authenticated-session-operations.json").is_file())

    def test_first_missing_inventory_ack_is_timed_before_bgsave_without_private_data(self):
        self.world.check_processes = Mock()
        self.world.command = Mock(side_effect=[{"session_ping_ms": 64}, TimeoutError("private")])
        self.world.fixture = Mock()
        def snapshot(*, before_copy, on_start):
            before_copy()
            self.fail("BGSAVE no debe empezar tras un ACK fallido")
        self.world.fixture.verify_live_snapshot.side_effect = snapshot
        with self.assertRaises(TimeoutError):
            self.world.exercise_live_snapshot()
        raw = (self.root / "authenticated-session-operations.json").read_text()
        self.assertNotIn("private", raw)
        success, failure = json.loads(raw)
        self.assertEqual(success["latency_ms"], 64)
        self.assertEqual(failure["phase"], "before")
        self.assertEqual(failure["operation"], "session_swap")
        self.assertEqual(failure["error"], "TimeoutError")
        self.assertGreaterEqual(failure["finished"], failure["started"])

    def test_both_inventory_acks_must_overlap_the_copy(self):
        self.world.check_processes = Mock()
        self.world.fixture = Mock()
        def snapshot(*, before_copy, on_start):
            before_copy()
            on_start()
            return {"copy_started_at": 10, "copy_finished_at": 20}
        def probe(index, phase, operation):
            started = 12 if index == 1 else 21
            time.sleep(0.001)
            return {"client": index, "phase": phase, "operation": operation,
                    "started": started, "finished": started + 1}
        self.world.fixture.verify_live_snapshot.side_effect = snapshot
        self.world.probe_session = probe
        with self.assertRaisesRegex(RuntimeError, "cada Godot"):
            self.world.exercise_live_snapshot()

    def test_game_ack_exceeding_original_deadline_fails(self):
        self.world.command = Mock(return_value={"inventory_swap_ms": 5000})
        with self.assertRaisesRegex(RuntimeError, "5 segundos"):
            self.world.probe_session(1, "snapshot", "session_swap")

    def test_process_failure_is_immediate_and_its_arguments_are_not_copied_to_the_receipt(self):
        secret = "synthetic-secret-never-in-receipt"
        self.world.check_processes = Mock(side_effect=RuntimeError(secret))
        with self.assertRaisesRegex(RuntimeError, secret):
            self.exercise("darwin", "x86_64")
        receipt = (self.root / "platform-readiness.json").read_text()
        self.assertNotIn(secret, receipt)
        self.assertFalse(json.loads(receipt)["passed"])
        self.assertEqual(0, self.elapsed)


if __name__ == "__main__":
    unittest.main()
