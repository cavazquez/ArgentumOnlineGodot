#!/usr/bin/env python3
"""Prueba los bytes del candidato nativo en una carpeta con espacios y sin editor."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
from datetime import UTC, datetime

from portable_temp import portable_runtime

from runtime_log import classify_runtime_log

ROOT = Path(__file__).resolve().parents[1]


def checkpoint(output, stage):
    """Dejar el último hito del ensayo aunque el runner interrumpa el paso."""
    event = {"at": datetime.now(UTC).isoformat(), "stage": stage}
    with (output / "portable-stages.jsonl").open("a", encoding="utf-8") as stream:
        print(json.dumps(event), file=stream)
    print("PYAO_PORTABLE", stage, flush=True)


def sha(path):
    with path.open("rb") as stream: return hashlib.file_digest(stream, "sha256").hexdigest()


def platform_requirements(steps):
    """Cada cliente acredita su UI; otras sondas conservan su propio requisito."""
    identifiers = {"platform-1", "platform-2"}
    probes = [row for row in steps if row.get("id") in identifiers]
    if len(probes) != 2 or {row["id"] for row in probes} != identifiers:
        raise ValueError("Falta una sonda nativa única para cada cliente")
    if any(row.get("passed") is not True for row in steps):
        raise ValueError("Una sonda nativa o auxiliar falló")
    return {
        check: all(row.get("observations", {}).get(check) is True for row in probes)
        for check in ("rendering", "audio", "input", "preferences")
    }


def verify_desktop(executable, target, output):
    """Usa los mismos bytes del portable, con una entrada y perfil aislados."""
    profile = "PyAO-tray-validation-" + executable.parent.parent.name
    config = '[application]\nrun/main_scene="res://tests/desktop_tray_smoke.tscn"\nconfig/use_custom_user_dir=true\nconfig/custom_user_dir_name=' + json.dumps(profile) + '\n'
    (executable.parent / "override.cfg").write_text(config)
    if target == "macos":
        (executable.parent.parent / "Resources/override.cfg").write_text(config)
    environment = dict(os.environ, PYAO_DESKTOP_SCREENSHOT=str(output / "desktop.png"))
    for suffix in ("DATA", "CONFIG", "CACHE"):
        folder = executable.parent / ("desktop-" + suffix.lower())
        folder.mkdir(exist_ok=True)
        environment[f"XDG_{suffix}_HOME"] = str(folder)
    if target in {"linux", "linux-arm64"}: environment["PYAO_DESKTOP_ALLOW_NO_HOST"] = "1"
    with (output / "desktop.log").open("wb") as stream:
        subprocess.run([str(executable), "--rendering-method", "gl_compatibility", "--audio-driver", "Dummy", "--max-fps", "30"], cwd=executable.parent, env=environment, stdout=stream, stderr=subprocess.STDOUT, check=True, timeout=40)
    log = (output / "desktop.log").read_text()
    host = "DESKTOP_TRAY: PASS" in log
    fallback = target in {"linux", "linux-arm64"} and "DESKTOP_TRAY_FALLBACK: PASS" in log
    if not classify_runtime_log(log)["passed"] or not (host or fallback):
        raise ValueError("La integración de escritorio del portable no pasó")
    return {"passed": True, "host_available": host, "accessible_without_host": fallback, "executable_sha256": sha(executable)}


def verify_early_close(executable, target, output):
    """Cierra la entrada de producción mientras su introducción Ogg está activa."""
    config = '[application]\nrun/main_scene="res://Main.tscn"\n'
    (executable.parent / "override.cfg").write_text(config)
    if target == "macos":
        (executable.parent.parent / "Resources/override.cfg").write_text(config)
    log_path = output / "early-close.log"
    with log_path.open("wb") as stream:
        subprocess.run([str(executable), "--rendering-method", "gl_compatibility", "--audio-driver", "Dummy", "--max-fps", "240", "--quit-after", "45", "--verbose"], cwd=executable.parent, stdout=stream, stderr=subprocess.STDOUT, check=True, timeout=90)
    log = log_path.read_text(errors="replace")
    if not classify_runtime_log(log)["passed"] or "res://Assets/Music/1.ogg" not in log:
        raise ValueError("El cierre durante la introducción dejó errores o no ejercitó la música")
    return {"passed": True, "introduction_loaded": True, "log_sha256": sha(log_path)}


def smoke(candidate, server, engine, output, redis_runtime, server_bundle=None, server_wheel=None):
    record = json.loads((candidate / "candidate-manifest.json").read_text())
    target = record["platform"]
    expected = {"windows": "Windows", "linux": "Linux", "linux-arm64": "Linux", "macos": "Darwin"}.get(target)
    if platform.system() != expected or record["dirty"]:
        raise ValueError("Se requiere el sistema nativo del candidato y fuentes limpias")
    if target == "linux-arm64" and platform.machine().lower() not in {"aarch64", "arm64"}:
        raise ValueError("ARM64 requiere un runner ARM64 nativo")
    for name, digest in record["files"].items():
        if sha(candidate / name) != digest: raise ValueError("Candidato alterado: " + name)
    output.mkdir(parents=True, exist_ok=False)
    checkpoint(output, "copy")
    with portable_runtime(output) as temporary:
        runtime = Path(temporary) / "Cliente listo"
        shutil.copytree(candidate, runtime)
        pattern = {"windows": "pyao-client.exe", "linux": "pyao-client.x86_64", "linux-arm64": "pyao-client.arm64", "macos": "*.app/Contents/MacOS/*"}[target]
        matches = [path for path in runtime.glob(pattern) if path.is_file()]
        if len(matches) != 1: raise ValueError("Ejecutable nativo ambiguo")
        executable = matches[0]
        if target == "macos":
            subprocess.run(["codesign", "--verify", "--deep", "--strict", str(next(runtime.glob("*.app")))], check=True)
        executable.chmod(0o755)
        # Sólo la entrada de aceptación cambia; ejecutable y recursos son los del portable.
        override = executable.parent / "override.cfg"
        shutil.copy2(ROOT / "tests/r10-export.cfg", override)
        if target == "macos": shutil.copy2(override, executable.parent.parent / "Resources/override.cfg")
        (executable.parent / "provenance.json").write_text(json.dumps({"commit": record["commit"], "clean_before_export": True, "files": {executable.name: sha(executable), "override.cfg": sha(override)}}))
        proof_dir = output / "two-clients"
        command = [sys.executable, str(ROOT / "tools/integration-world.py"), "--scenario", "platform", "--server-project", str(server), "--godot", str(engine), "--client-executable", str(executable), "--output", str(proof_dir), "--seconds", "20"]
        if server_bundle:
            command += ["--server-bundle", str(server_bundle), "--wheel", str(server_wheel)]
        else:
            command += ["--source"]
        if redis_runtime: command += ["--redis-runtime", str(redis_runtime)]
        if target == "windows": command += ["--server-profile"]
        checkpoint(output, "two-clients")
        subprocess.run(command, cwd=runtime, check=True)
        checkpoint(output, "verify-gameplay")
        result = json.loads((proof_dir / "result.json").read_text())
        steps = json.loads((proof_dir / "r10-scenarios.json").read_text())
        verified = result.get("regression_passed") is True and result.get("native_export") is True and result.get("tls") is True
        proof = {"passed": verified, "platform": target, "client_commit": record["commit"], "server_commit": result["server_commit"], "candidate_manifest_sha256": sha(candidate / "candidate-manifest.json"), "login": verified, "outside_checkout": not runtime.is_relative_to(ROOT), "native_system": platform.platform(), "native_machine": platform.machine()}
        proof.update(platform_requirements(steps))
        checkpoint(output, "desktop")
        proof["desktop_evidence"] = verify_desktop(executable, target, output)
        proof["desktop"] = proof["desktop_evidence"]["passed"]
        checkpoint(output, "close-during-intro")
        proof["early_close"] = verify_early_close(executable, target, output)
        if not all(proof[key] is True for key in ("passed", "login", "rendering", "audio", "input", "preferences", "outside_checkout", "desktop")):
            raise ValueError("La prueba nativa no acredita todos los requisitos")
        checkpoint(output, "cleanup")
    proof["temporary_cleanup"] = json.loads((output / "portable-cleanup.json").read_text())
    checkpoint(output, "write-proof")
    (output / "native-proof.json").write_text(json.dumps(proof, indent=2) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ("candidate", "server", "godot", "output"): parser.add_argument("--" + key, type=Path, required=True)
    parser.add_argument("--redis-runtime", type=Path)
    parser.add_argument("--server-bundle", type=Path)
    parser.add_argument("--server-wheel", type=Path)
    args = parser.parse_args()
    if bool(args.server_bundle) != bool(args.server_wheel): parser.error("El servidor privado requiere --server-bundle y --server-wheel")
    smoke(args.candidate.resolve(), args.server.resolve(), args.godot.resolve(), args.output.resolve(), args.redis_runtime.resolve() if args.redis_runtime else None, args.server_bundle.resolve() if args.server_bundle else None, args.server_wheel.resolve() if args.server_wheel else None)
