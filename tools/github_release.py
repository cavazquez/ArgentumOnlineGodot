"""Prepare GitHub assets from successful CI artifacts; never compile or overwrite releases."""

import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tomllib


NATIVE_RUNNERS = {
    ("linux", "x86_64"): "ubuntu-24.04",
    ("linux-arm64", "arm64"): "ubuntu-24.04-arm",
    ("windows", "x86_64"): "windows-2025",
    ("macos", "arm64"): "macos-15",
    ("macos", "x86_64"): "macos-15-intel",
}
SNAP_RUNNERS = {"amd64": "ubuntu-24.04", "arm64": "ubuntu-24.04-arm"}
MECHANICS = (
    "storage-protocol", "lottery", "classic-chat", "skills", "spells",
    "navigation", "duel", "potions", "expansion", "npc-policy", "economy", "npcs",
    "lifetime-stats", "structure-profile", "visual-sync", "equipment",
    "durable-items", "accessories", "npc-loot", "world-routes",
)
REQUIRED_JOBS = {
    "quality", "native-config", "import-and-export", "web-browser", "integration-world",
    *(f"portable-native ({target}, {runner})" for (target, _), runner in NATIVE_RUNNERS.items()),
    *(f"package-snap ({arch}, {runner})" for arch, runner in SNAP_RUNNERS.items()),
    *(f"mechanics-world ({scenario})" for scenario in MECHANICS),
}


def command(*args):
    return subprocess.check_output(args, text=True).strip()


def sha(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def version(text, role):
    if role == "server":
        return tomllib.loads(text)["project"]["version"]
    match = re.search(r'^config/version="([^"]+)"$', text, re.MULTILINE)
    if match is None:
        raise ValueError("Missing product version")
    return match[1]


def check_run(record, pages, commit, run_id, repository):
    """Evaluate only the latest result of each job within one dispatch, across all attempts."""
    if not (
        record["id"] == run_id
        and record["head_sha"] == commit
        and record["path"] == ".github/workflows/client-linux.yml"
        and record["event"] == "workflow_dispatch"
        and record["status"] == "completed"
        and record["conclusion"] == "success"
        and record["head_repository"]["full_name"] == record["repository"]["full_name"] == repository
    ):
        raise ValueError("CI run has another source, workflow, event or result")
    latest = {}
    seen = set()
    for page in pages:
        for job in page["jobs"]:
            name, attempt = job["name"], job["run_attempt"]
            if job["run_id"] != run_id or job["head_sha"] != commit or not 1 <= attempt <= record["run_attempt"]:
                raise ValueError("Job from another run, attempt or commit: " + name)
            seen.add(job["id"])
            order = (attempt, job["id"])
            if name not in latest or order > latest[name][0]:
                latest[name] = (order, job)
    if not pages or any(page["total_count"] != len(seen) for page in pages):
        raise ValueError("Incomplete job history")
    successful = {
        name for name, (_, job) in latest.items()
        if job["status"] == "completed" and job["conclusion"] == "success"
    }
    missing = sorted(REQUIRED_JOBS - successful)
    if missing:
        raise ValueError("Missing successful required jobs: " + str(missing))


def tagged_commit(repository, tag):
    """Resolve an exact tag to its commit, including annotated tags."""
    endpoint = f"repos/cavazquez/{repository}/git"
    target = json.loads(command("gh", "api", f"{endpoint}/ref/tags/{tag}"))["object"]
    while target["type"] == "tag":
        target = json.loads(command("gh", "api", f"{endpoint}/tags/{target['sha']}"))["object"]
    if target["type"] != "commit" or not re.fullmatch(r"[0-9a-f]{40}", target["sha"]):
        raise ValueError("Peer tag does not identify a commit")
    return target["sha"]


def check_peer(repository, commit, product, role):
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise ValueError("Expected the full peer commit")
    base = f"repos/cavazquez/{repository}"
    filename = "project.godot" if role == "client" else "pyproject.toml"
    peer = json.loads(command("gh", "api", f"{base}/contents/{filename}?ref={commit}"))
    if version(base64.b64decode(peer["content"]).decode(), role) != product:
        raise ValueError("Client and server versions differ")
    if command("gh", "api", f"{base}/compare/{commit}...main", "--jq", ".merge_base_commit.sha") != commit:
        raise ValueError("Peer commit is not merged into main")


def preflight(tag, role):
    if re.fullmatch(r"v\d+\.\d+\.\d+(?:(?:a|b|rc)\d+)?", tag) is None:
        raise ValueError("Expected a product tag such as v1.0.0rc3")
    commit = command("git", "rev-parse", "refs/tags/" + tag + "^{commit}")
    subprocess.run(["git", "merge-base", "--is-ancestor", commit, "origin/main"], check=True)
    filename = "pyproject.toml" if role == "server" else "project.godot"
    product = version(command("git", "show", commit + ":" + filename), role)
    if tag != "v" + product:
        raise ValueError("Tag and source version differ")
    peer_role = "client" if role == "server" else "server"
    peer_repo = "ArgentumOnlineGodot" if role == "server" else "pyao-server"
    peer_commit = tagged_commit(peer_repo, tag)
    check_peer(peer_repo, peer_commit, product, peer_role)
    result = {
        "commit": commit,
        "peer_commit": peer_commit,
        "version": product,
        "prerelease": str(bool(re.search(r"[ab]|rc", product))).lower(),
    }
    with Path(os.environ["GITHUB_OUTPUT"]).open("a") as stream:
        for key, value in result.items():
            stream.write(f"{key}={value}\n")
    with Path(os.environ["GITHUB_ENV"]).open("a") as stream:
        for key, value in result.items():
            stream.write(f"RELEASE_{key.upper()}={value}\n")


def identity(record, product, commit):
    if record.get("version") != product or record.get("commit") != commit or record.get("dirty") is not False:
        raise ValueError("Artifact provenance differs from the clean tagged source")


def snapshot(directory):
    product = version(Path("project.godot").read_text(), "client")
    record = {"version": product, "commit": command("git", "rev-parse", "HEAD"),
              "dirty": bool(command("git", "status", "--porcelain")),
              "files": {"pyao-client.x86_64": sha(directory / "pyao-client.x86_64")}}
    if record["dirty"]:
        raise ValueError("Native export must come from a clean source")
    (directory / "release-manifest.json").write_text(json.dumps(record, indent=2) + "\n")


def prepare(incoming, output, product, commit, role, peer_commit):
    if output.exists():
        raise ValueError("Output already exists; assets are immutable")
    if not all(re.fullmatch(r"[0-9a-f]{40}", value) for value in (commit, peer_commit)):
        raise ValueError("Both tagged commits are required")
    server_commit, client_commit = (commit, peer_commit) if role == "server" else (peer_commit, commit)
    if role == "client":
        native = incoming / "native"
        record = json.loads((native / "release-manifest.json").read_text())
        identity(record, product, commit)
        executable = native / "pyao-client.x86_64"
        if record["files"] != {executable.name: sha(executable)}:
            raise ValueError("Native executable changed after CI")
        arches = ["amd64", "arm64"]
    else:
        native = incoming / "distribution"
        record = json.loads((native / "manifest.json").read_text())
        if record["version"] != product or not record["verified_install"]:
            raise ValueError("Distribution was not validated for this version")
        arches = ["amd64", "arm64"]
    snaps = []
    for arch in arches:
        folder = incoming / arch
        proof = json.loads((folder / "snap/pyao-source.json").read_text())
        identity(proof, product, commit)
        actual_arch = proof["architecture"] if role == "server" else proof["toolchain"]["architecture"]
        if actual_arch != arch:
            raise ValueError("Wrong Snap architecture")
        name = "pyao" if role == "server" else "pyao-client"
        snap = folder / f"{name}_{product}_{arch}.snap"
        sums = folder / ("artifacts/SHA256SUMS" if role == "server" else "build/snap-sha256.txt")
        if sums.read_text().split() != [sha(snap), snap.name]:
            raise ValueError("Snap changed after CI")
        if role == "client":
            tested = json.loads((folder / "build/snap-native-verification/result.json").read_text())
            if (
                tested.get("regression_passed") is not True
                or tested.get("installed_snap_ui") is not True
                or tested.get("client_commit") != client_commit
                or tested.get("server_commit") != server_commit
            ):
                raise ValueError("Snap was not tested with both tagged commits")
        snaps.append(snap)
    if role == "client":
        platforms = set()
        portables = {}
        for metadata in sorted((incoming / "portables").rglob("pyao-client-*.json")):
            portable = json.loads(metadata.read_text())
            identity(portable, product, commit)
            if portable.get("server_commit") != server_commit:
                raise ValueError("Portable tested against a different server commit: " + metadata.name)
            target = portable["platform"]
            machine = portable.get("native_machine", "").lower()
            machine = {"amd64": "x86_64", "aarch64": "arm64"}.get(machine, machine)
            platform = (target, machine)
            if platform not in NATIVE_RUNNERS and platform != ("web", ""):
                raise ValueError("Unexpected portable platform or architecture: " + metadata.name)
            suffix = f"macos-{machine}" if target == "macos" else target
            expected = f"pyao-client-{product}-{suffix}"
            if metadata.name != expected + ".json" or portable["archive"] != expected + ".zip":
                raise ValueError("Portable filename and architecture differ: " + metadata.name)
            archive = metadata.parent / portable["archive"]
            if portable.get("verified") is not True or archive.name != portable["archive"] or not archive.is_file() or sha(archive) != portable.get("sha256"):
                raise ValueError("Portable no verificado o alterado después del test nativo")
            if archive.name in portables or metadata.name in portables:
                raise ValueError("Nombre portable repetido entre plataformas")
            platforms.add(platform)
            portables[archive.name] = archive
            portables[metadata.name] = metadata
        if platforms != set(NATIVE_RUNNERS) | {("web", "")}:
            raise ValueError("Faltan distribuciones verificadas de la entrega coordinada")
        output.mkdir(parents=True)
        for name, source in portables.items():
            shutil.copyfile(source, output / name)
    else:
        output.mkdir(parents=True)
        for item in record["files"]:
            name = item["name"]
            if Path(name).name != name or sha(native / name) != item["sha256"]:
                raise ValueError("Invalid distribution hash or filename")
            if name not in (f"pyao_server-{product}-py3-none-any.whl", f"pyao_server-{product}.tar.gz"):
                raise ValueError("Unexpected distribution filename")
            shutil.copyfile(native / name, output / name)
        if len(record["files"]) != 2 or len(list(output.iterdir())) != 2:
            raise ValueError("A wheel and sdist are required")
    for snap in snaps:
        shutil.copyfile(snap, output / snap.name)
    proof = {
        "version": product,
        "commit": commit,
        "server_commit": server_commit,
        "client_commit": client_commit,
        "files": {p.name: sha(p) for p in sorted(output.iterdir())},
    }
    (output / "release-manifest.json").write_text(json.dumps(proof, indent=2) + "\n")
    (output / "SHA256SUMS").write_text("".join(f"{sha(p)}  {p.name}\n" for p in sorted(output.iterdir())))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=["preflight", "check-run", "snapshot", "prepare"])
    parser.add_argument("--role", choices=["server", "client"], default="client")
    parser.add_argument("--tag")
    parser.add_argument("--commit")
    parser.add_argument("--peer-commit")
    parser.add_argument("--version")
    parser.add_argument("--run", type=Path)
    parser.add_argument("--jobs", type=Path)
    parser.add_argument("--run-id", type=int)
    parser.add_argument("--repository")
    parser.add_argument("--directory", type=Path, default=Path("build"))
    parser.add_argument("--output", type=Path, default=Path("release-dist"))
    args = parser.parse_args()
    if args.operation == "preflight":
        preflight(args.tag, args.role)
    elif args.operation == "check-run":
        check_run(json.loads(args.run.read_text()), json.loads(args.jobs.read_text()), args.commit, args.run_id, args.repository)
    elif args.operation == "snapshot":
        snapshot(args.directory)
    else:
        if not args.commit or not args.peer_commit:
            parser.error("prepare requires --commit and --peer-commit")
        prepare(args.directory, args.output, args.version, args.commit, args.role, args.peer_commit)
