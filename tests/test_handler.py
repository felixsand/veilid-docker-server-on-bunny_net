import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
HANDLER = ROOT / "http-handler.sh"

class HandlerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.webroot = Path(self.tmp.name)
        self.challenge = self.webroot / ".well-known" / "acme-challenge"
        self.challenge.mkdir(parents=True)

    def tearDown(self):
        self.tmp.cleanup()

    def request(self, method, path):
        env = dict(os.environ, ACME_WEBROOT=str(self.webroot))
        req = f"{method} {path} HTTP/1.1\r\nHost: example.com\r\n\r\n"
        result = subprocess.run(["bash", str(HANDLER)], input=req, text=True,
                                capture_output=True, env=env, check=True)
        return result.stdout.replace("\r\n", "\n")

    def test_health(self):
        response = self.request("GET", "/healthz")
        self.assertIn("200 OK", response)
        self.assertTrue(response.endswith("\n\nok"))

    def test_head(self):
        response = self.request("HEAD", "/healthz")
        self.assertIn("Content-Length: 2", response)
        self.assertTrue(response.endswith("\n\n"))

    def test_challenge(self):
        (self.challenge / "abc_123").write_text("test.token")
        response = self.request("GET", "/.well-known/acme-challenge/abc_123")
        self.assertIn("200 OK", response)
        self.assertTrue(response.endswith("test.token"))

    def test_missing_and_traversal(self):
        for path in ["/nope", "/.well-known/acme-challenge/nope", "/.well-known/acme-challenge/../secret"]:
            self.assertIn("404 Not Found", self.request("GET", path))

    def test_method(self):
        self.assertIn("405 Method Not Allowed", self.request("POST", "/healthz"))

if __name__ == "__main__":
    unittest.main()
