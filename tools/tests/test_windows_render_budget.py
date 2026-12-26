"""Probar el presupuesto de Windows sin ejecutar ni modificar procesos del host."""

import ctypes
import importlib.util
import json
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

TOOLS = Path(__file__).parents[1]
sys.path.insert(0, str(TOOLS))
import windows_render_budget as budget

spec = importlib.util.spec_from_file_location("integration_world", TOOLS / "integration-world.py")
world = importlib.util.module_from_spec(spec)
spec.loader.exec_module(world)


class WindowsRenderBudgetTests(unittest.TestCase):
    def test_engine_identity_probes_are_bounded_and_use_files(self):
        def version(args, *, stdout, check, timeout):
            self.assertEqual(timeout, 30)
            self.assertTrue(check)
            self.assertEqual(args[-1], "--version")
            stdout.write(b"4.7.2.stable.official.ed1daf0bf\r\n")

        with patch.object(world.subprocess, "run", side_effect=version) as run:
            self.assertEqual(world.engine_version("editor"), "4.7.2.stable.official.ed1daf0bf")
            self.assertEqual(world.engine_version("game", exported=True), "4.7.2.stable.official.ed1daf0bf")
            self.assertEqual(run.call_args.args[0], ["game", "--headless", "--version"])

    def test_failed_identity_probe_cannot_approve_a_portable(self):
        with patch.object(world.subprocess, "run", side_effect=world.subprocess.TimeoutExpired("game", 30)):
            with self.assertRaises(world.subprocess.TimeoutExpired):
                world.engine_version("game", exported=True)

    def test_only_renderers_lose_priority_and_keep_their_own_process_group(self):
        windows = SimpleNamespace(CREATE_NEW_PROCESS_GROUP=512, BELOW_NORMAL_PRIORITY_CLASS=16384)
        with patch.object(world, "os", SimpleNamespace(name="nt")), patch.object(world, "subprocess", windows):
            self.assertEqual(world.child_process_options(), {"creationflags": 512})
            self.assertEqual(world.child_process_options(background_renderer=True), {"creationflags": 512 | 16384})
        with patch.object(world, "os", SimpleNamespace(name="posix")):
            self.assertEqual(world.child_process_options(background_renderer=True), {})

    def test_affinity_reserves_one_cpu_within_the_runners_actual_mask(self):
        self.assertEqual(budget.renderer_mask(0b1111), 0b1110)
        self.assertEqual(budget.renderer_mask(0b10100), 0b10000)
        self.assertEqual(budget.renderer_mask(0b100), 0b100)
        with self.assertRaises(ValueError):
            budget.renderer_mask(0)

    def test_windows_times_include_kernel_and_user_in_milliseconds(self):
        def times(handle, created, exited, kernel, user):
            ctypes.cast(kernel, ctypes.POINTER(ctypes.c_uint64))[0] = 312500
            ctypes.cast(user, ctypes.POINTER(ctypes.c_uint64))[0] = 156250
            return True

        api = budget.WindowsProcesses.__new__(budget.WindowsProcesses)
        api.times = times
        self.assertEqual(api.cpu_ms(SimpleNamespace(_handle=12)), 46.875)

    def test_failure_before_snapshot_still_records_each_process(self):
        api = Mock()
        api.priority.side_effect = lambda handle: 32 if handle == 1 else 16384
        api.mask.side_effect = lambda process: 15 if process._handle == 1 else 14
        api.cpu_ms.side_effect = lambda process: process._handle * 10
        server, first, second = (SimpleNamespace(_handle=value) for value in (1, 2, 3))
        with tempfile.TemporaryDirectory() as name:
            path = Path(name)
            with self.assertRaisesRegex(TimeoutError, "session_swap"):
                with budget.observe_resources(path, api, server, [first, second]):
                    raise TimeoutError("session_swap")
            records = [json.loads(line) for line in (path / "windows-process-resources.jsonl").read_text().splitlines()]
        self.assertEqual(records[0]["processes"]["client2"]["affinity_mask"], 14)
        self.assertEqual(records[0]["processes"]["server"]["priority_class"], 32)
        self.assertGreaterEqual(len(records), 3)
        self.assertGreaterEqual(records[-1]["monotonic"], records[1]["monotonic"])
        self.assertEqual(records[-1]["cpu_ms"], {"server": 10, "client1": 20, "client2": 30})
