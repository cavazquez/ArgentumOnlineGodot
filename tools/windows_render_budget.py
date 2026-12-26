"""Recursos del ensayo Windows con dos renderers por software y Redis en WSL2."""

from contextlib import contextmanager
import ctypes
import json
import subprocess
import threading
import time

from snapshot_observation import windows_memory


def renderer_mask(available):
    """Reservar un procesador lógico sin suponer que el runner permite CPU 0."""
    if available <= 0:
        raise ValueError("El proceso no tiene procesadores disponibles")
    return available & (available - 1) or available


class WindowsProcesses:
    def __init__(self):
        kernel = ctypes.WinDLL("kernel32", use_last_error=True)
        self.get_mask = kernel.GetProcessAffinityMask
        self.get_mask.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_size_t), ctypes.POINTER(ctypes.c_size_t)]
        self.set_mask = kernel.SetProcessAffinityMask
        self.set_mask.argtypes = [ctypes.c_void_p, ctypes.c_size_t]
        self.times = kernel.GetProcessTimes
        self.times.argtypes = [ctypes.c_void_p] + [ctypes.POINTER(ctypes.c_uint64)] * 4
        self.priority = kernel.GetPriorityClass
        self.priority.argtypes = [ctypes.c_void_p]
        self.set_priority = kernel.SetPriorityClass
        self.set_priority.argtypes = [ctypes.c_void_p, ctypes.c_ulong]

    def mask(self, process):
        available, system = ctypes.c_size_t(), ctypes.c_size_t()
        if not self.get_mask(process._handle, ctypes.byref(available), ctypes.byref(system)):
            raise ctypes.WinError(ctypes.get_last_error())
        return available.value

    def limit_renderer(self, process):
        # El handle es del Popen propio. No se cambia la afinidad del host o WSL.
        mask = renderer_mask(self.mask(process))
        if not self.set_mask(process._handle, mask):
            raise ctypes.WinError(ctypes.get_last_error())

    def verify_priorities(self, output, server, clients):
        """Comprobar al obtener READY, cuando Godot ya ajustó su prioridad."""
        records = {}
        try:
            for name, process in (("server", server), ("client1", clients[0]), ("client2", clients[1])):
                expected = (subprocess.NORMAL_PRIORITY_CLASS if name == "server"
                            else subprocess.BELOW_NORMAL_PRIORITY_CLASS)
                handle = process._handle
                previous = self.priority(handle)
                records[name] = {"before": previous, "expected": expected}
                if not previous:
                    raise ctypes.WinError(ctypes.get_last_error())
                if previous != expected and not self.set_priority(handle, expected):
                    raise ctypes.WinError(ctypes.get_last_error())
                actual = self.priority(handle)
                records[name]["effective"] = actual
                if actual != expected:
                    raise RuntimeError(f"Prioridad inesperada en el ensayo Windows: {name}")
        finally:
            (output / "windows-ready-priorities.json").write_text(
                json.dumps(records, indent=2) + "\n"
            )

    def cpu_ms(self, process):
        # GetProcessTimes usa unidades de 100 ns para tiempo de kernel y usuario.
        stamps = [ctypes.c_uint64() for _ in range(4)]
        if not self.times(process._handle, *(ctypes.byref(value) for value in stamps)):
            raise ctypes.WinError(ctypes.get_last_error())
        return (stamps[2].value + stamps[3].value) / 10_000


@contextmanager
def observe_resources(output, api, server, clients):
    """Escribir también antes de BGSAVE y conservar las muestras si falla la prueba."""
    processes = {"server": server, "client1": clients[0], "client2": clients[1]}
    stop = threading.Event()
    with (output / "windows-process-resources.jsonl").open("w", encoding="utf-8") as stream:
        settings = {
            name: {"affinity_mask": api.mask(process), "priority_class": api.priority(process._handle)}
            for name, process in processes.items()
        }
        print(json.dumps({"processes": settings}), file=stream, flush=True)

        def sample():
            row = {"monotonic": time.monotonic(), "memory": windows_memory()}
            row["cpu_ms"] = {name: api.cpu_ms(process) for name, process in processes.items()}
            row["priority_class"] = {
                name: api.priority(process._handle) for name, process in processes.items()
            }
            print(json.dumps(row), file=stream, flush=True)

        def monitor():
            while not stop.wait(0.5):
                sample()

        sample()
        thread = threading.Thread(target=monitor, name="windows-renderer-resources", daemon=True)
        thread.start()
        try:
            yield
        finally:
            stop.set()
            thread.join()
            sample()
