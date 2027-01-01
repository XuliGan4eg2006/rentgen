#!/usr/bin/env python3
"""BrowserStack App Automate CLI for Rentgen (Flutter Android & Appium).

Zero third-party dependencies (Python stdlib only). Works both in GitHub Actions
CI and locally from the terminal to upload APKs, run real-device Flutter
integration tests, inspect builds, and download device logs / JUnit reports.

Auth:
    Set BROWSERSTACK_USERNAME and BROWSERSTACK_ACCESS_KEY environment variables
    (or pass --username / --access-key).
"""

from __future__ import annotations

import argparse
import base64
import http.client
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from pathlib import Path
from typing import Any

DEFAULT_API_BASE = "https://api-cloud.browserstack.com"
DEFAULT_HUB_BASE = "https://hub-cloud.browserstack.com/wd/hub"
DEFAULT_DEVICE = "Google Pixel 8-14.0"
DEFAULT_SESSION_FILE = "/tmp/rentgen-bs-session.json"
TERMINAL_BUILD_STATUSES = {"passed", "failed", "error", "timed out", "cancelled"}
PASS_STATUSES = {"passed"}


def load_dotenv_file() -> dict[str, str]:
    """Loads KEY=VALUE pairs from repo-root .env.browserstack if present."""
    candidates = [
        Path(__file__).resolve().parent.parent / ".env.browserstack",
        Path.cwd() / ".env.browserstack",
    ]
    values: dict[str, str] = {}
    for path in candidates:
        if not path.is_file():
            continue
        for raw_line in path.read_text(encoding="utf-8").splitlines():
            line = raw_line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, val = line.split("=", 1)
            key = key.strip()
            val = val.strip().strip('"').strip("'")
            if key and key not in values:
                values[key] = val
        break
    return values


class BrowserStackError(RuntimeError):
    """Raised when a BrowserStack REST API request fails."""

    def __init__(self, message: str, status_code: int | None = None):
        super().__init__(message)
        self.status_code = status_code


class BrowserStackClient:
    """Thin client over the BrowserStack App Automate REST API."""

    def __init__(
        self,
        username: str,
        access_key: str,
        api_base: str = DEFAULT_API_BASE,
        timeout: int = 120,
    ) -> None:
        if not username or not access_key:
            raise BrowserStackError(
                "Missing BrowserStack credentials. Set BROWSERSTACK_USERNAME and "
                "BROWSERSTACK_ACCESS_KEY (or pass --username and --access-key)."
            )
        self.username = username
        self.access_key = access_key
        self.api_base = api_base.rstrip("/")
        self.timeout = timeout
        token = base64.b64encode(f"{username}:{access_key}".encode("utf-8")).decode(
            "ascii"
        )
        self._auth_header = f"Basic {token}"

    def _request_raw(
        self,
        method: str,
        path_or_url: str,
        *,
        body: bytes | None = None,
        headers: dict[str, str] | None = None,
        send_auth: bool = True,
    ) -> tuple[int, bytes, dict[str, str]]:
        url = (
            path_or_url
            if path_or_url.startswith(("http://", "https://"))
            else f"{self.api_base}{path_or_url}"
        )
        req_headers = {"User-Agent": "rentgen-browserstack-cli/1.0"}
        if send_auth:
            req_headers["Authorization"] = self._auth_header
        if headers:
            req_headers.update(headers)
        req = urllib.request.Request(
            url, data=body, headers=req_headers, method=method
        )
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                return resp.status, resp.read(), dict(resp.headers.items())
        except urllib.error.HTTPError as exc:
            err_body = exc.read().decode("utf-8", errors="replace")
            raise BrowserStackError(
                f"{method} {url} failed with HTTP {exc.code}: {err_body}",
                status_code=exc.code,
            ) from exc
        except urllib.error.URLError as exc:
            raise BrowserStackError(f"{method} {url} network error: {exc}") from exc

    def request_json(
        self,
        method: str,
        path: str,
        payload: dict[str, Any] | None = None,
    ) -> Any:
        body: bytes | None = None
        headers: dict[str, str] = {"Accept": "application/json"}
        if payload is not None:
            body = json.dumps(payload).encode("utf-8")
            headers["Content-Type"] = "application/json"
        _, raw, _ = self._request_raw(method, path, body=body, headers=headers)
        text = raw.decode("utf-8", errors="replace").strip()
        if not text:
            return {}
        try:
            return json.loads(text)
        except json.JSONDecodeError as exc:
            raise BrowserStackError(
                f"Invalid JSON from {method} {path}: {text[:300]}"
            ) from exc

    def upload_file(
        self,
        path: str,
        file_path: Path,
        *,
        fields: dict[str, str] | None = None,
    ) -> Any:
        """Streams a multipart/form-data file upload without loading into RAM."""
        if not file_path.is_file():
            raise BrowserStackError(f"File not found: {file_path}")

        boundary = f"----RentgenBSBoundary{uuid.uuid4().hex}"
        preamble_parts: list[bytes] = []
        for key, value in (fields or {}).items():
            preamble_parts.append(
                (
                    f"--{boundary}\r\n"
                    f'Content-Disposition: form-data; name="{key}"\r\n\r\n'
                    f"{value}\r\n"
                ).encode("utf-8")
            )
        preamble_parts.append(
            (
                f"--{boundary}\r\n"
                f'Content-Disposition: form-data; name="file"; '
                f'filename="{file_path.name}"\r\n'
                f"Content-Type: application/octet-stream\r\n\r\n"
            ).encode("utf-8")
        )
        preamble = b"".join(preamble_parts)
        epilogue = f"\r\n--{boundary}--\r\n".encode("utf-8")
        file_size = file_path.stat().st_size
        content_length = len(preamble) + file_size + len(epilogue)

        parsed = urllib.parse.urlparse(f"{self.api_base}{path}")
        conn_cls = (
            http.client.HTTPSConnection
            if parsed.scheme == "https"
            else http.client.HTTPConnection
        )
        port = parsed.port or (443 if parsed.scheme == "https" else 80)
        request_target = parsed.path + (f"?{parsed.query}" if parsed.query else "")

        conn = conn_cls(parsed.hostname or "", port, timeout=max(self.timeout, 300))
        try:
            conn.putrequest("POST", request_target)
            conn.putheader("Authorization", self._auth_header)
            conn.putheader("User-Agent", "rentgen-browserstack-cli/1.0")
            conn.putheader("Accept", "application/json")
            conn.putheader("Content-Type", f"multipart/form-data; boundary={boundary}")
            conn.putheader("Content-Length", str(content_length))
            conn.endheaders()

            conn.send(preamble)
            with file_path.open("rb") as fh:
                while True:
                    chunk = fh.read(256 * 1024)
                    if not chunk:
                        break
                    conn.send(chunk)
            conn.send(epilogue)

            resp = conn.getresponse()
            raw = resp.read()
            text = raw.decode("utf-8", errors="replace")
            if resp.status >= 400:
                raise BrowserStackError(
                    f"POST {self.api_base}{path} failed with HTTP {resp.status}: {text}",
                    status_code=resp.status,
                )
            return json.loads(text) if text.strip() else {}
        finally:
            conn.close()

    # ---- App Automate REST endpoints ----

    def get_plan(self) -> Any:
        return self.request_json("GET", "/app-automate/plan.json")

    def list_devices(self) -> Any:
        try:
            return self.request_json(
                "GET", "/app-automate/flutter-integration-tests/v2/android/devices"
            )
        except BrowserStackError:
            return self.request_json("GET", "/app-automate/devices.json")

    def upload_app(
        self,
        apk_path: Path,
        *,
        framework: str = "flutter",
        custom_id: str | None = None,
    ) -> dict[str, Any]:
        endpoint = {
            "flutter": "/app-automate/flutter-integration-tests/v2/android/app",
            "espresso": "/app-automate/espresso/v2/app",
            "appium": "/app-automate/upload",
        }[framework]
        fields = {"custom_id": custom_id} if custom_id else None
        return self.upload_file(endpoint, apk_path, fields=fields)

    def upload_test_suite(
        self,
        test_apk_path: Path,
        *,
        custom_id: str | None = None,
    ) -> dict[str, Any]:
        fields = {"custom_id": custom_id} if custom_id else None
        return self.upload_file(
            "/app-automate/flutter-integration-tests/v2/android/test-suite",
            test_apk_path,
            fields=fields,
        )

    def start_flutter_build(
        self,
        *,
        app_url: str,
        test_suite_url: str,
        devices: list[str],
        project: str = "Rentgen",
        build_tag: str | None = None,
        device_logs: bool = True,
        network_logs: bool = False,
        video: bool = True,
    ) -> dict[str, Any]:
        payload: dict[str, Any] = {
            "app": app_url,
            "testSuite": test_suite_url,
            "devices": devices,
            "project": project,
            "deviceLogs": device_logs,
            "networkLogs": network_logs,
            "video": video,
        }
        if build_tag:
            payload["buildTag"] = build_tag
        return self.request_json(
            "POST",
            "/app-automate/flutter-integration-tests/v2/android/build",
            payload,
        )

    def list_flutter_builds(self) -> Any:
        return self.request_json(
            "GET", "/app-automate/flutter-integration-tests/v2/android/builds"
        )

    def get_flutter_build(self, build_id: str) -> dict[str, Any]:
        return self.request_json(
            "GET",
            f"/app-automate/flutter-integration-tests/v2/android/builds/{build_id}",
        )

    def get_flutter_session(self, build_id: str, session_id: str) -> dict[str, Any]:
        return self.request_json(
            "GET",
            f"/app-automate/flutter-integration-tests/v2/android/builds/"
            f"{build_id}/sessions/{session_id}",
        )

    def get_flutter_session_report(self, build_id: str, session_id: str) -> str:
        _, raw, _ = self._request_raw(
            "GET",
            f"/app-automate/flutter-integration-tests/v2/android/builds/"
            f"{build_id}/sessions/{session_id}/report",
        )
        return raw.decode("utf-8", errors="replace")

    def download_text(self, url: str) -> str:
        # BrowserStack log URLs on api-cloud / app-automate require Basic Auth;
        # signed third-party CDN URLs reject extra Authorization headers.
        parsed = urllib.parse.urlparse(url)
        base_host = urllib.parse.urlparse(self.api_base).hostname
        send_auth = parsed.hostname == base_host or (
            parsed.hostname is not None
            and parsed.hostname.endswith("browserstack.com")
        )
        _, raw, _ = self._request_raw("GET", url, send_auth=send_auth)
        return raw.decode("utf-8", errors="replace")


def extract_session_ids(build_data: dict[str, Any]) -> list[tuple[str, str]]:
    """Extracts (device_label, session_id) pairs from a Flutter build payload."""
    out: list[tuple[str, str]] = []
    devices = build_data.get("devices")
    if isinstance(devices, dict):
        for device_name, info in devices.items():
            if not isinstance(info, dict):
                continue
            sid = info.get("session_id") or info.get("id")
            if sid:
                out.append((str(device_name), str(sid)))
            sessions = info.get("sessions")
            if isinstance(sessions, list):
                for s in sessions:
                    if isinstance(s, dict) and s.get("id"):
                        out.append((str(device_name), str(s["id"])))
    elif isinstance(devices, list):
        for item in devices:
            if not isinstance(item, dict):
                continue
            label = str(item.get("device") or item.get("name") or "device")
            sid = item.get("session_id") or item.get("id")
            if sid:
                out.append((label, str(sid)))
    return out


def extract_log_urls(obj: Any) -> dict[str, str]:
    """Recursively collects device_log / test_log / video URLs from a session."""
    urls: dict[str, str] = {}

    def walk(node: Any, prefix: str = "") -> None:
        if isinstance(node, dict):
            for k, v in node.items():
                if isinstance(v, str) and v.startswith(("http://", "https://")):
                    if any(
                        tok in k.lower()
                        for tok in ("device_log", "devicelog", "test_log", "log_url", "video")
                    ):
                        key = f"{prefix}{k}" if prefix else k
                        urls[key] = v
                elif isinstance(v, (dict, list)):
                    walk(v, f"{prefix}{k}_" if prefix else f"{k}_")
        elif isinstance(node, list):
            for idx, item in enumerate(node):
                walk(item, f"{prefix}{idx}_")

    walk(obj)
    return urls


def wait_for_build(
    client: BrowserStackClient,
    build_id: str,
    *,
    poll_interval: int = 10,
    timeout: int = 900,
) -> dict[str, Any]:
    deadline = time.monotonic() + timeout
    last_status = ""
    while True:
        data = client.get_flutter_build(build_id)
        status = str(data.get("status", "unknown")).lower()
        if status != last_status:
            print(f"[browserstack] build {build_id}: status={status}", flush=True)
            last_status = status
        if status in TERMINAL_BUILD_STATUSES:
            return data
        if time.monotonic() >= deadline:
            raise BrowserStackError(
                f"Timed out after {timeout}s waiting for build {build_id} "
                f"(last status: {status})"
            )
        time.sleep(poll_interval)


def collect_build_artifacts(
    client: BrowserStackClient,
    build_id: str,
    build_data: dict[str, Any],
    output_dir: Path | None = None,
    print_device_logs: bool = False,
) -> None:
    if output_dir is not None:
        output_dir.mkdir(parents=True, exist_ok=True)
        (output_dir / f"build-{build_id}.json").write_text(
            json.dumps(build_data, indent=2), encoding="utf-8"
        )

    sessions = extract_session_ids(build_data)
    if not sessions:
        print(f"[browserstack] no sessions listed on build {build_id}")
        return

    for idx, (device_name, session_id) in enumerate(sessions, start=1):
        safe = "".join(c if c.isalnum() or c in "-_." else "_" for c in device_name)
        print(f"[browserstack] session {idx}: {device_name} ({session_id})")
        try:
            session_data = client.get_flutter_session(build_id, session_id)
            if output_dir is not None:
                (output_dir / f"session-{safe}-{session_id}.json").write_text(
                    json.dumps(session_data, indent=2), encoding="utf-8"
                )
            log_urls = extract_log_urls(session_data)
            for label, url in log_urls.items():
                print(f"  {label}: {url}")
                if "video" in label.lower():
                    continue
                if output_dir is not None or print_device_logs:
                    try:
                        text = client.download_text(url)
                        if output_dir is not None:
                            (output_dir / f"{safe}-{session_id}-{label}.log").write_text(
                                text, encoding="utf-8"
                            )
                        if print_device_logs:
                            tail = "\n".join(text.splitlines()[-80:])
                            print(f"--- {label} (last 80 lines) ---\n{tail}\n---")
                    except BrowserStackError as exc:
                        print(f"  (could not download {label}: {exc})")
        except BrowserStackError as exc:
            print(f"  (could not fetch session details: {exc})")

        try:
            report_xml = client.get_flutter_session_report(build_id, session_id)
            if output_dir is not None:
                (output_dir / f"junit-{safe}-{session_id}.xml").write_text(
                    report_xml, encoding="utf-8"
                )
            if report_xml.strip():
                print(f"  junit report: {len(report_xml)} bytes")
        except BrowserStackError as exc:
            print(f"  (no JUnit report available: {exc})")


def make_client(args: argparse.Namespace) -> BrowserStackClient:
    dotenv = load_dotenv_file()
    username = (
        args.username
        or os.environ.get("BROWSERSTACK_USERNAME")
        or dotenv.get("BROWSERSTACK_USERNAME", "")
    )
    access_key = (
        args.access_key
        or os.environ.get("BROWSERSTACK_ACCESS_KEY")
        or dotenv.get("BROWSERSTACK_ACCESS_KEY", "")
    )
    api_base = (
        args.api_base
        or os.environ.get("BROWSERSTACK_API_BASE")
        or dotenv.get("BROWSERSTACK_API_BASE")
        or DEFAULT_API_BASE
    )
    return BrowserStackClient(username, access_key, api_base=api_base)


class AppiumSessionClient:
    """Zero-dependency W3C WebDriver / Appium client for live BrowserStack phones."""

    def __init__(
        self,
        username: str,
        access_key: str,
        hub_base: str = DEFAULT_HUB_BASE,
        timeout: int = 180,
    ) -> None:
        self.hub_base = hub_base.rstrip("/")
        self._rest = BrowserStackClient(
            username, access_key, api_base=self.hub_base, timeout=timeout
        )

    def start(
        self,
        *,
        app_url: str,
        device_name: str,
        os_version: str,
        platform: str = "android",
        project: str = "Rentgen",
        build_name: str = "Interactive Debug",
        session_name: str = "Rentgen Device Session",
    ) -> dict[str, Any]:
        is_ios = platform.lower() == "ios"
        caps: dict[str, Any] = {
            "platformName": "ios" if is_ios else "android",
            "appium:automationName": "XCUITest" if is_ios else "UiAutomator2",
            "appium:deviceName": device_name,
            "appium:platformVersion": os_version,
            "appium:app": app_url,
            "bstack:options": {
                "projectName": project,
                "buildName": build_name,
                "sessionName": session_name,
                "debug": True,
                "deviceLogs": True,
                "video": True,
                "idleTimeout": 300,
            },
        }
        if is_ios:
            caps["appium:autoAcceptAlerts"] = True
        else:
            caps["appium:autoGrantPermissions"] = True
        payload = {"capabilities": {"alwaysMatch": caps}}
        res = self._rest.request_json("POST", "/session", payload)
        value = res.get("value") if isinstance(res, dict) else {}
        session_id = (
            res.get("sessionId")
            or (value.get("sessionId") if isinstance(value, dict) else None)
        )
        if not session_id:
            raise BrowserStackError(f"Failed to start Appium session: {res}")
        return {"session_id": str(session_id), "response": res}

    def screenshot(self, session_id: str) -> bytes:
        res = self._rest.request_json("GET", f"/session/{session_id}/screenshot")
        b64 = res.get("value") if isinstance(res, dict) else None
        if not isinstance(b64, str) or not b64:
            raise BrowserStackError(f"Empty screenshot response: {res}")
        return base64.b64decode(b64)

    def source(self, session_id: str) -> str:
        res = self._rest.request_json("GET", f"/session/{session_id}/source")
        val = res.get("value") if isinstance(res, dict) else ""
        return str(val or "")

    def tap(self, session_id: str, x: int, y: int) -> Any:
        payload = {
            "actions": [
                {
                    "type": "pointer",
                    "id": "finger1",
                    "parameters": {"pointerType": "touch"},
                    "actions": [
                        {"type": "pointerMove", "duration": 0, "x": x, "y": y},
                        {"type": "pointerDown", "button": 0},
                        {"type": "pause", "duration": 80},
                        {"type": "pointerUp", "button": 0},
                    ],
                }
            ]
        }
        return self._rest.request_json("POST", f"/session/{session_id}/actions", payload)

    def swipe(
        self,
        session_id: str,
        x1: int,
        y1: int,
        x2: int,
        y2: int,
        duration_ms: int = 350,
        hold_ms: int = 0,
    ) -> Any:
        actions: list[dict[str, Any]] = [
            {"type": "pointerMove", "duration": 0, "x": x1, "y": y1},
            {"type": "pointerDown", "button": 0},
        ]
        if hold_ms > 0:
            actions.append({"type": "pause", "duration": hold_ms})
        actions.extend(
            [
                {"type": "pointerMove", "duration": duration_ms, "x": x2, "y": y2},
                {"type": "pointerUp", "button": 0},
            ]
        )
        payload = {
            "actions": [
                {
                    "type": "pointer",
                    "id": "finger1",
                    "parameters": {"pointerType": "touch"},
                    "actions": actions,
                }
            ]
        }
        return self._rest.request_json("POST", f"/session/{session_id}/actions", payload)

    def type_text(self, session_id: str, text: str) -> Any:
        key_actions: list[dict[str, Any]] = []
        for ch in text:
            key_actions.append({"type": "keyDown", "value": ch})
            key_actions.append({"type": "keyUp", "value": ch})
        payload = {
            "actions": [
                {"type": "key", "id": "keyboard", "actions": key_actions}
            ]
        }
        return self._rest.request_json("POST", f"/session/{session_id}/actions", payload)

    def press_keycode(self, session_id: str, keycode: int) -> Any:
        return self._rest.request_json(
            "POST",
            f"/session/{session_id}/appium/device/press_keycode",
            {"keycode": keycode},
        )

    def set_orientation(self, session_id: str, orientation: str) -> Any:
        return self._rest.request_json(
            "POST",
            f"/session/{session_id}/orientation",
            {"orientation": orientation.upper()},
        )

    def set_clipboard(self, session_id: str, text: str) -> Any:
        encoded = base64.b64encode(text.encode("utf-8")).decode("ascii")
        return self._rest.request_json(
            "POST",
            f"/session/{session_id}/appium/device/set_clipboard",
            {"content": encoded, "contentType": "plaintext"},
        )

    def logcat(self, session_id: str) -> list[dict[str, Any]]:
        res = self._rest.request_json(
            "POST", f"/session/{session_id}/se/log", {"type": "logcat"}
        )
        val = res.get("value") if isinstance(res, dict) else []
        return val if isinstance(val, list) else []

    def stop(
        self,
        session_id: str,
        *,
        status: str | None = None,
        reason: str = "",
    ) -> None:
        if status:
            try:
                cmd = json.dumps(
                    {
                        "action": "setSessionStatus",
                        "arguments": {"status": status, "reason": reason},
                    }
                )
                self._rest.request_json(
                    "POST",
                    f"/session/{session_id}/execute/sync",
                    {"script": f"browserstack_executor: {cmd}", "args": []},
                )
            except BrowserStackError:
                pass
        self._rest.request_json("DELETE", f"/session/{session_id}")


def _make_appium_client(args: argparse.Namespace) -> AppiumSessionClient:
    rest = make_client(args)
    dotenv = load_dotenv_file()
    hub_base = (
        getattr(args, "hub_base", None)
        or os.environ.get("BROWSERSTACK_HUB_BASE")
        or dotenv.get("BROWSERSTACK_HUB_BASE")
        or DEFAULT_HUB_BASE
    )
    return AppiumSessionClient(rest.username, rest.access_key, hub_base=hub_base)


def _load_session_id(args: argparse.Namespace) -> str:
    sid = getattr(args, "session_id", None)
    if sid:
        return str(sid)
    path = Path(args.session_file)
    if not path.is_file():
        raise BrowserStackError(
            f"No active session file at {path}. Run `device start` first or pass --session-id."
        )
    data = json.loads(path.read_text(encoding="utf-8"))
    if not data.get("session_id"):
        raise BrowserStackError(f"Session file {path} is missing session_id")
    return str(data["session_id"])


def cmd_device_start(args: argparse.Namespace) -> int:
    rest = make_client(args)
    app_ref = args.app
    platform = args.platform
    if platform == "auto":
        lower_dev = (args.device or "").lower()
        if str(app_ref).lower().endswith(".ipa") or "iphone" in lower_dev or "ipad" in lower_dev:
            platform = "ios"
        else:
            platform = "android"

    if not app_ref.startswith("bs://") and Path(app_ref).is_file():
        print(f"[browserstack] uploading app for Appium: {app_ref}", flush=True)
        uploaded = rest.upload_app(
            Path(app_ref), framework="appium", custom_id=args.custom_id
        )
        app_ref = str(uploaded.get("app_url", ""))
        if not app_ref:
            raise BrowserStackError(f"Upload failed to return app_url: {uploaded}")
        print(f"[browserstack] app_url = {app_ref}", flush=True)

    appium = _make_appium_client(args)
    os_label = "iOS" if platform == "ios" else "Android"
    print(
        f"[browserstack] starting live session on {args.device} ({os_label} {args.os_version})...",
        flush=True,
    )
    started = appium.start(
        app_url=app_ref,
        device_name=args.device,
        os_version=args.os_version,
        platform=platform,
        project=args.project,
        build_name=args.build_name,
        session_name=args.name,
    )
    sid = started["session_id"]
    state = {
        "session_id": sid,
        "app_url": app_ref,
        "platform": platform,
        "device": args.device,
        "os_version": args.os_version,
        "hub_base": appium.hub_base,
    }
    Path(args.session_file).write_text(json.dumps(state, indent=2), encoding="utf-8")
    print(json.dumps(state, indent=2))
    print(f"[browserstack] dashboard: https://app-automate.browserstack.com/sessions/{sid}")
    return 0


def cmd_device_screenshot(args: argparse.Namespace) -> int:
    sid = _load_session_id(args)
    appium = _make_appium_client(args)
    png = appium.screenshot(sid)
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(png)
    print(f"Saved screenshot ({len(png)} bytes) to {out}")
    return 0


def cmd_device_source(args: argparse.Namespace) -> int:
    sid = _load_session_id(args)
    appium = _make_appium_client(args)
    xml = appium.source(sid)
    if args.out:
        out = Path(args.out)
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(xml, encoding="utf-8")
        print(f"Saved UI source ({len(xml)} bytes) to {out}")
    else:
        print(xml)
    return 0


def cmd_device_tap(args: argparse.Namespace) -> int:
    sid = _load_session_id(args)
    _make_appium_client(args).tap(sid, args.x, args.y)
    print(f"Tapped ({args.x}, {args.y})")
    return 0


def cmd_device_swipe(args: argparse.Namespace) -> int:
    sid = _load_session_id(args)
    _make_appium_client(args).swipe(
        sid, args.x1, args.y1, args.x2, args.y2, args.ms, hold_ms=args.hold
    )
    print(f"Swiped ({args.x1}, {args.y1}) -> ({args.x2}, {args.y2})")
    return 0


def cmd_device_type(args: argparse.Namespace) -> int:
    sid = _load_session_id(args)
    _make_appium_client(args).type_text(sid, args.text)
    print(f"Typed {len(args.text)} characters")
    return 0


def cmd_device_key(args: argparse.Namespace) -> int:
    sid = _load_session_id(args)
    _make_appium_client(args).press_keycode(sid, args.keycode)
    print(f"Pressed keycode {args.keycode}")
    return 0


def cmd_device_rotate(args: argparse.Namespace) -> int:
    sid = _load_session_id(args)
    _make_appium_client(args).set_orientation(sid, args.orientation)
    print(f"Set orientation to {args.orientation.upper()}")
    return 0


def cmd_device_clipboard(args: argparse.Namespace) -> int:
    sid = _load_session_id(args)
    _make_appium_client(args).set_clipboard(sid, args.text)
    print(f"Set device clipboard ({len(args.text)} chars)")
    return 0


def cmd_device_logcat(args: argparse.Namespace) -> int:
    sid = _load_session_id(args)
    entries = _make_appium_client(args).logcat(sid)
    needle = (args.filter or "").lower()
    lines = [str(e.get("message", "")) for e in entries if isinstance(e, dict)]
    if needle:
        lines = [ln for ln in lines if needle in ln.lower()]
    for ln in lines[-args.tail :]:
        print(ln)
    return 0


def cmd_device_stop(args: argparse.Namespace) -> int:
    sid = _load_session_id(args)
    _make_appium_client(args).stop(sid, status=args.status, reason=args.reason or "")
    path = Path(args.session_file)
    if path.is_file():
        path.unlink()
    print(f"Stopped session {sid}")
    return 0


def cmd_plan(args: argparse.Namespace) -> int:
    client = make_client(args)
    print(json.dumps(client.get_plan(), indent=2))
    return 0


def cmd_devices(args: argparse.Namespace) -> int:
    client = make_client(args)
    data = client.list_devices()
    if args.json:
        print(json.dumps(data, indent=2))
        return 0
    items = data if isinstance(data, list) else data.get("devices", [])
    needle = (args.filter or "").lower()
    for d in items:
        if isinstance(d, dict):
            name = d.get("device") or d.get("deviceName") or ""
            ver = d.get("os_version") or d.get("osVersion") or ""
            os_name = d.get("os") or "android"
            line = f"{name}-{ver} ({os_name})"
        else:
            line = str(d)
        if not needle or needle in line.lower():
            print(line)
    return 0


def cmd_upload_app(args: argparse.Namespace) -> int:
    client = make_client(args)
    res = client.upload_app(
        Path(args.apk), framework=args.framework, custom_id=args.custom_id
    )
    print(json.dumps(res, indent=2))
    return 0


def cmd_upload_suite(args: argparse.Namespace) -> int:
    client = make_client(args)
    res = client.upload_test_suite(Path(args.test_apk), custom_id=args.custom_id)
    print(json.dumps(res, indent=2))
    return 0


def cmd_run_build(args: argparse.Namespace) -> int:
    client = make_client(args)
    devices = args.device or [DEFAULT_DEVICE]
    started = client.start_flutter_build(
        app_url=args.app,
        test_suite_url=args.suite,
        devices=devices,
        project=args.project,
        build_tag=args.build_tag,
        device_logs=not args.no_device_logs,
        network_logs=args.network_logs,
        video=not args.no_video,
    )
    print(json.dumps(started, indent=2))
    build_id = started.get("build_id")
    if not build_id:
        raise BrowserStackError(f"No build_id returned: {started}")
    if not args.wait:
        return 0
    result = wait_for_build(
        client,
        str(build_id),
        poll_interval=args.poll_interval,
        timeout=args.timeout,
    )
    status = str(result.get("status", "unknown")).lower()
    out_dir = Path(args.output_dir) if args.output_dir else None
    collect_build_artifacts(
        client,
        str(build_id),
        result,
        output_dir=out_dir,
        print_device_logs=status not in PASS_STATUSES,
    )
    print(f"[browserstack] final build {build_id} status: {status}")
    return 0 if status in PASS_STATUSES else 1


def cmd_run_e2e(args: argparse.Namespace) -> int:
    client = make_client(args)
    print(f"[browserstack] uploading app APK: {args.app_apk}", flush=True)
    app_res = client.upload_app(
        Path(args.app_apk), framework="flutter", custom_id=args.app_custom_id
    )
    app_url = app_res.get("app_url")
    if not app_url:
        raise BrowserStackError(f"App upload did not return app_url: {app_res}")
    print(f"[browserstack] app_url = {app_url}", flush=True)

    print(f"[browserstack] uploading test suite APK: {args.test_apk}", flush=True)
    suite_res = client.upload_test_suite(
        Path(args.test_apk), custom_id=args.suite_custom_id
    )
    suite_url = suite_res.get("test_suite_url")
    if not suite_url:
        raise BrowserStackError(
            f"Test suite upload did not return test_suite_url: {suite_res}"
        )
    print(f"[browserstack] test_suite_url = {suite_url}", flush=True)

    devices = args.device or [DEFAULT_DEVICE]
    print(f"[browserstack] starting Flutter test build on {devices}", flush=True)
    started = client.start_flutter_build(
        app_url=str(app_url),
        test_suite_url=str(suite_url),
        devices=devices,
        project=args.project,
        build_tag=args.build_tag,
        device_logs=not args.no_device_logs,
        network_logs=args.network_logs,
        video=not args.no_video,
    )
    build_id = started.get("build_id")
    if not build_id:
        raise BrowserStackError(f"Build start did not return build_id: {started}")
    print(
        f"[browserstack] build_id = {build_id}\n"
        f"[browserstack] dashboard: https://app-automate.browserstack.com/dashboard/v2/builds/{build_id}",
        flush=True,
    )

    result = wait_for_build(
        client,
        str(build_id),
        poll_interval=args.poll_interval,
        timeout=args.timeout,
    )
    status = str(result.get("status", "unknown")).lower()
    out_dir = Path(args.output_dir) if args.output_dir else None
    collect_build_artifacts(
        client,
        str(build_id),
        result,
        output_dir=out_dir,
        print_device_logs=status not in PASS_STATUSES,
    )
    print(f"[browserstack] final build {build_id} status: {status}")
    return 0 if status in PASS_STATUSES else 1


def cmd_status(args: argparse.Namespace) -> int:
    client = make_client(args)
    data = (
        wait_for_build(
            client,
            args.build_id,
            poll_interval=args.poll_interval,
            timeout=args.timeout,
        )
        if args.wait
        else client.get_flutter_build(args.build_id)
    )
    print(json.dumps(data, indent=2))
    status = str(data.get("status", "")).lower()
    if args.wait:
        return 0 if status in PASS_STATUSES else 1
    return 0


def cmd_builds(args: argparse.Namespace) -> int:
    client = make_client(args)
    data = client.list_flutter_builds()
    if args.json:
        print(json.dumps(data, indent=2))
        return 0
    items = data if isinstance(data, list) else data.get("builds", [])
    for b in items[: args.limit]:
        if isinstance(b, dict):
            bid = b.get("id") or b.get("build_id") or "?"
            st = b.get("status") or "?"
            proj = b.get("project") or ""
            ts = b.get("start_time") or b.get("created_at") or ""
            print(f"{bid}  {st:<10}  {proj}  {ts}")
    return 0


def cmd_logs(args: argparse.Namespace) -> int:
    client = make_client(args)
    build_data = client.get_flutter_build(args.build_id)
    out_dir = Path(args.output_dir) if args.output_dir else None
    collect_build_artifacts(
        client,
        args.build_id,
        build_data,
        output_dir=out_dir,
        print_device_logs=True,
    )
    return 0


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        description="BrowserStack App Automate CLI for Rentgen Android testing."
    )
    p.add_argument("--username", help="BrowserStack username (or BROWSERSTACK_USERNAME)")
    p.add_argument(
        "--access-key", help="BrowserStack access key (or BROWSERSTACK_ACCESS_KEY)"
    )
    p.add_argument("--api-base", help=f"API base URL (default: {DEFAULT_API_BASE})")

    sub = p.add_subparsers(dest="command", required=True)

    sp_plan = sub.add_parser("plan", help="Show App Automate plan & parallel limits")
    sp_plan.set_defaults(func=cmd_plan)

    sp_dev = sub.add_parser("devices", help="List available Android test devices")
    sp_dev.add_argument("--filter", help="Case-insensitive substring filter")
    sp_dev.add_argument("--json", action="store_true", help="Output raw JSON")
    sp_dev.set_defaults(func=cmd_devices)

    sp_up_app = sub.add_parser("upload-app", help="Upload an Android APK/AAB")
    sp_up_app.add_argument("apk", help="Path to APK/AAB")
    sp_up_app.add_argument(
        "--framework",
        choices=("flutter", "espresso", "appium"),
        default="flutter",
    )
    sp_up_app.add_argument("--custom-id", help="Optional custom_id")
    sp_up_app.set_defaults(func=cmd_upload_app)

    sp_up_suite = sub.add_parser(
        "upload-suite", help="Upload an Android instrumentation test-suite APK"
    )
    sp_up_suite.add_argument("test_apk", help="Path to androidTest APK")
    sp_up_suite.add_argument("--custom-id", help="Optional custom_id")
    sp_up_suite.set_defaults(func=cmd_upload_suite)

    def add_build_flags(sp: argparse.ArgumentParser) -> None:
        sp.add_argument(
            "--device",
            action="append",
            help=f'Target device, e.g. "{DEFAULT_DEVICE}" (repeatable)',
        )
        sp.add_argument("--project", default="Rentgen")
        sp.add_argument("--build-tag", help="Build label shown in BrowserStack")
        sp.add_argument("--no-device-logs", action="store_true")
        sp.add_argument("--network-logs", action="store_true")
        sp.add_argument("--no-video", action="store_true")
        sp.add_argument("--poll-interval", type=int, default=10)
        sp.add_argument("--timeout", type=int, default=900)
        sp.add_argument("--output-dir", help="Directory to save JSON/JUnit/logcat files")

    sp_run = sub.add_parser("run-build", help="Start a build with already-uploaded IDs")
    sp_run.add_argument("--app", required=True, help="bs:// app URL or custom_id")
    sp_run.add_argument("--suite", required=True, help="bs:// testSuite URL or custom_id")
    sp_run.add_argument("--wait", action="store_true", help="Wait for completion")
    add_build_flags(sp_run)
    sp_run.set_defaults(func=cmd_run_build)

    sp_e2e = sub.add_parser(
        "run-e2e", help="Upload app + test APKs, run build, wait, and fetch reports"
    )
    sp_e2e.add_argument("app_apk", help="Path to app-debug.apk")
    sp_e2e.add_argument("test_apk", help="Path to app-debug-androidTest.apk")
    sp_e2e.add_argument("--app-custom-id", help="Optional custom_id for app APK")
    sp_e2e.add_argument("--suite-custom-id", help="Optional custom_id for test APK")
    add_build_flags(sp_e2e)
    sp_e2e.set_defaults(func=cmd_run_e2e)

    sp_status = sub.add_parser("status", help="Inspect a Flutter Android build")
    sp_status.add_argument("build_id")
    sp_status.add_argument("--wait", action="store_true")
    sp_status.add_argument("--poll-interval", type=int, default=10)
    sp_status.add_argument("--timeout", type=int, default=900)
    sp_status.set_defaults(func=cmd_status)

    sp_builds = sub.add_parser("builds", help="List recent Flutter Android builds")
    sp_builds.add_argument("--limit", type=int, default=10)
    sp_builds.add_argument("--json", action="store_true")
    sp_builds.set_defaults(func=cmd_builds)

    sp_logs = sub.add_parser(
        "logs", help="Download session details, JUnit reports, and logcat device logs"
    )
    sp_logs.add_argument("build_id")
    sp_logs.add_argument("--output-dir", help="Directory to save downloaded logs")
    sp_logs.set_defaults(func=cmd_logs)

    sp_dev_ctrl = sub.add_parser(
        "device", help="Interactive live Android phone control via Appium WebDriver"
    )
    sp_dev_ctrl.add_argument("--hub-base", help=f"Appium hub URL (default: {DEFAULT_HUB_BASE})")
    sp_dev_ctrl.add_argument("--session-id", help="Explicit Appium session ID")
    sp_dev_ctrl.add_argument(
        "--session-file",
        default=DEFAULT_SESSION_FILE,
        help=f"Session state file (default: {DEFAULT_SESSION_FILE})",
    )
    dsub = sp_dev_ctrl.add_subparsers(dest="device_cmd", required=True)

    d_start = dsub.add_parser("start", help="Upload APK/IPA (if local) and launch live device")
    d_start.add_argument("app", help="Local .apk/.ipa path or bs:// URL")
    d_start.add_argument("--platform", choices=("auto", "android", "ios"), default="auto")
    d_start.add_argument("--device", default="Google Pixel 8")
    d_start.add_argument("--os-version", default="14.0")
    d_start.add_argument("--project", default="Rentgen")
    d_start.add_argument("--build-name", default="Interactive Debug")
    d_start.add_argument("--name", default="Rentgen Live Session")
    d_start.add_argument("--custom-id", help="Optional custom_id on upload")
    d_start.set_defaults(func=cmd_device_start)

    d_shot = dsub.add_parser("screenshot", help="Save PNG screenshot of current screen")
    d_shot.add_argument("--out", default="/tmp/rentgen-screen.png")
    d_shot.set_defaults(func=cmd_device_screenshot)

    d_src = dsub.add_parser("source", help="Dump Android accessibility UI XML tree")
    d_src.add_argument("--out", help="Optional file path to save XML")
    d_src.set_defaults(func=cmd_device_source)

    d_tap = dsub.add_parser("tap", help="Tap screen coordinates (x y)")
    d_tap.add_argument("x", type=int)
    d_tap.add_argument("y", type=int)
    d_tap.set_defaults(func=cmd_device_tap)

    d_swipe = dsub.add_parser("swipe", help="Swipe from (x1 y1) to (x2 y2)")
    d_swipe.add_argument("x1", type=int)
    d_swipe.add_argument("y1", type=int)
    d_swipe.add_argument("x2", type=int)
    d_swipe.add_argument("y2", type=int)
    d_swipe.add_argument("--ms", type=int, default=350)
    d_swipe.add_argument("--hold", type=int, default=0, help="Long-press duration before moving (ms)")
    d_swipe.set_defaults(func=cmd_device_swipe)

    d_type = dsub.add_parser("type", help="Type text into focused input")
    d_type.add_argument("text")
    d_type.set_defaults(func=cmd_device_type)

    d_key = dsub.add_parser("key", help="Send Android keycode (4=BACK, 3=HOME, 66=ENTER)")
    d_key.add_argument("keycode", type=int)
    d_key.set_defaults(func=cmd_device_key)

    d_rot = dsub.add_parser("rotate", help="Set screen orientation")
    d_rot.add_argument("orientation", choices=("PORTRAIT", "LANDSCAPE"))
    d_rot.set_defaults(func=cmd_device_rotate)

    d_clip = dsub.add_parser("clipboard", help="Set Android device clipboard text")
    d_clip.add_argument("text")
    d_clip.set_defaults(func=cmd_device_clipboard)

    d_log = dsub.add_parser("logcat", help="Read live Android logcat from device")
    d_log.add_argument("--tail", type=int, default=120)
    d_log.add_argument("--filter", help="Case-insensitive substring filter")
    d_log.set_defaults(func=cmd_device_logcat)

    d_stop = dsub.add_parser("stop", help="End live session")
    d_stop.add_argument("--status", choices=("passed", "failed"))
    d_stop.add_argument("--reason", default="")
    d_stop.set_defaults(func=cmd_device_stop)

    return p


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        return args.func(args)
    except BrowserStackError as exc:
        print(f"[browserstack] ERROR: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
