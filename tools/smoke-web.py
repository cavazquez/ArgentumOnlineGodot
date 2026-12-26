#!/usr/bin/env python3
"""Export web real, Chromium, HTTPS/WSS y Redis efímero: sin publicar candidatos."""

import argparse
import contextlib
import functools
import hashlib
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import importlib.util
import json
import os
from pathlib import Path
import secrets
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[1]


def port():
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        return listener.getsockname()[1]


def command(page, **payload):
    page.evaluate("(payload) => { window.PYAO_COMMAND = payload; }", payload)


def wait_proof(page, phase):
    page.bring_to_front()
    page.wait_for_function(
        "phase => window.PYAO_PROOF?.passed === false || window.PYAO_PROOF?.phase === phase",
        arg=phase, timeout=120000,
    )
    proof = page.evaluate("window.PYAO_PROOF")
    if proof.get("passed") is not True or proof.get("phase") != phase:
        raise RuntimeError(f"Web ({phase}): " + json.dumps(proof, ensure_ascii=False))
    return proof


def active_pair(store, users):
    ids = [store.hget(f"account:{name}:data", "user_id") for name in users]
    if not all(ids) or len(set(ids)) != 2 or store.exists(*(f"session:{uid}:owner" for uid in ids)) != 2:
        raise RuntimeError("Las cuentas web no tienen dos sesiones simultáneas en Redis")
    return ids


def verify_storage(page, passwords):
    entries = page.evaluate("Object.entries(localStorage)")
    if any(password in json.dumps(entries) for password in passwords) or any(
        secret in key.lower() for key, _ in entries for secret in ("password", "account_hash", "session_password")
    ):
        raise RuntimeError("Un secreto se escribió en el almacenamiento web")


def exercise_pair(browser, url, endpoint, fixture, route, tracks, output, errors, console):
    start, x, y, action, destination = route
    if not tracks[start] or not tracks[destination] or tracks[start] == tracks[destination]:
        raise RuntimeError("El portal de prueba debe unir mapas con músicas distintas")
    observations = []
    users = ["Web" + secrets.token_hex(4) + str(i) for i in range(2)]
    passwords = [secrets.token_urlsafe(18) for _ in users]
    pages = []
    for i, name in enumerate(users):
        context = browser.new_context(viewport={"width": 1000, "height": 750})
        page = context.new_page()
        pages.append(page)
        page.on("pageerror", lambda error: errors.append(str(error)))
        page.on("console", console)
        # La recarga conserva las preferencias, sin reinyectar credenciales.
        settings = {"endpoint": endpoint, "username": name, "track": tracks[start], "reconnect": i == 0}
        page.add_init_script(
            "window.PYAO_TEST_CONTEXT = " + json.dumps(settings) + ";"
            "if(performance.getEntriesByType('navigation')[0]?.type === 'reload')"
            "window.PYAO_TEST_CONTEXT.mode = 'persistence';"
        )
        page.goto(url, timeout=120000)
        page.wait_for_function("window.PYAO_AUDIO_READY === true", timeout=120000)
        page.locator("canvas").click(position={"x": 20, "y": 20})
        command(page, password=passwords[i])
        proof = wait_proof(page, "entered")
        if proof["map"] != start or proof["music"] != tracks[start] or not proof["user_activation"]:
            raise RuntimeError("Inicio web sin mapa, pista o gesto de audio")
        observations.append(proof)
        page.screenshot(path=str(output / f"web-{i + 1}.png"))
        verify_storage(page, passwords)

    with fixture.client() as store:
        ids = active_pair(store, users)
        # Dos desafíos diferentes para que el eco propio nunca dé un falso positivo.
        messages = [f"wss-{i}-{secrets.token_hex(6)}" for i in range(2)]
        for i, page in enumerate(pages):
            command(page, peer=users[1 - i], message=messages[i], expected=messages[1 - i])
        for i, page in enumerate(pages):
            proof = wait_proof(page, "chat")
            if proof["received"] != messages[1 - i]:
                raise RuntimeError("El susurro cruzado no corresponde al otro jugador")
            observations.append(proof)
            page.screenshot(path=str(output / f"web-chat-{i + 1}.png"))
        if active_pair(store, users) != ids:
            raise RuntimeError("Se sustituyó una de las cuentas durante el intercambio")

        first = pages[0]
        command(first, disconnect=True)
        observations.append(wait_proof(first, "offline"))
        deadline = time.monotonic() + 30
        while store.exists(f"session:{ids[0]}:owner"):
            if time.monotonic() > deadline:
                raise RuntimeError("No se liberó la sesión web antes de preparar el portal")
            time.sleep(0.05)
        # Preparar sólo la posición del usuario desconectado en el Redis efímero.
        # El jugador debe entrar por WSS y atravesar la salida con su propio control.
        store.hset(f"player:{ids[0]}:position", mapping={"map": start, "x": x, "y": y, "heading": 1})
        command(first, password=passwords[0], map=start, x=x, y=y, action=action,
                destination=destination, track=tracks[destination])
        proof = wait_proof(first, "portal")
        if proof["map"] != destination or proof["music"] != tracks[destination] or active_pair(store, users) != ids:
            raise RuntimeError("Cambio de mapa o reconexión web incompletos")
        observations.append(proof)
        first.screenshot(path=str(output / "web-portal.png"))

    for page in pages:
        verify_storage(page, passwords)
        page.reload(timeout=120000)
        observations.append(wait_proof(page, "reload"))
        verify_storage(page, passwords)
        page.context.close()
    return observations


def smoke(candidate, server, output):
    from playwright.sync_api import sync_playwright
    from src.operations.redis_sandbox import RedisSandbox
    from src.services.map.music import tracks
    from r10_world import prepare_fixture

    output.mkdir(parents=True, exist_ok=False)
    manifest = candidate / "candidate-manifest.json"
    record = json.loads(manifest.read_text())
    if record["dirty"] or record["platform"] != "web": raise ValueError("Se requiere un candidato web limpio")
    for name, digest in record["files"].items():
        with (candidate / name).open("rb") as stream:
            if hashlib.file_digest(stream, "sha256").hexdigest() != digest: raise ValueError("Candidato alterado")
    spec = importlib.util.spec_from_file_location("world_runner", ROOT / "tools/integration-world.py")
    runner = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(runner)
    with tempfile.TemporaryDirectory(prefix="pyao-web-") as temporary, RedisSandbox() as fixture, contextlib.ExitStack() as stack:
        work = Path(temporary)
        web_root = work / "web-portable"
        shutil.copytree(candidate, web_root)
        data, locations = prepare_fixture(work, output)
        certificate, key = work / "server.crt", work / "server.key"
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1", "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost,IP:127.0.0.1", "-keyout", str(key), "-out", str(certificate)], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        public = subprocess.check_output(["openssl", "x509", "-in", str(certificate), "-pubkey", "-noout"])
        der = subprocess.check_output(["openssl", "pkey", "-pubin", "-outform", "DER"], input=public)
        import base64
        spki = base64.b64encode(hashlib.sha256(der).digest()).decode()
        web_port, wss_port, tcp_port = port(), port(), port()
        origin = f"https://127.0.0.1:{web_port}"
        endpoint = f"wss://127.0.0.1:{wss_port}"
        http = ThreadingHTTPServer(("127.0.0.1", web_port), functools.partial(SimpleHTTPRequestHandler, directory=str(web_root)))
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(certificate, key)
        http.socket = tls.wrap_socket(http.socket, server_side=True)
        stack.callback(http.server_close)
        stack.callback(http.shutdown)
        threading.Thread(target=http.serve_forever, daemon=True).start()
        env = {k: v for k, v in os.environ.items() if not k.startswith(("PYAO_", "SNAP"))}
        env.update(PYTHONPATH=str(server), PYAO_REDIS__HOST="127.0.0.1", PYAO_REDIS__PORT=str(fixture.port), PYAO_REDIS__PASSWORD_FILE=str(fixture.password_file), PYAO_STATE_DIR=str(work / "state"), PYAO_DATA_DIR=str(data), PYAO_SERVER__WSS_PORT=str(wss_port), PYAO_SERVER__WSS_ORIGINS=json.dumps([origin]))
        log = stack.enter_context((output / "server.log").open("wb"))
        process = subprocess.Popen([str(server / ".venv/bin/python"), "-m", "src.run_server", "--host", "127.0.0.1", "--port", str(tcp_port), "--ssl", "--ssl-cert", str(certificate), "--ssl-key", str(key)], cwd=work, env=env, stdout=log, stderr=subprocess.STDOUT)
        stack.callback(runner.stop, process)
        # El Redis vacío migra el catálogo completo antes de admitir conexiones.
        deadline = time.monotonic() + 240
        while True:
            try:
                with socket.create_connection(("127.0.0.1", wss_port), timeout=0.2): break
            except OSError:
                if process.poll() is not None or time.monotonic() > deadline: raise RuntimeError("WSS no inició; revisar server.log")
                time.sleep(0.1)
        errors = []
        def console(message):
            with (output / "browser-console.log").open("a") as log:
                log.write(message.type + ": " + message.text + "\n")
            if message.type == "error": errors.append(message.text)
        with sync_playwright() as playwright:
            browser = playwright.chromium.launch(args=["--use-angle=swiftshader", "--enable-unsafe-swiftshader", "--ignore-certificate-errors-spki-list=" + spki])
            observations = exercise_pair(
                browser, origin + "/index.html?pyao_acceptance=1", endpoint, fixture,
                locations["exit"], tracks(), output, errors, console,
            )
            blocked = browser.new_context()
            blocked.add_init_script("Storage.prototype.setItem=function(){throw new Error('quota')};Storage.prototype.getItem=function(){throw new Error('blocked')};window.PYAO_TEST_CONTEXT=" + json.dumps({"endpoint": endpoint, "mode": "storage_blocked"}))
            page = blocked.new_page()
            page.on("pageerror", lambda error: errors.append(str(error)))
            page.on("console", console)
            page.goto(origin + "/index.html?pyao_acceptance=1", timeout=120000)
            page.wait_for_function("window.PYAO_PROOF !== undefined", timeout=120000)
            fallback = page.evaluate("window.PYAO_PROOF")
            if fallback.get("passed") is not True: raise RuntimeError("Sin fallback web visible")
            observations.append(fallback)
            blocked.close()
            browser.close()
        runner.stop(process)
        if process.returncode != 0 or errors: raise RuntimeError("Errores del navegador o cierre WSS incompleto: " + str(errors))
        result = {"passed": True, "platform": "web", "client_commit": record["commit"], "server_commit": subprocess.check_output(["git", "-C", str(server), "rev-parse", "HEAD"], text=True).strip(), "candidate_manifest_sha256": hashlib.sha256(manifest.read_bytes()).hexdigest(), "rendering": True, "audio": True, "input": True, "login": True, "preferences": True, "outside_checkout": True, "wss": True, "browser": "Chromium", "certificate": "fixture SPKI pin only", "observations": observations}
        result.update(simultaneous_wss_sessions=2, cross_chat=True, music=True, reconnect=True, map_change=True)
        (output / "web-proof.json").write_text(json.dumps(result, indent=2) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("candidate", "server", "output"): parser.add_argument("--" + name, type=Path, required=True)
    args = parser.parse_args()
    smoke(args.candidate.resolve(), args.server.resolve(), args.output.resolve())
