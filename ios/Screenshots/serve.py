"""Talon in demo mode over HTTPS, for the App Store screenshots (see README.md here).

    TALON_STATE=<dir>/state.json PYTHONPATH=backend python serve.py <port> <dir>

Like `python -m talon --demo`, but with its own certificate (as a real NAS has; demo mode
serves plain HTTP only) for 203.0.113.10 and 192.168.1.50, written to <dir>.
"""
import datetime
import ipaddress
import os
import sys

import uvicorn
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID

from talon import config
from talon.app import create_app
from talon.platform import get_platform


def certificate(folder: str) -> tuple:
    key = ec.generate_private_key(ec.SECP256R1())
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "Talon")])
    now = datetime.datetime.now(datetime.timezone.utc)
    cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key())
            .serial_number(x509.random_serial_number())
            .not_valid_before(now - datetime.timedelta(days=1)).not_valid_after(now + datetime.timedelta(days=30))
            .add_extension(x509.SubjectAlternativeName([x509.IPAddress(ipaddress.ip_address("203.0.113.10")),
                                                        x509.IPAddress(ipaddress.ip_address("192.168.1.50"))]), False)
            .sign(key, hashes.SHA256()))
    c, k = os.path.join(folder, "cert.pem"), os.path.join(folder, "key.pem")
    with open(c, "wb") as f:
        f.write(cert.public_bytes(serialization.Encoding.PEM))
    with open(k, "wb") as f:
        f.write(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                  serialization.NoEncryption()))
    return c, k


def main() -> None:
    port, folder = int(sys.argv[1]), sys.argv[2]
    cert, key = certificate(folder)
    cfg = config.load(demo=True)
    cfg.port, cfg.host = port, "0.0.0.0"
    app = create_app(cfg, get_platform(cfg))
    app.state.serving = {"https": True, "port": port}
    uvicorn.run(app, host=cfg.host, port=port, log_level="warning", proxy_headers=False,
                server_header=False, ssl_certfile=cert, ssl_keyfile=key)


if __name__ == "__main__":
    main()
