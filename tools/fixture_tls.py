"""Identidades TLS desechables para las pruebas locales del par."""

from pathlib import Path
import subprocess
import tempfile


def local_certificates(work: Path) -> tuple[Path, Path, Path]:
    """El cliente confía en la CA. Sólo el servidor utiliza la clave de la hoja."""
    work = work.resolve()
    ca, leaf, key = work / "test-ca.crt", work / "test-server.crt", work / "test-key.pem"
    with tempfile.TemporaryDirectory(dir=work, prefix="issuer-") as issuer:
        def openssl(*args):
            subprocess.run(["openssl", *args], check=True, cwd=issuer, timeout=30, capture_output=True)

        # No combinar -addext con los valores x509_extensions que trae el
        # sistema. Algunas instalaciones duplican las extensiones de la CA.
        Path(issuer, "request.cnf").write_text(
            "[req]\ndistinguished_name=dn\nprompt=no\n"
            "[dn]\nCN=PyAO Test CA\n"
            "[ca_extensions]\n"
            "basicConstraints=critical,CA:TRUE,pathlen:0\n"
            "keyUsage=critical,keyCertSign,cRLSign\n"
            "subjectKeyIdentifier=hash\n",
            encoding="ascii",
        )
        openssl("req", "-config", "request.cnf", "-extensions", "ca_extensions",
                "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256", "-days", "2",
                "-keyout", "ca.key", "-out", str(ca))
        openssl("req", "-config", "request.cnf", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=localhost",
                "-keyout", str(key), "-out", "server.csr")
        key.chmod(0o600)
        Path(issuer, "server.ext").write_text(
            "basicConstraints=critical,CA:FALSE\n"
            "keyUsage=critical,digitalSignature,keyEncipherment\n"
            # El verificador estricto de Python exige la referencia a la CA.
            # No depender de las extensiones implícitas de cada OpenSSL.
            "subjectKeyIdentifier=hash\n"
            "authorityKeyIdentifier=keyid:always\n"
            "extendedKeyUsage=serverAuth\n"
            "subjectAltName=DNS:localhost,IP:127.0.0.1\n"
        )
        openssl("x509", "-req", "-sha256", "-in", "server.csr", "-CA", str(ca), "-CAkey", "ca.key",
                "-CAserial", "ca.srl", "-CAcreateserial", "-out", str(leaf), "-days", "1", "-extfile", "server.ext")
    return ca, leaf, key
