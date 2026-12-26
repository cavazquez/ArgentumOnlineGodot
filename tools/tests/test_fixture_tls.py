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


class FixtureTLS(unittest.TestCase):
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
