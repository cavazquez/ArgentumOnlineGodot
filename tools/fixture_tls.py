"""Identidades TLS desechables para las pruebas locales del par."""

from pathlib import Path
import subprocess
import tempfile


def local_certificates(work: Path) -> tuple[Path, Path, Path]:
    """El cliente confía en la CA. Sólo el servidor utiliza la clave de la hoja."""
    ca, leaf, key = work / "test-ca.crt", work / "test-server.crt", work / "test-key.pem"
    with tempfile.TemporaryDirectory(dir=work, prefix="issuer-") as issuer:
        def openssl(*args):
            subprocess.run(["openssl", *args], check=True, cwd=issuer, timeout=30, capture_output=True)

        openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2",
                "-subj", "/CN=PyAO Test CA", "-keyout", "ca.key", "-out", str(ca),
                "-addext", "basicConstraints=critical,CA:TRUE,pathlen:0",
                "-addext", "keyUsage=critical,keyCertSign,cRLSign")
        openssl("req", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=localhost",
                "-keyout", str(key), "-out", "server.csr")
        key.chmod(0o600)
        Path(issuer, "server.ext").write_text(
            "basicConstraints=critical,CA:FALSE\n"
            "keyUsage=critical,digitalSignature,keyEncipherment\n"
            "extendedKeyUsage=serverAuth\n"
            "subjectAltName=DNS:localhost,IP:127.0.0.1\n"
        )
        openssl("x509", "-req", "-in", "server.csr", "-CA", str(ca), "-CAkey", "ca.key",
                "-CAserial", "ca.srl", "-CAcreateserial", "-out", str(leaf), "-days", "1", "-extfile", "server.ext")
    return ca, leaf, key
