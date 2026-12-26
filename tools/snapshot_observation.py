"""Observación de la copia de Redis con dos sesiones nativas en Windows."""

import asyncio
import ctypes
import json
import os
import socket
import ssl
import threading
import time

LIMIT = 5
PROBES = ("tls_game_ping", "async_redis_ping")


def validate_runtime_trace(profile, copy, sessions=()):
    """Confirma que el perfil cubre la copia sin perder los eventos por saturación."""
    start, end = copy["copy_started_at"], copy["copy_finished_at"]
    first = copy.get("sessions_started_at", start)
    last = max([end, *(row["finished"] for row in sessions)])
    if (
        profile["dropped_events"] != 0
        or not profile["started_monotonic"] <= first <= start <= end <= last <= profile["completed_monotonic"]
    ):
        raise RuntimeError("El diagnóstico del servidor perdió el intervalo de BGSAVE")
    events = [
        row for row in profile["events"]
        if row["started_monotonic"] <= last
        and row["started_monotonic"] + row["elapsed_ms"] / 1000 >= first
    ]
    # También puede fallar la primera confirmación de inventario sin llegar a
    # arrancar la copia. Una sonda externa rápida nunca absuelve esa demora.
    for row in events:
        if row["stage"].startswith(("redis", "event-loop-lag", "resource-transaction", "packet:TaskMoveItem")):
            if row.get("error") == "TimeoutError" or row["elapsed_ms"] >= LIMIT * 1000:
                raise RuntimeError("El servidor agotó el plazo de 5 segundos: " + row["stage"])
    in_copy = [
        row for row in events if row["started_monotonic"] <= end
        and row["started_monotonic"] + row["elapsed_ms"] / 1000 >= start
    ]
    errors = {}
    maximum = {}
    for row in in_copy:
        stage = row["stage"]
        maximum[stage] = max(maximum.get(stage, 0), row["elapsed_ms"])
        error = row.get("error")
        if error:
            key = stage + ":" + error
            errors[key] = errors.get(key, 0) + 1
    return {"passed": True, "copy_started_at": start, "copy_finished_at": end,
            "event_limit": profile["event_limit"], "dropped_events": 0,
            "first_session_at": first, "last_session_at": last,
            "session_event_count": len(events),
            "events_in_copy": in_copy, "maximum_ms": maximum, "errors": errors}


class TimedRedis:
    def __init__(self, client, rows):
        self.client, self.rows = client, rows

    def __getattr__(self, name):
        method = getattr(self.client, name)

        def measured(*args, **kwargs):
            started = time.monotonic()
            row = {"command": name, "started": started, "ok": False}
            if name == "info" and args:
                row["section"] = args[0]
            try:
                result = method(*args, **kwargs)
            except Exception as error:
                row["error"] = type(error).__name__
                raise
            finally:
                row["seconds"] = time.monotonic() - started
                self.rows.append(row)
            if row["seconds"] >= LIMIT:
                row["error"] = "TimeoutError"
                raise TimeoutError(f"Redis {name} excedió el plazo del juego")
            row["ok"] = True
            return result

        return measured


def windows_memory():
    if os.name != "nt":
        return {}

    class Memory(ctypes.Structure):
        _fields_ = [("length", ctypes.c_ulong), ("load", ctypes.c_ulong)] + [
            (name, ctypes.c_ulonglong)
            for name in (
                "physical_total",
                "physical_available",
                "page_total",
                "page_available",
                "virtual_total",
                "virtual_available",
                "extended_available",
            )
        ]

    state = Memory()
    state.length = ctypes.sizeof(state)
    if not ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(state)):
        return {"error": "GlobalMemoryStatusEx"}
    return {
        name: getattr(state, name)
        for name in ("load", "physical_total", "physical_available", "page_total", "page_available")
    }


class SnapshotObservation:
    def __init__(self, fixture):
        self.fixture = fixture
        self.stop = threading.Event()
        self.data = {
            "limit_seconds": LIMIT,
            "commands": [],
            "tls_game_ping": [],
            "async_redis_ping": [],
            "windows_memory": [],
        }
        self.threads = []
        self.after = {key: threading.Event() for key in PROBES}
        self.ready = {key: threading.Event() for key in PROBES}

    def record(self, key, row):
        self.data[key].append(row)
        self.ready[key].set()
        if row["started"] >= self.data.get("copy_finished_at", float("inf")):
            self.after[key].set()
        return row["ok"] and row["seconds"] < LIMIT

    def sample(self, key, operation):
        started = time.monotonic()
        row = {"started": started, "ok": False}
        try:
            operation()
            row["ok"] = True
        except Exception as error:
            row["error"] = type(error).__name__
            if isinstance(error, ssl.SSLCertVerificationError):
                row["verify_code"] = getattr(error, "verify_code", None)
                row["verify_message"] = getattr(error, "verify_message", None)
        row["seconds"] = time.monotonic() - started
        return self.record(key, row)

    def tls_ping(self):
        port, certificate = self.fixture.snapshot_endpoint
        context = ssl.create_default_context(cafile=str(certificate))
        context.minimum_version = ssl.TLSVersion.TLSv1_2

        def ping():
            # Cada PING público usa una sesión breve para evitar que venza
            # el tiempo de autenticación mientras se guarda el catálogo.
            with socket.create_connection(("127.0.0.1", port), timeout=LIMIT) as raw:
                with context.wrap_socket(raw, server_hostname="localhost") as wrapped:
                    wrapped.settimeout(LIMIT)
                    wrapped.sendall(b"\x77")
                    if wrapped.recv(1) != b"\x58":
                        raise RuntimeError("Unexpected PONG")

        while not self.stop.is_set():
            if not self.sample("tls_game_ping", ping):
                break
            self.data["windows_memory"].append({"at": time.monotonic(), **windows_memory()})
            self.stop.wait(0.5)

    async def async_ping(self):
        from redis.asyncio import Redis
        from redis.asyncio.retry import Retry
        from redis.backoff import NoBackoff

        client = Redis(
            host="127.0.0.1",
            port=self.fixture.port,
            password=self.fixture.password_file.read_text(),
            socket_timeout=LIMIT,
            socket_connect_timeout=LIMIT,
            retry=Retry(NoBackoff(), 0),
            max_connections=1,
        )
        try:
            while not self.stop.is_set():
                started = time.monotonic()
                row = {"started": started, "ok": False}
                try:
                    await asyncio.wait_for(client.ping(), timeout=LIMIT)
                    row["ok"] = True
                except Exception as error:
                    row["error"] = type(error).__name__
                row["seconds"] = time.monotonic() - started
                if not self.record("async_redis_ping", row):
                    break
                await asyncio.sleep(0.1)
        finally:
            await client.aclose()

    def monitor(self, key, run):
        try:
            run()
        except Exception as error:
            self.data[key + "_error"] = type(error).__name__
            self.ready[key].set()
            self.after[key].set()

    def start_monitors(self):
        operations = (self.tls_ping, lambda: asyncio.run(self.async_ping()))
        for key, target in zip(PROBES, operations, strict=True):
            thread = threading.Thread(target=self.monitor, args=(key, target), daemon=True)
            thread.start()
            self.threads.append(thread)
        for signal in self.ready.values():
            if not signal.wait(LIMIT + 1):
                raise TimeoutError("No se pudo iniciar la observación de Redis y del juego")
        self.require_probes()

    def __enter__(self):
        try:
            self.start_monitors()
        except BaseException as error:
            self.__exit__(type(error), error, error.__traceback__)
            raise
        return self

    def wrap(self, client):
        return TimedRedis(client, self.data["commands"])

    def summary(self):
        rows = self.data["commands"]
        maximum = max((row["seconds"] for row in rows), default=None)
        result = {"maximum_roundtrip_seconds": maximum, "commands_measured": len(rows)}
        for key in PROBES:
            result[key + "_count"] = len(self.data[key])
            result[key + "_max_seconds"] = max((row["seconds"] for row in self.data[key]), default=None)
        return result

    def require_probes(self):
        for key in PROBES:
            if (
                self.data.get(key + "_error")
                or not self.data[key]
                or any(not row["ok"] or row["seconds"] >= LIMIT for row in self.data[key])
            ):
                raise RuntimeError(f"Sonda fallida o fuera de plazo: {key}")

    def __exit__(self, exc_type, *_):
        if exc_type is None:
            # No confundir la primera muestra con una comprobación posterior a la copia.
            for signal in self.after.values():
                if not signal.wait(LIMIT + 1):
                    self.data["incomplete_after_copy"] = True
                    break
        self.stop.set()
        for thread in self.threads:
            thread.join(timeout=LIMIT + 1)
        self.data["threads_finished"] = all(not thread.is_alive() for thread in self.threads)
        self.data["windows_memory_after"] = windows_memory()
        try:
            # Sólo se registran nombres de eventos, tiempos y contadores.
            # La traza no contiene argumentos de comandos ni datos de cuentas.
            with self.fixture.client(wait_for_startup=False) as raw:
                client = self.wrap(raw)
                self.data["latency_events"] = client.latency_latest()
                state = client.info("persistence") | client.info("memory") | client.info("stats")
                fields = (
                    "used_memory",
                    "latest_fork_usec",
                    "rdb_last_cow_size",
                    "rdb_last_bgsave_time_sec",
                    "aof_delayed_fsync",
                    "aof_pending_bio_fsync",
                )
                self.data["redis_state"] = {k: state[k] for k in fields if k in state}
        except Exception as error:
            self.data["diagnostic_collection_error"] = type(error).__name__
        finally:
            self.data.update(self.summary())
            if self.fixture.evidence is not None:
                path = self.fixture.evidence / "windows-snapshot-observation.json"
                path.write_text(json.dumps(self.data, indent=2) + "\n")
        if exc_type is None:
            if (
                not self.data["threads_finished"]
                or "diagnostic_collection_error" in self.data
                or self.data.get("incomplete_after_copy")
            ):
                raise RuntimeError("Observación de la copia incompleta")
            self.require_probes()
