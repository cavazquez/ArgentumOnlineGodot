"""Prueba nativa corta del portable: los escenarios completos se ejecutan aparte."""

import json
import platform
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from threading import Event

from r10_world import R10World, prepare_fixture


def acceptance(steps, seconds, *, graphical, exported):
    done = {row["id"] for row in steps if row.get("passed") is True}
    passed = graphical and exported and {"platform-1", "platform-2"} <= done
    return {"test_execution_passed": passed, "functional_passed": passed}


class PlatformWorld(R10World):
    def wait_for_ready(self):
        # Son dos arranques fríos, altas y primeros frames; no el login del producto.
        budget = 180 if sys.platform == "darwin" and platform.machine() == "x86_64" else 90
        started = time.monotonic()
        ready_seconds = {}
        passed = False

        def both_ready():
            for index in (1, 2):
                if index not in ready_seconds and "INTEGRATION_WORLD: READY" in (self.output / f"godot-{index}.log").read_text():
                    ready_seconds[index] = round(time.monotonic() - started, 3)
            return len(ready_seconds) == 2

        try:
            self.wait(both_ready, "dos clientes nativos", budget)
            passed = True
        finally:
            proof = {
                "passed": passed,
                "platform": sys.platform,
                "architecture": platform.machine(),
                "startup_budget_seconds": budget,
                "elapsed_seconds": round(time.monotonic() - started, 3),
                "ready_seconds": ready_seconds,
                "login_budget_changed": False,
            }
            pending = self.output / "platform-readiness.pending"
            pending.write_text(json.dumps(proof, indent=2) + "\n")
            pending.replace(self.output / "platform-readiness.json")

    def probe_session(self, index, phase):
        # El PING viaja por la conexión TLS autenticada de cada Godot.
        started = time.monotonic()
        view = self.command(index, "session_ping", response_timeout=10)
        elapsed = view.get("session_ping_ms")
        if not isinstance(elapsed, (int, float)) or not 0 <= elapsed < 5000:
            raise RuntimeError(f"Cliente {index}: PING del juego excedió los 5 segundos")
        return {"client": index, "phase": phase, "started": started,
                "finished": time.monotonic(), "ping_ms": elapsed}

    def exercise_live_snapshot(self):
        rows = [self.probe_session(index, "before") for index in (1, 2)]
        signal = Event()
        try:
            with ThreadPoolExecutor(max_workers=1) as executor:
                future = executor.submit(self.fixture.verify_live_snapshot, on_start=signal.set)
                # Si el guardado falla antes de iniciar, conservar la excepción original.
                while not signal.wait(0.05):
                    self.check_processes()
                    if future.done():
                        return future.result()
                while True:
                    rows.extend(self.probe_session(index, "snapshot") for index in (1, 2))
                    if future.done():
                        proof = future.result()
                        break
                rows.extend(self.probe_session(index, "after") for index in (1, 2))
            overlapping = sorted({
                row["client"] for row in rows
                if row["phase"] == "snapshot"
                and row["started"] < proof["copy_finished_at"]
                and row["finished"] >= proof["copy_started_at"]
            })
            if not overlapping:
                raise RuntimeError("No hubo ningún PING de Godot durante la copia de Redis")
            proof["authenticated_session_pings"] = rows
            proof["authenticated_clients_overlapping_copy"] = overlapping
            return proof
        finally:
            (self.output / "authenticated-session-pings.json").write_text(
                json.dumps(rows, indent=2) + "\n"
            )

    def run(self, locations):
        self.wait_for_ready()
        if sys.platform == "win32":
            proof = self.exercise_live_snapshot()
            self.passed("windows-live-snapshot", "RDB del catálogo completo con dos sesiones activas", **proof)
        for index in (1, 2):
            if sys.platform == "win32":
                # Como al alternar con Alt-Tab: sólo un cliente posee el foco
                # nativo. El otro conserva su sesión y su loop de red activos.
                self.command(3 - index, "native_window", action="minimize")
                self.command(index, "native_window", action="restore")
            # Esta operación abre ventanas y prueba teclado, preferencias y audio.
            # El renderer software del runner macOS Intel puede trabajar a 1 FPS.
            # Su plazo es independiente del login y de los demás comandos (40 s).
            view = self.command(index, "platform_probe", response_timeout=90)
            probe = view.get("platform_probe", {})
            if not all(probe.get(key) is True for key in ("rendering", "audio", "input", "preferences")):
                raise RuntimeError("Portable incompleto: " + json.dumps(probe))
            self.command(index, "screenshot", path=str(self.output / f"platform-{index}.png"))
            self.passed(f"platform-{index}", "Renderizado, audio, controles y preferencias nativos", **probe)
        if sys.platform == "win32":
            pings = [self.probe_session(index, "after-platform-probe") for index in (1, 2)]
            self.passed("windows-after-native-probes", "Ambas sesiones responden después de las sondas nativas", pings=pings)
        for index in (1, 2):
            if sys.platform == "win32": self.command(index, "native_window", action="restore")
            self.command(index, "soak")
        return self.steps
