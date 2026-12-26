"""Release provenance must fail closed without building any game executable."""

import base64
import importlib.util
import json
from pathlib import Path
import re
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("github_release", Path(__file__).parents[1] / "github_release.py")
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.commit = "a" * 40
        self.peer = "b" * 40
        self.run = {"id": 11, "run_attempt": 1, "head_sha": self.commit, "path": ".github/workflows/client-linux.yml",
                    "event": "workflow_dispatch", "status": "completed", "conclusion": "success",
                    "head_repository": {"full_name": "owner/repo"}, "repository": {"full_name": "owner/repo"}}
        self.jobs = [
            {"name": name, "status": "completed", "conclusion": "success", "id": job_id,
             "head_sha": self.commit, "run_id": 11, "run_attempt": 1}
            for job_id, name in enumerate(sorted(release.REQUIRED_JOBS), 1)
        ]

    def check(self, *groups):
        groups = groups or (self.jobs,)
        count = sum(len(group) for group in groups)
        pages = [{"total_count": count, "jobs": group} for group in groups]
        release.check_run(self.run, pages, self.commit, 11, "owner/repo")

    def test_successful_manual_run(self):
        self.check()

    def test_required_matrix_matches_workflow(self):
        workflow = (Path(__file__).parents[2] / ".github/workflows/client-linux.yml").read_text()
        native = re.findall(r'"target": "([^"]+)", "runner": "([^"]+)"', workflow)
        snaps = re.findall(r'\{arch: (\S+), runner: (\S+), snapcraft_revision:', workflow)
        scenarios = next(line for line in workflow.splitlines() if line.strip().startswith("scenario:"))
        mechanics = json.loads(re.findall(r"'(\[.*?\])'", scenarios)[-1])
        self.assertEqual((len(native), len(snaps), len(mechanics)), (5, 2, 20))
        required = {
            "quality", "import-and-export", "web-browser", "integration-world", "native-config",
            *(f"portable-native ({target}, {runner})" for target, runner in native),
            *(f"package-snap ({arch}, {runner})" for arch, runner in snaps),
            *(f"mechanics-world ({scenario})" for scenario in mechanics),
        }
        self.assertEqual(len(required), 32)
        self.assertEqual(release.REQUIRED_JOBS, required)

    def test_snap_can_build_without_mac_but_a_queued_mac_blocks_publication(self):
        workflow = (Path(__file__).parents[2] / ".github/workflows/client-linux.yml").read_text()
        jobs = dict(re.findall(r"^  ([\w-]+):\n(.*?)(?=^  [\w-]+:|\Z)", workflow, re.MULTILINE | re.DOTALL))
        package_gate = "    if: github.event_name == 'workflow_dispatch' && inputs.build_packages"
        for name in ("package-snap", "integration-world"):
            self.assertIn(package_gate, jobs[name].splitlines())
        self.assertIn("    needs: [import-and-export, web-browser]", jobs["package-snap"].splitlines())
        self.assertIn("    needs: package-snap", jobs["integration-world"].splitlines())
        self.assertIn("    needs: quality", jobs["import-and-export"].splitlines())
        self.assertNotIn("    needs:", jobs["web-browser"])
        self.assertIn("(inputs.build_packages || inputs.test_gameplay == 'all')", jobs["web-browser"])
        for name in ("native-config", "portable-native"):
            self.assertIn("(inputs.build_packages || inputs.native_only)", jobs[name])
        intel = next(job for job in self.jobs if "macos-15-intel" in job["name"])
        intel.update(status="queued", conclusion=None)
        with self.assertRaisesRegex(ValueError, "macos-15-intel"):
            self.check()

    def test_each_job_is_mandatory_and_must_be_successful(self):
        for index, job in enumerate(self.jobs):
            rest = self.jobs[:index] + self.jobs[index + 1:]
            for conclusion in (None, "cancelled", "skipped", "failure"):
                records = rest if conclusion is None else [*rest, dict(job, conclusion=conclusion)]
                with self.subTest(name=job["name"], conclusion=conclusion), self.assertRaisesRegex(
                    ValueError, re.escape(job["name"])
                ):
                    self.check(records)

    def test_retry_keeps_unrepeated_successes_and_uses_latest_attempt_even_out_of_order(self):
        self.run["run_attempt"] = 2
        mac = next(job for job in self.jobs if job["name"] == "portable-native (macos, macos-15-intel)")
        retry = dict(mac, id=901, run_attempt=2)
        mac["conclusion"] = "failure"
        self.check([retry], self.jobs)
        self.check(self.jobs, [retry])
        mac["conclusion"] = "success"
        for status, conclusion in [("queued", None), ("in_progress", None), ("completed", "cancelled")]:
            with self.subTest(status=status), self.assertRaisesRegex(ValueError, "macos-15-intel"):
                self.check([dict(retry, status=status, conclusion=conclusion)], self.jobs)

    def test_wrong_run_commit_attempt_and_incomplete_pages_are_rejected(self):
        for field, value in [("run_id", 99), ("head_sha", self.peer), ("run_attempt", 2)]:
            with self.subTest(field=field), self.assertRaisesRegex(ValueError, "another run"):
                self.check([dict(self.jobs[0], **{field: value}), *self.jobs[1:]])
        with self.assertRaisesRegex(ValueError, "Incomplete job history"):
            release.check_run(self.run, [{"jobs": self.jobs, "total_count": 150}], self.commit, 11, "owner/repo")

    def test_preflight_exports_the_exact_tagged_pair(self):
        tag = json.dumps({"object": {"type": "commit", "sha": self.peer}})
        local = 'config/version="1.0.0rc7"'
        peer = b'[project]\nversion="1.0.0rc7"'
        contents = json.dumps({"content": base64.b64encode(peer).decode()})
        with tempfile.TemporaryDirectory() as temp:
            env, output = Path(temp) / "env", Path(temp) / "output"
            with (
                patch.dict(release.os.environ, GITHUB_ENV=str(env), GITHUB_OUTPUT=str(output)),
                patch.object(release.subprocess, "run") as merge,
                patch.object(release, "command", side_effect=[self.commit, local, tag, contents, self.peer]) as api,
            ):
                release.preflight("v1.0.0rc7", "client")
            merge.assert_called_once_with(["git", "merge-base", "--is-ancestor", self.commit, "origin/main"], check=True)
            self.assertIn("pyao-server/git/ref/tags/v1.0.0rc7", api.call_args_list[2].args[-1])
            self.assertIn("RELEASE_COMMIT=" + self.commit, env.read_text().splitlines())
            self.assertIn("RELEASE_PEER_COMMIT=" + self.peer, env.read_text().splitlines())
            self.assertIn("peer_commit=" + self.peer, output.read_text().splitlines())

    def test_annotated_tag_uses_the_commit_not_the_tag_object(self):
        tag = json.dumps({"object": {"type": "tag", "sha": "c" * 40}})
        commit = json.dumps({"object": {"type": "commit", "sha": self.peer}})
        with patch.object(release, "command", side_effect=[tag, commit]) as api:
            self.assertEqual(release.tagged_commit("peer", "v1.0.0rc7"), self.peer)
        self.assertTrue(api.call_args_list[0].args[-1].endswith("/git/ref/tags/v1.0.0rc7"))
        self.assertTrue(api.call_args_list[1].args[-1].endswith("/git/tags/" + "c" * 40))

    def test_peer_must_be_merged_and_read_by_sha(self):
        product = "1.0.0rc7"
        text = b'config/version="1.0.0rc7"'
        contents = json.dumps({"content": base64.b64encode(text).decode()})
        with patch.object(release, "command", side_effect=[contents, "c" * 40]) as api:
            with self.assertRaisesRegex(ValueError, "not merged"):
                release.check_peer("peer", self.peer, product, "client")
        self.assertTrue(api.call_args_list[0].args[-1].endswith("?ref=" + self.peer))

    def test_wrong_source_event_workflow_and_result_are_rejected(self):
        for key, value in [("id", 12), ("head_sha", "b" * 40), ("event", "pull_request"),
                           ("path", ".github/workflows/other.yml"), ("conclusion", "failure"),
                           ("status", "in_progress"), ("head_repository", {"full_name": "fork/repo"})]:
            with self.subTest(key=key), self.assertRaises(ValueError):
                with patch.dict(self.run, {key: value}):
                    self.check()

    def test_provenance_requires_same_version_commit_and_clean_source(self):
        record = {"version": "1.0.0rc3", "commit": self.commit, "dirty": False}
        release.identity(record, "1.0.0rc3", self.commit)
        for key, value in [("version", "1.0.0rc2"), ("commit", "b" * 40), ("dirty", True), ("dirty", None)]:
            with self.subTest(key=key), self.assertRaises(ValueError):
                release.identity(dict(record, **{key: value}), "1.0.0rc3", self.commit)

    def test_changed_native_artifact_is_rejected_before_packaging(self):
        with tempfile.TemporaryDirectory() as temp:
            incoming = Path(temp) / "incoming"
            native = incoming / "native"
            native.mkdir(parents=True)
            (native / "pyao-client.x86_64").write_text("synthetic test fixture")
            (native / "release-manifest.json").write_text(json.dumps({
                "version": "1.0.0rc3", "commit": self.commit, "dirty": False,
                "files": {"pyao-client.x86_64": "0" * 64},
            }))
            output = Path(temp) / "out"
            with self.assertRaisesRegex(ValueError, "changed"):
                release.prepare(incoming, output, "1.0.0rc3", self.commit, "client", self.peer)
            self.assertFalse(output.exists())

    def test_existing_output_is_never_overwritten(self):
        with tempfile.TemporaryDirectory() as temp, self.assertRaisesRegex(ValueError, "exists"):
            release.prepare(Path("unused"), Path(temp), "1.0.0rc3", self.commit, "client", self.peer)

    def artifacts(self, incoming):
        source = {"version": "1.0.0rc7", "commit": self.commit, "dirty": False}
        native = incoming / "native"
        native.mkdir(parents=True)
        executable = native / "pyao-client.x86_64"
        executable.write_bytes(b"native")
        (native / "release-manifest.json").write_text(json.dumps({
            **source, "files": {executable.name: release.sha(executable)},
        }))
        for arch in ("amd64", "arm64"):
            folder = incoming / arch
            (folder / "snap").mkdir(parents=True)
            (folder / "build/snap-native-verification").mkdir(parents=True)
            (folder / "snap/pyao-source.json").write_text(json.dumps({
                **source, "toolchain": {"architecture": arch},
            }))
            snap = folder / f"pyao-client_1.0.0rc7_{arch}.snap"
            snap.write_bytes(arch.encode())
            (folder / "build/snap-sha256.txt").write_text(f"{release.sha(snap)}  {snap.name}\n")
            (folder / "build/snap-native-verification/result.json").write_text(json.dumps({
                "regression_passed": True, "installed_snap_ui": True,
                "client_commit": self.commit, "server_commit": self.peer,
            }))
        portables = incoming / "portables"
        portables.mkdir()
        for platform, machine in (("windows", "AMD64"), ("macos", "arm64"), ("macos", "x86_64"),
                                  ("linux", "x86_64"), ("linux-arm64", "aarch64"), ("web", "")):
            suffix = f"macos-{machine}" if platform == "macos" else platform
            archive = portables / f"pyao-client-1.0.0rc7-{suffix}.zip"
            archive.write_bytes(suffix.encode())
            archive.with_suffix(".json").write_text(json.dumps({
                **source, "server_commit": self.peer, "platform": platform, "verified": True,
                **({"native_machine": machine} if machine else {}),
                "archive": archive.name, "sha256": release.sha(archive),
            }))

    def test_missing_or_mislabeled_portable_cannot_be_replaced_by_another_architecture(self):
        with tempfile.TemporaryDirectory() as temp:
            incoming = Path(temp) / "incoming"
            self.artifacts(incoming)
            output = Path(temp) / "out"
            for target in ("macos-arm64", "macos-x86_64", "linux-arm64", "linux", "windows"):
                path = incoming / f"portables/pyao-client-1.0.0rc7-{target}.json"
                original = json.loads(path.read_text())
                opposite = "x86_64" if target.endswith("arm64") else "arm64"
                path.write_text(json.dumps(dict(original, native_machine=opposite)))
                with self.subTest(target=target), self.assertRaisesRegex(ValueError, "architecture"):
                    release.prepare(incoming, output, "1.0.0rc7", self.commit, "client", self.peer)
                path.unlink()
                with self.subTest(missing=target), self.assertRaisesRegex(ValueError, "Faltan"):
                    release.prepare(incoming, output, "1.0.0rc7", self.commit, "client", self.peer)
                self.assertFalse(output.exists())
                path.write_text(json.dumps(original))

    def test_same_version_different_server_or_missing_server_block_release(self):
        with tempfile.TemporaryDirectory() as temp:
            incoming = Path(temp) / "incoming"
            self.artifacts(incoming)
            for relative in ("portables/pyao-client-1.0.0rc7-windows.json",
                             "portables/pyao-client-1.0.0rc7-web.json",
                             "arm64/build/snap-native-verification/result.json"):
                path = incoming / relative
                original = json.loads(path.read_text())
                for stale in (None, "c" * 40):
                    with self.subTest(file=relative, stale=stale):
                        path.write_text(json.dumps({**original, "server_commit": stale}))
                        output = Path(temp) / "out"
                        with self.assertRaisesRegex(ValueError, "server commit|tagged commits"):
                            release.prepare(incoming, output, "1.0.0rc7", self.commit, "client", self.peer)
                        self.assertFalse(output.exists())
                path.write_text(json.dumps(original))

    def test_verified_release_records_the_exact_pair(self):
        with tempfile.TemporaryDirectory() as temp:
            incoming = Path(temp) / "incoming"
            self.artifacts(incoming)
            output = Path(temp) / "out"
            release.prepare(incoming, output, "1.0.0rc7", self.commit, "client", self.peer)
            manifest = json.loads((output / "release-manifest.json").read_text())
            self.assertEqual(manifest["client_commit"], self.commit)
            self.assertEqual(manifest["server_commit"], self.peer)
            self.assertEqual(len(manifest["files"]), 14)
            self.assertIn(release.sha(output / "release-manifest.json"), (output / "SHA256SUMS").read_text())
