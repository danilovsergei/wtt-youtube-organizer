import unittest
import json
from http.server import HTTPServer, BaseHTTPRequestHandler
import threading
import sys
import os

# Add tools/keepalive to path
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ping_endpoints import ping_project

class MockSupabaseHandler(BaseHTTPRequestHandler):
    mode = "upsert_success" # "upsert_success", "fallback_read", "fail_all"

    def do_POST(self):
        if self.mode == "fail_all":
            self.send_response(500)
            self.end_headers()
            self.wfile.write(b'{"message": "Internal error"}')
            return

        if self.path.startswith("/rest/v1/playback_progress"):
            if self.mode == "upsert_success":
                content_len = int(self.headers.get("Content-Length", 0))
                body = self.rfile.read(content_len)
                data = json.loads(body.decode("utf-8"))
                if data.get("match_id") == "keepalive_heartbeat":
                    self.send_response(201)
                    self.end_headers()
                    self.wfile.write(b"[]")
                    return
            self.send_response(403)
            self.end_headers()
            self.wfile.write(b'{"message": "Permission denied"}')
        else:
            self.send_response(404)
            self.end_headers()

    def do_GET(self):
        if self.mode == "fail_all":
            self.send_response(500)
            self.end_headers()
            self.wfile.write(b'{"message": "Internal error"}')
            return

        if self.path.startswith("/rest/v1/playback_progress"):
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(b'[{"match_id": "m_1"}]')
        elif self.path.startswith("/rest/v1/"):
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(b'{"swagger": "2.0"}')
        else:
            self.send_response(404)
            self.end_headers()

    def log_message(self, format, *args):
        pass # Silence test log output

class TestPingEndpoints(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = HTTPServer(("127.0.0.1", 0), MockSupabaseHandler)
        cls.port = cls.server.server_address[1]
        cls.server_thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.server_thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()

    def test_ping_project_upsert_success(self):
        MockSupabaseHandler.mode = "upsert_success"
        ok, status = ping_project(f"http://127.0.0.1:{self.port}", "dummy_key")
        self.assertTrue(ok)
        self.assertIn("heartbeat write", status)
        self.assertIn("201", status)

    def test_ping_project_upsert_fails_fallback_to_read(self):
        MockSupabaseHandler.mode = "fallback_read"
        ok, status = ping_project(f"http://127.0.0.1:{self.port}", "dummy_key")
        self.assertTrue(ok)
        self.assertIn("playback_progress read fallback", status)

    def test_ping_project_fail_all(self):
        MockSupabaseHandler.mode = "fail_all"
        ok, status = ping_project(f"http://127.0.0.1:{self.port}", "dummy_key")
        self.assertFalse(ok)
        self.assertIn("500", status)

if __name__ == "__main__":
    unittest.main()
