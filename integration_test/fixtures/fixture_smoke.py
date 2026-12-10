"""Self-test the fixture. This does not execute Flutter or the Zero adapter."""
import contextlib
import http.client
import json
from pathlib import Path
import subprocess
import sys
import unittest

FIXTURE = Path(__file__).with_name("v340_fixture.py")
BASE = "/api/mobile/"
CONTROL = BASE + "control"
STATUS = BASE + "status"
SCENARIO = "/_fixture/scenario"
ARM = BASE + "sharkduck/arm"
ACTION = BASE + "sharkduck/action"
RELEASE = BASE + "sharkduck/release"
IDENTITY = {"client": "fixture_smoke"}
FRAME = {
    "axes": {"lx": 0, "ly": 0.45, "rx": 0, "ry": 0, "dx": 0, "dy": 0, "lt": 0, "rt": 0},
    "buttons": [],
}


class FixtureSmoke(unittest.TestCase):
    def setUp(self):
        child = subprocess.Popen(
            [sys.executable, "-B", str(FIXTURE)], stdout=subprocess.PIPE, text=True
        )
        self.addCleanup(child.stdout.close)
        self.addCleanup(child.wait, 5)
        self.addCleanup(child.terminate)
        self.port = json.loads(child.stdout.readline())["port"]

    @contextlib.contextmanager
    def response(self, path, body=None, cookie=None):
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=4)
        headers = {"Cookie": cookie} if cookie else {}
        try:
            if body is None:
                connection.request("GET", path, headers=headers)
            else:
                connection.request("POST", path, json.dumps(body), {
                    **headers, "Content-Type": "application/json",
                })
            yield connection.getresponse()
        finally:
            connection.close()

    def request(self, path, body=None, cookie=None):
        with self.response(path, body, cookie) as reply:
            return reply.status, json.load(reply)

    def session(self):
        with self.response(BASE + "hello") as reply:
            self.assertEqual(reply.status, 200)
            self.assertEqual(json.load(reply)["hostname"], "fixture-duck")
            return reply.getheader("Set-Cookie").split(";", 1)[0]

    def test_v340_wire_contract_and_physical_priority(self):
        self.assertEqual(self.request(BASE + "health"), (200, {"ready": True, "version": "1.0.340"}))
        self.assertEqual(self.request(STATUS)[0], 401)
        cookie = self.session()
        self.assertEqual(self.request(STATUS, cookie=cookie)[1]["battery_v"], 7.4)
        self.assertEqual(self.request(BASE + "sharkduck/capabilities", cookie=cookie)[0], 404)
        self.assertTrue(self.request(
            CONTROL, {**IDENTITY, "seq": 1, "action": "connect"}, cookie
        )[1]["accepted"])
        body = {**IDENTITY, "action": "webpad_state", "frame": FRAME}
        self.assertTrue(self.request(CONTROL, {**body, "seq": 2}, cookie)[1]["input_active"])
        self.request(SCENARIO, {"physical": True})
        status = self.request(STATUS, cookie=cookie)[1]
        self.assertTrue(status["physical_gamepad"])
        self.assertFalse(status["controlled"])
        self.assertEqual(self.request(CONTROL, {**body, "seq": 3}, cookie)[0], 409)
        self.request(SCENARIO, {"physical": False})
        self.assertTrue(self.request(
            BASE + "release", {**IDENTITY, "seq": 4}, cookie
        )[1]["accepted"])
        self.assertEqual(self.request(CONTROL, {**body, "seq": 2}, cookie)[0], 409)
        observations = self.request("/_fixture/observations")[1]
        self.assertEqual([row["accepted"] for row in observations["frames"]], [True, True, False, True])

    def test_status_stream_preserves_zero_and_closes_on_injected_drop(self):
        with self.response(BASE + "status/stream", cookie=self.session()) as reply:
            self.assertEqual(reply.status, 200)
            self.assertIn("text/event-stream", reply.headers["Content-Type"])
            self.assertEqual(json.loads(reply.readline().removeprefix(b"data: "))["battery_v"], 7.4)
            self.assertEqual(reply.readline(), b"\n")
            self.request(SCENARIO, {"status": {"timestamp": 101, "battery_v": 0, "imu_ready": None}})
            sample = json.loads(reply.readline().removeprefix(b"data: "))
            self.assertEqual(sample["battery_v"], 0)
            self.assertIsNone(sample["imu_ready"])
            self.assertEqual(reply.readline(), b"\n")
            self.request(SCENARIO, {"drop_streams": True})
            self.assertEqual(reply.readline(), b"")

    def test_timed_frame_continues_across_permits_and_expired_permit_stays_dead(self):
        cookie = self.session()
        self.request(SCENARIO, {"extension": True})
        capability = self.request(BASE + "sharkduck/capabilities", cookie=cookie)[1]
        self.assertTrue(capability["timed_input"])
        permit = self.request(ARM, {**IDENTITY, "seq": 1}, cookie)[1]["permit"]
        frame = {**IDENTITY, "operation": "frame", "frame": FRAME}
        for seq in range(2, 6):
            self.request(SCENARIO, {"advance_ms": 120})
            status, accepted = self.request(ACTION, {**frame, "seq": seq, "permit": permit}, cookie)
            self.assertEqual(status, 200)
            self.assertNotEqual(accepted["permit"], permit)
            permit = accepted["permit"]
        self.request(SCENARIO, {"fault": {"path": RELEASE, "drop": True}})
        with self.assertRaises(http.client.RemoteDisconnected):
            self.request(RELEASE, {**IDENTITY, "seq": 6}, cookie)
        self.request(SCENARIO, {"advance_ms": 350})
        self.assertEqual(self.request(ACTION, {**frame, "seq": 7, "permit": permit}, cookie)[0], 409)
        data = self.request("/_fixture/observations")[1]
        self.assertEqual([row["accepted"] for row in data["actions"]], [True, True, True, True, False])
        self.assertNotIn(permit, json.dumps(data))


if __name__ == "__main__":
    unittest.main(verbosity=2)
