#!/usr/bin/env python3
"""Dependency-free Chromium viewport and follow-control QA for the Flutter fixture."""

import base64
import json
import os
import socket
import struct
import subprocess
import time
import urllib.request
from pathlib import Path
from urllib.parse import urlencode


CHROME = os.environ.get(
    "CHROME_PATH", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
)
REPO = Path(__file__).resolve().parents[1]
BUILD = Path(os.environ.get("ELP_QA_BUILD", "/tmp/elp-follow-v2-web"))
OUT = Path(
    os.environ.get(
        "ELP_QA_OUTPUT", REPO / "docs/agent/wp-06.2-follow-scroll-ux-v2/evidence"
    )
)


class WebSocket:
    def __init__(self, url):
        from urllib.parse import urlparse

        parsed = urlparse(url)
        self.socket = socket.create_connection((parsed.hostname, parsed.port), 5)
        self.socket.settimeout(5)
        key = base64.b64encode(os.urandom(16)).decode()
        path = parsed.path + (f"?{parsed.query}" if parsed.query else "")
        request = (
            f"GET {path} HTTP/1.1\r\n"
            f"Host: {parsed.hostname}:{parsed.port}\r\n"
            "Upgrade: websocket\r\nConnection: Upgrade\r\n"
            f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n"
            "Origin: http://localhost\r\n\r\n"
        )
        self.socket.sendall(request.encode())
        response = b""
        while b"\r\n\r\n" not in response:
            response += self.socket.recv(4096)
        if b" 101 " not in response.split(b"\r\n", 1)[0]:
            raise RuntimeError(response.decode(errors="replace"))
        self.sequence = 0
        self.events = []
        self.measurements = []
        self.errors = []

    def send(self, payload):
        data = json.dumps(payload).encode()
        mask = os.urandom(4)
        size = len(data)
        header = bytearray([0x81])
        if size < 126:
            header.append(0x80 | size)
        elif size < 65536:
            header.extend([0x80 | 126, size >> 8, size & 255])
        else:
            header.append(0x80 | 127)
            header.extend(struct.pack("!Q", size))
        header.extend(mask)
        self.socket.sendall(header + bytes(v ^ mask[i % 4] for i, v in enumerate(data)))

    def receive(self):
        first = self.socket.recv(2)
        if len(first) != 2:
            return None
        opcode, length = first[0] & 15, first[1] & 127
        if length == 126:
            length = struct.unpack("!H", self.socket.recv(2))[0]
        elif length == 127:
            length = struct.unpack("!Q", self.socket.recv(8))[0]
        mask = self.socket.recv(4) if first[1] & 128 else None
        data = bytearray()
        while len(data) < length:
            data.extend(self.socket.recv(length - len(data)))
        if mask:
            data = bytearray(v ^ mask[i % 4] for i, v in enumerate(data))
        if opcode == 9:
            self.socket.sendall(bytes([0x8A, len(data)]) + data)
            return None
        if opcode != 1:
            return None
        message = json.loads(data)
        if "method" in message:
            self.events.append(message)
            method, params = message["method"], message.get("params", {})
            if method == "Runtime.consoleAPICalled":
                args = params.get("args", [])
                value = args[0].get("value") if args else None
                if isinstance(value, str) and value.startswith("ELP_QA "):
                    sample = json.loads(value[7:])
                    self.measurements.append(sample)
            if method == "Runtime.exceptionThrown":
                self.errors.append(params.get("exceptionDetails", {}).get("text", "JS exception"))
            if method == "Runtime.consoleAPICalled" and params.get("type") == "error":
                text = " ".join(str(a.get("value", a.get("description", ""))) for a in params.get("args", []))
                self.errors.append(text)
        return message

    def call(self, method, params=None):
        self.sequence += 1
        request_id = self.sequence
        self.send({"id": request_id, "method": method, "params": params or {}})
        while True:
            message = self.receive()
            if message and message.get("id") == request_id:
                if "error" in message:
                    raise RuntimeError(f"{method}: {message['error']}")
                return message.get("result", {})

    def pump(self, seconds):
        deadline = time.monotonic() + seconds
        self.socket.settimeout(0.15)
        while time.monotonic() < deadline:
            try:
                self.receive()
            except socket.timeout:
                pass
        self.socket.settimeout(5)

    def screenshot(self, path):
        result = self.call("Page.captureScreenshot", {"format": "png", "fromSurface": True})
        Path(path).write_bytes(base64.b64decode(result["data"]))


def free_port():
    sock = socket.socket()
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
    sock.close()
    return port


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    chrome_port, http_port = free_port(), free_port()
    profile = Path(f"/tmp/elp-follow-cdp-{os.getpid()}")
    server = subprocess.Popen(
        ["python3", "-m", "http.server", str(http_port), "--bind", "127.0.0.1", "--directory", str(BUILD)],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    chrome = None
    try:
        time.sleep(0.5)
        chrome = subprocess.Popen(
            [CHROME, "--headless", "--no-sandbox", "--disable-gpu", "--no-first-run",
             "--no-default-browser-check", "--remote-allow-origins=*",
             f"--remote-debugging-port={chrome_port}", f"--user-data-dir={profile}", "about:blank"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        version = None
        for _ in range(60):
            try:
                version = json.load(urllib.request.urlopen(f"http://127.0.0.1:{chrome_port}/json/version", timeout=1))
                break
            except Exception:
                time.sleep(0.2)
        if not version:
            raise RuntimeError("Headless Chrome DevTools did not start")
        targets = json.load(urllib.request.urlopen(f"http://127.0.0.1:{chrome_port}/json/list", timeout=5))
        target = next(item for item in targets if item.get("type") == "page")
        cdp = WebSocket(target["webSocketDebuggerUrl"])
        cdp.call("Page.enable")
        cdp.call("Runtime.enable")
        results = []
        cases = [
            ("mobile-light", 393, 661, "light", 1, True),
            ("mobile-dark", 390, 650, "dark", 1, True),
            ("narrow-light", 320, 600, "light", 1, True),
            ("desktop-light", 900, 640, "light", 1, False),
            ("mobile-text-200", 393, 661, "light", 2, True),
        ]
        for name, width, height, theme, scale, mobile in cases:
            cdp.call("Emulation.setDeviceMetricsOverride", {
                "width": width, "height": height, "deviceScaleFactor": 1, "mobile": mobile
            })
            cdp.call("Emulation.setTouchEmulationEnabled", {"enabled": mobile, "maxTouchPoints": 1})
            before = len(cdp.measurements)
            cdp.call("Page.navigate", {"url": f"http://127.0.0.1:{http_port}/?theme={theme}&scale={scale}"})
            cdp.pump(2.0)
            if len(cdp.measurements) <= before:
                raise RuntimeError(f"No ELP_QA geometry for {name}")
            metrics = cdp.measurements[-1]
            cdp.screenshot(OUT / f"chromium-{name}.png")
            follow, cue, transcript, player = (metrics.get(k, {}) for k in ("followControl", "activeCue", "transcript", "player"))
            if follow.get("width", 0) < 44 or follow.get("height", 0) < 44:
                raise RuntimeError(f"Follow target is undersized ({name}): {follow}")
            for key in ("followControl", "subtitleSettings", "workspace-tab-0", "workspace-tab-1", "workspace-tab-2"):
                box = metrics.get(key, {})
                if not box or box.get("x", -1) < -1 or box["x"] + box["width"] > width + 1:
                    raise RuntimeError(f"{key} is missing or clipped in {name}: {box}")
            if cue and transcript and (cue["x"] < transcript["x"] - 1 or cue["x"] + cue["width"] > transcript["x"] + transcript["width"] + 1):
                raise RuntimeError(f"Active cue exceeds transcript width ({name}): {metrics}")
            results.append({"viewport": {"name": name, "width": width, "height": height, "theme": theme, "textScale": scale}, "metrics": metrics})
            if name == "mobile-light":
                cdp.screenshot(OUT / "chromium-mobile-following.png")
                start_position = metrics.get("positionMs")
                box = metrics.get("transcript")
                x = box["x"] + box["width"] / 2 if box else width / 2
                y = box["y"] + box["height"] / 2 if box else min(height * 0.55, player.get("y", height * 0.9) * 0.75)
                cdp.call("Input.synthesizeScrollGesture", {
                    "x": x, "y": y, "xDistance": 0, "yDistance": -220,
                    "speed": 900, "gestureSourceType": "touch",
                })
                cdp.pump(0.8)
                browsing = cdp.measurements[-1]
                cdp.screenshot(OUT / "chromium-mobile-browsing.png")
                if browsing.get("followTooltip") != "回到播放位置並恢復跟隨":
                    raise RuntimeError(f"Touch scroll did not enter Browsing: {browsing}")
                control = browsing["followControl"]
                cx, cy = control["x"] + control["width"] / 2, control["y"] + control["height"] / 2
                before_restore = len(cdp.measurements)
                cdp.call("Input.synthesizeTapGesture", {"x": cx, "y": cy, "gestureSourceType": "touch"})
                deadline = time.monotonic() + 2.5
                while time.monotonic() < deadline:
                    cdp.pump(0.2)
                    if len(cdp.measurements) > before_restore and cdp.measurements[-1].get("followTooltip") == "字幕跟隨中，點擊自由瀏覽":
                        break
                restored = cdp.measurements[-1]
                cdp.pump(0.8)
                if cdp.measurements:
                    restored = cdp.measurements[-1]
                cdp.screenshot(OUT / "chromium-mobile-restored.png")
                if restored.get("followTooltip") != "字幕跟隨中，點擊自由瀏覽":
                    raise RuntimeError(f"Follow control did not restore Following: {restored}")
                if restored.get("positionMs") != start_position:
                    raise RuntimeError(f"Follow changed audio position: {start_position} -> {restored.get('positionMs')}")
                results[-1]["followOperation"] = {
                    "input": "touch drag 220 CSS px in mobile viewport",
                    "audioPositionBefore": start_position,
                    "audioPositionAfter": restored.get("positionMs"),
                    "browsingTooltip": browsing.get("followTooltip"),
                    "restoredTooltip": restored.get("followTooltip"),
                    "browsingMetrics": browsing,
                    "restoredMetrics": restored,
                }
        if cdp.errors:
            raise RuntimeError("Chromium runtime errors: " + json.dumps(cdp.errors))
        (OUT / "browser-measurements.json").write_text(json.dumps({"browser": version.get("Browser"), "results": results}, ensure_ascii=False, indent=2))
        (OUT / "operation-record.json").write_text(json.dumps(results[0].get("followOperation", {}), ensure_ascii=False, indent=2))
        print(json.dumps({"browser": version.get("Browser"), "screenshots": len(list(OUT.glob("chromium-*.png"))), "operation": results[0].get("followOperation", {}), "errors": cdp.errors}, ensure_ascii=False, indent=2))
    finally:
        if chrome:
            chrome.terminate()
            try:
                chrome.wait(timeout=5)
            except subprocess.TimeoutExpired:
                chrome.kill()
        server.terminate()
        try:
            server.wait(timeout=3)
        except subprocess.TimeoutExpired:
            server.kill()
        import shutil
        shutil.rmtree(profile, ignore_errors=True)


if __name__ == "__main__":
    main()
