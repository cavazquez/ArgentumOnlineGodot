"""La identidad de prueba sólo es válida para el servidor en loopback."""
import ssl
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parents[1]))
from fixture_tls import local_certificates


class FixtureTLS(unittest.TestCase):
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
