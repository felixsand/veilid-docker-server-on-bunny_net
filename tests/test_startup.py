import os
import signal
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def executable(path, text):
    path.write_text(text)
    path.chmod(0o755)


class StartupTests(unittest.TestCase):
    def test_first_certificate_starts_veilid(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bin_dir = root / "bin"
            bin_dir.mkdir()
            cert = root / "source-cert.pem"
            key = root / "source-key.pem"
            key_sec1 = root / "source-sec1.pem"
            subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt",
                            "ec_paramgen_curve:prime256v1", "-nodes", "-days", "1",
                            "-subj", "/CN=example.com", "-keyout", str(key), "-out", str(cert)],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
            subprocess.run(["openssl", "ec", "-in", str(key), "-out", str(key_sec1)],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
            executable(bin_dir / "socat", "#!/bin/sh\nexec sleep 120\n")
            executable(bin_dir / "veilid-server", "#!/bin/sh\necho started > \"$START_MARKER\"\nexec sleep 120\n")
            executable(bin_dir / "envsubst", """#!/usr/bin/env python3
import os, re, sys
s = sys.stdin.read()
s = re.sub(r'\\$\\{([A-Za-z_][A-Za-z_0-9]*)\\}', lambda m: os.environ.get(m[1], ''), s)
sys.stdout.write(s)
""")
            executable(bin_dir / "fake-certbot", """#!/usr/bin/env python3
import os, pathlib, sys
args = sys.argv[1:]
config = pathlib.Path(args[args.index('--config-dir') + 1])
if 'certonly' in args:
    domain = args[args.index('--cert-name') + 1]
    target = config / 'live' / domain
    target.mkdir(parents=True, exist_ok=True)
    import shutil
    shutil.copyfile(os.environ['FIX_CERT'], target / 'fullchain.pem')
    shutil.copyfile(os.environ['FIX_KEY'], target / 'privkey.pem')
    sys.exit(0)
if 'renew' in args:
    sys.exit(0)
sys.exit(2)
""")
            env = dict(os.environ, PATH=f"{bin_dir}:{os.environ['PATH']}",
                       DOMAIN="node.example.com", ACME_EMAIL="admin@example.com",
                       ACME_STAGING="true", ACME_HOME=str(root / "acme"),
                       ACME_WEBROOT=str(root / "webroot"), TLS_DIR=str(root / "tls"),
                       VEILID_DIR=str(root / "veilid"), TEMPLATE=str(ROOT / "veilid-server.conf.template"),
                       CERTBOT_BIN=str(bin_dir / "fake-certbot"), START_MARKER=str(root / "started"),
                       FIX_CERT=str(cert), FIX_KEY=str(key_sec1), RENEW_CHECK_SECONDS="120",
                       READY_FILE=str(root / "ready"))
            process = subprocess.Popen(["bash", str(ROOT / "entrypoint.sh")], env=env,
                                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                       text=True, start_new_session=True)
            try:
                for _ in range(160):
                    if (root / "started").exists() or process.poll() is not None:
                        break
                    time.sleep(0.1)
                if process.poll() is not None:
                    output = process.communicate()[0]
                    self.fail(f"Entrypoint stopped during startup:\n{output}")
                self.assertTrue((root / "started").exists(), "Veilid did not start")
                self.assertTrue((root / "ready").exists(), "Readiness marker missing")
                installed = root / "tls" / "privkey.pem"
                self.assertEqual(installed.read_text().splitlines()[0], "-----BEGIN PRIVATE KEY-----")
                self.assertEqual(installed.stat().st_mode & 0o777, 0o600)
                config = (root / "veilid" / "veilid-server.conf").read_text()
                self.assertIn("wss://node.example.com:8443/ws", config)
                self.assertIn("limit_mb: 9000", config)
                self.assertIn("allow_insecure_fallback: true", config)
            finally:
                os.killpg(process.pid, signal.SIGTERM)
                try:
                    process.communicate(timeout=5)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid, signal.SIGKILL)
                    process.communicate()

    def test_invalid_domain_fails_fast(self):
        env = dict(os.environ, DOMAIN="not a hostname", ACME_EMAIL="user@example.com")
        result = subprocess.run(["bash", str(ROOT / "entrypoint.sh")], env=env,
                                capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Invalid DOMAIN", result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
