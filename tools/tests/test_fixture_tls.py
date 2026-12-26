"""La identidad de prueba sólo es válida para el servidor en loopback."""
import os
import ssl
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).parents[1]))
from fixture_tls import local_certificates


def handshake(ca, leaf, key, hostname):
    """Ejecutar la verificación nativa sin abrir puertos ni leer otras CA."""
    server = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    server.load_cert_chain(leaf, key)
    client = ssl.create_default_context(cafile=str(ca))
    client.verify_flags |= ssl.VERIFY_X509_STRICT
    c2s, s2c = ssl.MemoryBIO(), ssl.MemoryBIO()
    endpoints = [client.wrap_bio(s2c, c2s, server_hostname=hostname),
                 server.wrap_bio(c2s, s2c, server_side=True)]
    for _ in range(10):
        pending = []
        for endpoint in endpoints:
            try:
                endpoint.do_handshake()
            except ssl.SSLWantReadError:
                pending.append(endpoint)
        if not pending:
            return
        endpoints = pending
    raise AssertionError("La negociación TLS no terminó")


class FixtureTLS(unittest.TestCase):
    def test_python_strict_probe(self):
        with tempfile.TemporaryDirectory() as root:
            ca, leaf, key = local_certificates(Path(root))
            for name in ("localhost", "127.0.0.1"):
                handshake(ca, leaf, key, name)
            with self.assertRaises(ssl.SSLCertVerificationError):
                handshake(ca, leaf, key, "other.invalid")


    def test_issuer_does_not_inherit_system_extensions(self):
        with tempfile.TemporaryDirectory() as root:
            config = Path(root) / "openssl.cnf"
            config.write_text("[req]\ndistinguished_name=dn\nx509_extensions=host\n"
                              "[dn]\n[host]\nsubjectAltName=DNS:unexpected.invalid\n")
            with patch.dict(os.environ, OPENSSL_CONF=str(config)):
                ca, _, _ = local_certificates(Path(root))
            details = subprocess.check_output(
                ["openssl", "x509", "-in", str(ca), "-noout", "-text"], text=True)
            self.assertNotIn("unexpected.invalid", details)
            self.assertEqual(details.count("X509v3 Basic Constraints:"), 1)
            self.assertEqual(details.count("X509v3 Key Usage:"), 1)

    def test_server_auth_and_names(self):
        with tempfile.TemporaryDirectory() as root:
            ca, leaf, key = local_certificates(Path(root))
            self.assertNotEqual(ca.read_bytes(), leaf.read_bytes())
            self.assertEqual(set(Path(root).iterdir()), {ca, leaf, key})
            ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER).load_cert_chain(leaf, key)
            for flag, host, expected in (("-verify_hostname", "localhost", True),
                                         ("-verify_ip", "127.0.0.1", True),
                                         ("-verify_hostname", "other.invalid", False)):
                result = subprocess.run(["openssl", "verify", "-CAfile", str(ca), "-purpose",
                                         "sslserver", flag, host, str(leaf)], capture_output=True)
                self.assertEqual(result.returncode == 0, expected, host)
