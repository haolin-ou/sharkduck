"""Drive the installed APK through video, rotation, outage, and video-only retry."""

import argparse
import hashlib
import io
import json
import re
import subprocess
import time
import xml.etree.ElementTree as ET
from pathlib import Path
from urllib.request import urlopen

from PIL import Image


APP = "com.sharkduck.sharkduck"
XML = "/sdcard/sharkduck-video-acceptance.xml"
CAMERA = (75, 927, 1005, 1462)


class Acceptance:
    def __init__(self, options):
        self.options = options
        self.output = options.output
        self.output.mkdir(parents=True, exist_ok=True)
        self.logs = self.output / "signaling.jsonl"

    def adb(self, *arguments):
        return subprocess.check_output([
            str(self.options.adb), "-P", "5039", "-s", "emulator-5562", *arguments,
        ], timeout=55)

    def tree(self):
        self.adb("shell", "uiautomator", "dump", XML)
        return ET.fromstring(self.adb("shell", "cat", XML))

    def find(self, name, attribute="content-desc", timeout=12):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            for node in self.tree().iter("node"):
                if node.get(attribute) == name:
                    return node
        raise AssertionError(f"Android UI missing {name}")

    def tap(self, name, attribute="content-desc"):
        node = self.find(name, attribute)
        assert node.get("clickable") == "true", f"Disabled UI element: {name}"
        x1, y1, x2, y2 = map(int, re.findall(r"\d+", node.get("bounds")))
        self.adb("shell", "input", "tap", str((x1 + x2) // 2), str((y1 + y2) // 2))

    def capture(self, filename):
        image = self.adb("exec-out", "screencap", "-p")
        (self.output / filename).write_bytes(image)
        return image

    def wait_pattern(self, filename, clockwise=False):
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            image = self.adb("exec-out", "screencap", "-p")
            try:
                colors = pattern(image)
                check_orientation(colors, clockwise)
            except AssertionError:
                time.sleep(.5)
                continue
            (self.output / filename).write_bytes(image)
            return colors
        (self.output / "pattern-timeout.png").write_bytes(image)
        raise AssertionError(f"Pattern unavailable for {filename}")

    def wait_motion(self, filename, previous, clockwise=False):
        axis, minimum = (1, 12) if clockwise else (0, 20)
        for _ in range(4):
            time.sleep(.35)
            sample = self.wait_pattern(filename, clockwise)
            if abs(previous["magenta"][axis] - sample["magenta"][axis]) > minimum:
                return sample
        raise AssertionError(f"Synthetic marker failed to move for {filename}")

    def observations(self):
        with urlopen(f"http://127.0.0.1:{self.options.control_port}/_fixture/observations",
                     timeout=5) as response:
            return json.load(response)

    def stand(self, expected):
        self.tap("站立")
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            sample = self.observations()["actions"][self.base_actions:]
            if len(sample) >= expected:
                assert sample[-1]["operation"] == "stand" and sample[-1]["accepted"], sample
                return sample
            time.sleep(.15)
        raise AssertionError(f"Fixture did not confirm stand command {expected}")

    def events(self):
        return [json.loads(line) for line in self.logs.read_text(encoding="utf-8")
                .splitlines()[self.first_line:]]

    def run(self):
        with self.options.apk.open("rb") as apk:
            digest = hashlib.file_digest(apk, "sha256").hexdigest()
        assert digest == self.options.sha256.lower(), f"Unexpected SHA-256 {digest}"
        install = self.adb("install", "-r", str(self.options.apk)).decode()
        assert "Success" in install, install
        self.adb("shell", "am", "force-stop", APP)
        cold = self.adb("shell", "am", "start", "-W", "-n", f"{APP}/.MainActivity").decode()
        assert "Status: ok" in cold and "LaunchState: COLD" in cold, cold
        (self.output / "retest-apk-and-launch.log").write_text(
            f"APK SHA-256 {digest}\n{install}{cold}", encoding="utf-8"
        )
        self.first_line = len(self.logs.read_text(encoding="utf-8").splitlines())
        self.base_actions = len(self.observations()["actions"])
        self.tap("android.widget.EditText", "class")
        field = self.find("android.widget.EditText", "class")
        assert field.get("focused") == "true", "Android endpoint field did not gain focus"
        endpoint = f"10.0.2.2:{self.options.control_port}"
        self.adb("shell", "input", "keycombination", "113", "29")  # Ctrl+A
        self.adb("shell", "input", "text", endpoint)
        self.find(endpoint, "text")
        self.adb("shell", "input", "keyevent", "4")
        self.tap("连接")
        self.find("机器人在线")
        self.tap("打开视频")
        first = self.wait_pattern("live-a.png")
        second = self.wait_motion("live-b.png", first)
        self.stand(1)
        self.tap("旋转视频 90°")
        rotated = self.wait_pattern("rotated.png", clockwise=True)
        (self.output / "drop-camera").touch()
        self.find("视频已断开")
        self.find("视频信令已断开")
        self.find("机器人在线")
        self.capture("video-disconnected.png")
        self.stand(2)
        self.tap("重试视频")
        retry = self.wait_pattern("video-reconnected.png", clockwise=True)
        retry_second = self.wait_motion("video-reconnected-b.png", retry, clockwise=True)
        actions = self.stand(3)

        events = self.events()
        opens = [e for e in events if e["event"] == "control-sse-open"]
        closes = [e for e in events if e["event"] == "control-sse-close"]
        assert len(opens) == 1 and not closes, events
        assert {e["session"] for e in actions} == {opens[0]["control_session"]}, actions
        video_ids = [e["video_session"] for e in events if e["event"] == "websocket-open"]
        assert len(video_ids) == 2, events
        connected = [e["video_session"] for e in events
                     if e["event"] == "rtc-connection-state" and e["state"] == "connected"]
        assert connected == video_ids, events
        interrupted = [e["video_session"] for e in events if e["event"] == "video-transport-drop"]
        assert interrupted == video_ids[:1], events
        packet_counts = {video_id: max(
            [e["packets"] for e in events if e["event"] == "outbound-video-rtp"
             and e["video_session"] == video_id] or [0]) for video_id in video_ids}
        assert all(count > 0 for count in packet_counts.values()), packet_counts

        result = dict(apk_sha256=digest, control_session=opens[0]["control_session"],
                      actions=actions, video_sessions=video_ids, video_rtp_packets=packet_counts,
                      pixel_centroids=dict(live_a=first, live_b=second, rotated=rotated,
                                           retry_a=retry, retry_b=retry_second))
        (self.output / "result.json").write_text(
            json.dumps(result, indent=2) + "\n", encoding="utf-8"
        )
        (self.output / "control-observations.json").write_text(
            json.dumps(self.observations(), indent=2) + "\n", encoding="utf-8"
        )
        print(json.dumps(result, indent=2))


def pattern(screenshot):
    image = Image.open(io.BytesIO(screenshot)).convert("RGB")
    assert image.size == (1080, 2340), image.size
    tags = {
        "red": lambda r, g, b: r > 155 and 25 < g < 105 and 20 < b < 115,
        "green": lambda r, g, b: 18 < r < 115 and g > 145 and 45 < b < 160,
        "blue": lambda r, g, b: 10 < r < 98 and 75 < g < 158 and b > 168,
        "yellow": lambda r, g, b: r > 155 and g > 140 and 22 < b < 110,
        "magenta": lambda r, g, b: r > 155 and 14 < g < 110 and b > 145,
    }
    sums = {tag: [0, 0, 0] for tag in tags}
    pixels = image.load()
    x1, y1, x2, y2 = CAMERA
    for y in range(y1, y2, 6):
        for x in range(x1, x2, 6):
            rgb = pixels[x, y]
            for tag, test in tags.items():
                if test(*rgb):
                    sums[tag][0] += x
                    sums[tag][1] += y
                    sums[tag][2] += 1
    assert all(count >= 20 for _, _, count in sums.values()), sums
    return {tag: [x // count, y // count] for tag, (x, y, count) in sums.items()}


def check_orientation(colors, clockwise):
    red, green, blue, yellow = (colors[tag] for tag in ("red", "green", "blue", "yellow"))
    top_left, top_right, bottom_left, bottom_right = (
        (blue, red, yellow, green) if clockwise else (red, green, blue, yellow)
    )
    assert top_right[0] - top_left[0] > 120 and bottom_right[0] - bottom_left[0] > 120, colors
    assert bottom_left[1] - top_left[1] > 120 and bottom_right[1] - top_right[1] > 120, colors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apk", required=True, type=Path)
    parser.add_argument("--sha256", required=True)
    parser.add_argument("--adb", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--control-port", type=int, default=49582)
    run = Acceptance(parser.parse_args())
    try:
        run.run()
    except Exception:
        run.capture("retest-failure.png")
        raise
    finally:
        (run.output / "retest-logcat.log").write_bytes(run.adb(
            "logcat", "-d", "-s", "System.err", "rtc", "FlutterWebRTCPlugin", "org.webrtc.Logging"
        ))


if __name__ == "__main__":
    main()
