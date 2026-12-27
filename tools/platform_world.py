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
    render_budget = None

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

    def probe_session(self, index, phase, operation="session_ping"):
        # PING mide el TCP/TLS autenticado; mover un objeto espera el ACK
        # de una transacción real en el Redis del servidor.
        started = time.monotonic()
        view = self.command(index, operation, response_timeout=10)
        field = "session_ping_ms" if operation == "session_ping" else "inventory_swap_ms"
        elapsed = view.get(field)
        if type(elapsed) not in (int, float) or not 0 <= elapsed < 5000:
            raise RuntimeError(f"Cliente {index}: {operation} excedió los 5 segundos")
        return {"client": index, "phase": phase, "operation": operation,
                "started": started, "finished": time.monotonic(), "latency_ms": elapsed}

    def exercise_live_snapshot(self):
        rows = []
        signal = Event()
        operations = ("session_ping", "session_swap")

        def measure(index, phase, operation):
            started = time.monotonic()
            try:
                rows.append(self.probe_session(index, phase, operation))
            except Exception as error:
                # Preservar también el ACK que nunca llegó, sin argumentos privados.
                rows.append({"client": index, "phase": phase, "operation": operation,
                             "started": started, "finished": time.monotonic(),
                             "error": type(error).__name__})
                raise

        def before_copy():
            for index in (1, 2):
                for operation in operations:
                    measure(index, "before", operation)

        try:
            with ThreadPoolExecutor(max_workers=1) as executor:
                future = executor.submit(
                    self.fixture.verify_live_snapshot, before_copy=before_copy, on_start=signal.set
                )
                # Si el guardado falla antes de iniciar, conservar la excepción original.
                deadline = time.monotonic() + 40
                while not signal.wait(0.05):
                    self.check_processes()
                    if future.done():
                        future.result()
                        raise RuntimeError("BGSAVE no inició")
                    if time.monotonic() >= deadline:
                        raise TimeoutError("BGSAVE no notificó su inicio")
                # Alterna transacciones y PING en los dos clientes durante la copia.
                # Cada comando debe devolver su ACK normal en menos de 5 segundos.
                while True:
                    for operation in reversed(operations):
                        for index in (1, 2):
                            measure(index, "snapshot", operation)
                    if future.done():
                        proof = future.result()
                        break
                for index in (1, 2):
                    for operation in operations:
                        measure(index, "after", operation)
            overlapping = [
                {"client": row["client"], "operation": row["operation"]}
                for row in rows if row["phase"] == "snapshot"
                and row["started"] < proof["copy_finished_at"]
                and row["finished"] >= proof["copy_started_at"]
            ]
            if {row["client"] for row in overlapping if row["operation"] == "session_swap"} != {1, 2}:
                raise RuntimeError("Falta una transacción de cada Godot durante la copia de Redis")
            proof["authenticated_session_operations"] = rows
            proof["authenticated_operations_overlapping_copy"] = overlapping
            return proof
        finally:
            (self.output / "authenticated-session-operations.json").write_text(
                json.dumps(rows, indent=2) + "\n"
            )

    def run(self, locations):
        self.wait_for_ready()
        if sys.platform == "win32":
            if self.render_budget:
                self.render_budget.verify_priorities(self.output, self.server, self.clients)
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
            observations = [self.probe_session(index, "after-platform-probe", operation)
                            for index in (1, 2) for operation in ("session_ping", "session_swap")]
            self.passed("windows-after-native-probes", "Ambas sesiones responden y confirman inventario después de las sondas nativas", operations=observations)
        for index in (1, 2):
            if sys.platform == "win32": self.command(index, "native_window", action="restore")
            self.command(index, "soak")
        return self.steps
