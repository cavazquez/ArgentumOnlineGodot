"""Release provenance must fail closed without building any game executable."""

import base64
import copy
import importlib.util
import json
from pathlib import Path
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
        self.run = {"head_sha": self.commit, "path": ".github/workflows/client-linux.yml",
                    "event": "workflow_dispatch", "status": "completed", "conclusion": "success",
                    "head_repository": {"full_name": "owner/repo"}, "repository": {"full_name": "owner/repo"}}
        self.jobs = {"jobs": [{"name": "package-snap", "conclusion": "success"}]}

    def test_successful_manual_run(self):
        release.check_run(self.run, self.jobs, self.commit, "client-linux.yml", ["package-snap"])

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
        for key, value in [("head_sha", "b" * 40), ("event", "pull_request"),
                           ("path", ".github/workflows/other.yml"), ("conclusion", "failure"),
                           ("status", "in_progress"), ("head_repository", {"full_name": "fork/repo"})]:
            with self.subTest(key=key), self.assertRaises(ValueError):
                record = copy.deepcopy(self.run)
                record[key] = value
                release.check_run(record, self.jobs, self.commit, "client-linux.yml", ["package-snap"])

    def test_skipped_packaging_does_not_qualify_as_a_release(self):
        self.jobs["jobs"][0]["conclusion"] = "skipped"
        with self.assertRaises(ValueError):
            release.check_run(self.run, self.jobs, self.commit, "client-linux.yml", ["package-snap"])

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
        for platform in ("windows", "macos", "linux", "linux-arm64", "web"):
            archive = portables / f"pyao-client-1.0.0rc7-{platform}.zip"
            archive.write_bytes(platform.encode())
            archive.with_suffix(".json").write_text(json.dumps({
                **source, "server_commit": self.peer, "platform": platform, "verified": True,
                "archive": archive.name, "sha256": release.sha(archive),
            }))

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
            self.assertEqual(len(manifest["files"]), 12)
            self.assertIn(release.sha(output / "release-manifest.json"), (output / "SHA256SUMS").read_text())
