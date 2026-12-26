"""Medición por arquitectura sin firmar ni distribuir las copias temporales."""

import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).parents[1]))
import macos_size


class MacSizeTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.candidate = self.root / "candidate"
        self.app = self.candidate / "PyAO Client.app"
        self.executable = self.app / "Contents/MacOS/PyAO Client"
        self.executable.parent.mkdir(parents=True)
        self.executable.write_bytes(b"universal!")
        digest = macos_size.sha(self.executable)
        name = self.executable.relative_to(self.candidate).as_posix()
        manifest = self.candidate / "candidate-manifest.json"
        manifest.write_text(json.dumps({
            "platform": "macos", "commit": "a" * 40, "dirty": False, "files": {name: digest},
        }))
        self.proof_path = self.root / "native-proof.json"
        self.proof = {
            "platform": "macos", "passed": True, "client_commit": "a" * 40, "server_commit": "b" * 40,
            "candidate_manifest_sha256": macos_size.sha(manifest), "desktop_evidence": {"executable_sha256": digest},
        }

    def compare(self, machine, runner, *, original="arm64 x86_64", native=None):
        self.proof_path.write_text(json.dumps(dict(self.proof, native_machine=machine)))

        def inspect(command, text):
            self.assertTrue(text)
            self.assertEqual(command[:2], ["lipo", "-archs"])
            return original if command[2] == str(self.executable) else (native or machine)

        def invoke(command, check):
            self.assertTrue(check)
            if command[0] == "lipo":
                self.assertEqual(command[:-1], ["lipo", str(self.executable), "-thin", machine, "-output"])
                self.thin = Path(command[-1])
                self.assertFalse(self.thin.is_relative_to(self.candidate))
                self.thin.write_bytes(b"thin")
            else:
                self.assertEqual(command, ["codesign", "--verify", "--deep", "--strict", str(self.app)])

        with (
            patch.object(macos_size.platform, "machine", return_value=machine),
            patch.object(macos_size.subprocess, "check_output", side_effect=inspect),
            patch.object(macos_size.subprocess, "run", side_effect=invoke) as calls,
        ):
            result = macos_size.compare(self.candidate, self.proof_path, runner)
            self.assertEqual(calls.call_count, 2)
            return result

    def test_native_and_universal_sizes_on_both_macs_preserve_original_and_remove_copy(self):
        for runner, machine in (("macos-15", "arm64"), ("macos-15-intel", "x86_64")):
            with self.subTest(runner=runner):
                result = self.compare(machine, runner)
                self.assertEqual(result["native_machine"], machine)
                self.assertEqual(result["universal_bytes"], 10)
                self.assertEqual(result["native_bytes"], 4)
                self.assertEqual(result["saved_bytes"], 6)
                self.assertEqual(result["saved_percent"], 60)
                self.assertTrue(result["signature_verified"])
                self.assertEqual(self.executable.read_bytes(), b"universal!")
                self.assertFalse(self.thin.exists())
                output, summary = self.root / "sizes.json", self.root / "summary.md"
                with patch.dict(macos_size.os.environ, GITHUB_STEP_SUMMARY=str(summary)), patch("builtins.print"):
                    macos_size.report(result, output)
                self.assertEqual(json.loads(output.read_text()), result)
                self.assertIn(machine, summary.read_text())

    def test_wrong_runner_untested_binary_or_missing_architecture_are_rejected(self):
        with self.assertRaisesRegex(ValueError, "equipo"):
            self.compare("x86_64", "macos-15")
        with self.assertRaisesRegex(ValueError, "universal"):
            self.compare("x86_64", "macos-15-intel", original="x86_64")
        with self.assertRaisesRegex(ValueError, "temporal"):
            self.compare("arm64", "macos-15", native="x86_64")
        self.assertFalse(self.thin.exists())
        self.executable.write_bytes(b"different")
        with self.assertRaisesRegex(ValueError, "verificado"):
            self.compare("arm64", "macos-15")
