#!/usr/bin/env python3
"""Unit tests for tool/browserstack.py using an in-process mock HTTP server."""

from __future__ import annotations

import base64
import http.server
import json
import tempfile
import threading
import unittest
from pathlib import Path

import browserstack as bs


class _MockBrowserStackHandler(http.server.BaseHTTPRequestHandler):
    expected_auth = "Basic " + base64.b64encode(b"alice:secret-key").decode("ascii")
    requests_log: list[tuple[str, str, bytes]] = []
    poll_count: int = 0
    final_status: str = "passed"

    def log_message(self, format: str, *args: object) -> None:
        return

    def _send_json(self, code: int, payload: object) -> None:
        body = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _send_text(self, code: int, text: str) -> None:
        body = text.encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _check_auth(self) -> bool:
        if self.headers.get("Authorization") != self.expected_auth:
            self._send_json(401, {"error": "Unauthorized"})
            return False
        return True

    def do_POST(self) -> None:
        if not self._check_auth():
            return
        length = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(length)
        self.requests_log.append(("POST", self.path, body))

        if self.path == "/app-automate/flutter-integration-tests/v2/android/app":
            self._send_json(200, {"app_url": "bs://app-123"})
        elif self.path == "/app-automate/upload":
            self._send_json(200, {"app_url": "bs://appium-app-999"})
        elif self.path == "/app-automate/flutter-integration-tests/v2/android/test-suite":
            self._send_json(200, {"test_suite_url": "bs://suite-456"})
        elif self.path == "/app-automate/flutter-integration-tests/v2/android/build":
            self._send_json(200, {"message": "Success", "build_id": "bld-789"})
        elif self.path == "/wd/hub/session":
            self._send_json(200, {"value": {"sessionId": "wd-sess-42"}})
        elif self.path == "/wd/hub/session/wd-sess-42/actions":
            self._send_json(200, {"value": None})
        elif self.path == "/wd/hub/session/wd-sess-42/se/log":
            self._send_json(
                200,
                {
                    "value": [
                        {"message": "I/flutter: Rentgen booted"},
                        {"message": "I/RentgenVpn: libXray ready"},
                    ]
                },
            )
        elif self.path == "/wd/hub/session/wd-sess-42/execute/sync":
            self._send_json(200, {"value": None})
        else:
            self._send_json(404, {"error": f"unknown POST {self.path}"})

    def do_DELETE(self) -> None:
        if not self._check_auth():
            return
        self.requests_log.append(("DELETE", self.path, b""))
        if self.path == "/wd/hub/session/wd-sess-42":
            self._send_json(200, {"value": None})
        else:
            self._send_json(404, {"error": f"unknown DELETE {self.path}"})

    def do_GET(self) -> None:
        if not self._check_auth():
            return
        self.requests_log.append(("GET", self.path, b""))

        host = f"http://127.0.0.1:{self.server.server_port}"
        if self.path == "/app-automate/flutter-integration-tests/v2/android/builds/bld-789":
            type(self).poll_count += 1
            status = "running" if type(self).poll_count == 1 else type(self).final_status
            self._send_json(
                200,
                {
                    "id": "bld-789",
                    "status": status,
                    "devices": {
                        "Google Pixel 8-14.0": {
                            "session_id": "sess-001",
                            "status": status,
                        }
                    },
                },
            )
        elif (
            self.path
            == "/app-automate/flutter-integration-tests/v2/android/builds/bld-789/sessions/sess-001"
        ):
            self._send_json(
                200,
                {
                    "id": "sess-001",
                    "status": type(self).final_status,
                    "device_log": f"{host}/logs/sess-001/device.log",
                },
            )
        elif (
            self.path
            == "/app-automate/flutter-integration-tests/v2/android/builds/bld-789/sessions/sess-001/report"
        ):
            self._send_text(200, '<testsuite name="rentgen" tests="2" failures="0"/>')
        elif self.path == "/logs/sess-001/device.log":
            self._send_text(200, "I/flutter: libXray 26.12.31 ping ok (42 ms)\n")
        elif self.path == "/wd/hub/session/wd-sess-42/screenshot":
            self._send_json(
                200, {"value": base64.b64encode(b"\x89PNG\r\nFAKE").decode("ascii")}
            )
        else:
            self._send_json(404, {"error": f"unknown GET {self.path}"})


class BrowserStackCliTests(unittest.TestCase):
    def setUp(self) -> None:
        _MockBrowserStackHandler.requests_log = []
        _MockBrowserStackHandler.poll_count = 0
        _MockBrowserStackHandler.final_status = "passed"
        self.server = http.server.ThreadingHTTPServer(
            ("127.0.0.1", 0), _MockBrowserStackHandler
        )
        self.port = self.server.server_port
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.api_base = f"http://127.0.0.1:{self.port}"

    def tearDown(self) -> None:
        self.server.shutdown()
        self.server.server_close()

    def test_run_e2e_uploads_runs_polls_and_saves_artifacts(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app_apk = root / "app-debug.apk"
            test_apk = root / "app-debug-androidTest.apk"
            app_apk.write_bytes(b"FAKE-APP-APK-BYTES")
            test_apk.write_bytes(b"FAKE-TEST-APK-BYTES")
            out_dir = root / "reports"

            rc = bs.main(
                [
                    "--username",
                    "alice",
                    "--access-key",
                    "secret-key",
                    "--api-base",
                    self.api_base,
                    "run-e2e",
                    str(app_apk),
                    str(test_apk),
                    "--device",
                    "Google Pixel 8-14.0",
                    "--poll-interval",
                    "0",
                    "--output-dir",
                    str(out_dir),
                ]
            )
            self.assertEqual(rc, 0)

            post_paths = [p for m, p, _ in _MockBrowserStackHandler.requests_log if m == "POST"]
            self.assertEqual(
                post_paths,
                [
                    "/app-automate/flutter-integration-tests/v2/android/app",
                    "/app-automate/flutter-integration-tests/v2/android/test-suite",
                    "/app-automate/flutter-integration-tests/v2/android/build",
                ],
            )
            build_body = json.loads(
                next(
                    b
                    for m, p, b in _MockBrowserStackHandler.requests_log
                    if p.endswith("/build")
                ).decode("utf-8")
            )
            self.assertEqual(build_body["app"], "bs://app-123")
            self.assertEqual(build_body["testSuite"], "bs://suite-456")
            self.assertEqual(build_body["devices"], ["Google Pixel 8-14.0"])
            self.assertTrue(build_body["deviceLogs"])

            self.assertTrue((out_dir / "build-bld-789.json").is_file())
            junit_files = list(out_dir.glob("junit-*.xml"))
            log_files = list(out_dir.glob("*-device_log.log"))
            self.assertEqual(len(junit_files), 1)
            self.assertEqual(len(log_files), 1)
            self.assertIn("ping ok", log_files[0].read_text(encoding="utf-8"))

    def test_run_e2e_returns_nonzero_when_build_fails(self) -> None:
        _MockBrowserStackHandler.final_status = "failed"
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app_apk = root / "app.apk"
            test_apk = root / "test.apk"
            app_apk.write_bytes(b"APP")
            test_apk.write_bytes(b"TEST")

            rc = bs.main(
                [
                    "--username",
                    "alice",
                    "--access-key",
                    "secret-key",
                    "--api-base",
                    self.api_base,
                    "run-e2e",
                    str(app_apk),
                    str(test_apk),
                    "--poll-interval",
                    "0",
                ]
            )
            self.assertEqual(rc, 1)

    def test_interactive_device_lifecycle(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            apk = root / "rentgen.apk"
            apk.write_bytes(b"APK")
            sess_file = root / "session.json"
            shot = root / "screen.png"
            hub = f"{self.api_base}/wd/hub"
            common = [
                "--username",
                "alice",
                "--access-key",
                "secret-key",
                "--api-base",
                self.api_base,
                "device",
                "--hub-base",
                hub,
                "--session-file",
                str(sess_file),
            ]
            self.assertEqual(bs.main([*common, "start", str(apk)]), 0)
            self.assertTrue(sess_file.is_file())
            self.assertEqual(bs.main([*common, "screenshot", "--out", str(shot)]), 0)
            self.assertEqual(shot.read_bytes(), b"\x89PNG\r\nFAKE")
            self.assertEqual(bs.main([*common, "tap", "200", "400"]), 0)
            self.assertEqual(bs.main([*common, "logcat", "--filter", "flutter"]), 0)
            self.assertEqual(bs.main([*common, "stop", "--status", "passed"]), 0)
            self.assertFalse(sess_file.is_file())


if __name__ == "__main__":
    unittest.main()
