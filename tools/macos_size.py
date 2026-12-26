"""Compare a tested universal Mach-O with its native slice, leaving the app intact."""

import argparse
import json
import os
from pathlib import Path
import platform
import subprocess
import tempfile

from github_release import NATIVE_RUNNERS, sha


MAC_RUNNERS = {runner: arch for (target, arch), runner in NATIVE_RUNNERS.items() if target == "macos"}


def architectures(executable):
    return sorted(subprocess.check_output(["lipo", "-archs", str(executable)], text=True).split())


def measure(executable, machine):
    """Only thin a temporary copy. The tested, signed bundle is always distributed unchanged."""
    universal = architectures(executable)
    if universal != sorted(MAC_RUNNERS.values()) or machine not in universal:
        raise ValueError("El ejecutable universal debe contener exactamente arm64 y x86_64")
    original_sha = sha(executable)
    original_size = executable.stat().st_size
    with tempfile.TemporaryDirectory(prefix="pyao-mac-") as temporary:
        thin = Path(temporary) / executable.name
        subprocess.run(["lipo", str(executable), "-thin", machine, "-output", str(thin)], check=True)
        if architectures(thin) != [machine]:
            raise ValueError("La copia temporal no contiene sólo la arquitectura nativa")
        native_size = thin.stat().st_size
        native_sha = sha(thin)
    if not 0 < native_size < original_size or sha(executable) != original_sha:
        raise ValueError("Tamaños inválidos o ejecutable original alterado")
    return {
        "universal_architectures": universal, "universal_bytes": original_size,
        "universal_sha256": original_sha, "native_machine": machine,
        "native_bytes": native_size, "native_sha256": native_sha,
        "saved_bytes": original_size - native_size,
        "saved_percent": round(100 * (original_size - native_size) / original_size, 2),
    }


def compare(candidate, proof_path, runner):
    machine = platform.machine()
    manifest = candidate / "candidate-manifest.json"
    record = json.loads(manifest.read_text())
    proof = json.loads(proof_path.read_text())
    if not (
        MAC_RUNNERS[runner] == machine == proof["native_machine"]
        and record["platform"] == proof["platform"] == "macos"
        and record["commit"] == proof["client_commit"]
        and record["dirty"] is False and proof["passed"] is True
        and proof["candidate_manifest_sha256"] == sha(manifest)
    ):
        raise ValueError("El equipo, candidato y prueba nativa no coinciden")
    executable, = [p for p in candidate.glob("*.app/Contents/MacOS/*") if p.is_file()]
    name = executable.relative_to(candidate).as_posix()
    if not sha(executable) == record["files"][name] == proof["desktop_evidence"]["executable_sha256"]:
        raise ValueError("El ejecutable no coincide con el verificado")
    sizes = measure(executable, machine)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(executable.parents[2])], check=True)
    return {
        "client_commit": record["commit"], "server_commit": proof["server_commit"],
        "runner": runner, "executable": name, "signature_verified": True, **sizes,
    }


def report(result, output):
    data = json.dumps(result, indent=2)
    output.write_text(data + "\n")
    print(data)
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with Path(summary).open("a", encoding="utf-8") as stream:
            stream.write(
                f"### macOS {result['native_machine']}\n\n"
                f"El ejecutable universal firmado ocupa {result['universal_bytes']:,} bytes. "
                f"La copia temporal de una arquitectura ocupa {result['native_bytes']:,} bytes "
                f"({result['saved_percent']} % menos). Sólo se distribuye el universal.\n"
            )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--candidate", type=Path, required=True)
    parser.add_argument("--runner", choices=MAC_RUNNERS, required=True)
    parser.add_argument("--proof", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if args.output.resolve().is_relative_to(args.candidate.resolve()):
        parser.error("El informe debe quedar fuera del candidato")
    report(compare(args.candidate, args.proof, args.runner), args.output)
