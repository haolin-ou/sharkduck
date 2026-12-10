"""Independent V340 HTTP fixture for localhost integration tests."""

import argparse
import json
import math
import re
import secrets
import threading
import time
from http import HTTPStatus
from http.cookies import SimpleCookie
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

COOKIE = "microduck_session"
HEALTH = "/api/mobile/health"
HELLO = "/api/mobile/hello"
STATUS = "/api/mobile/status"
STREAM = "/api/mobile/status/stream"
CONTROL = "/api/mobile/control"
RELEASE = "/api/mobile/release"
CAPABILITIES = "/api/mobile/sharkduck/capabilities"
ACTION = "/api/mobile/sharkduck/action"
COMMANDS = ("prepare_home", "stand", "relax")
ARM = "/api/mobile/sharkduck/arm"
TIMED_RELEASE = "/api/mobile/sharkduck/release"
PERMIT_WINDOW_MS = 350
BUTTONS = {"start", "select", "a", "b", "x", "y", "rb"}
CLIENT = re.compile(r"[A-Za-z0-9_-]{8,80}\Z")
AXES = ("lx", "ly", "rx", "ry", "dx", "dy", "lt", "rt")


class Scenario:
    def __init__(self):
        self.condition = threading.Condition()
        self.sessions = {}
        self.frames = []
        self.actions = []
        self.extension = False
        self.now_ms = 0
        self.fixed_status_time = False
        self.latest_auto_tick = 0
        self.permits = {}
        self.arms = []
        self.timed_releases = []
        self.requests = []
        self.faults = {}
        self.sequence = {}
        self.owner = None
        self.physical = False
        self.status = {
            "online": True,
            "firmware": "fixture",
            "mode": "motion",
            "phase": "control",
            "timestamp": 100,
            "battery_v": 7.4,
            "hottest_servo_c": 29.0,
            "servo_online": 15,
            "servo_total": 15,
            "servo_sample_fresh": True,
            "servo_sample_age_ms": 0,
            "imu_ready": True,
            "input_mode": "drive",
            "message": "fixture",
        }
        self.revision = 0
        self.stream_generation = 0
        self.gates = {}

    def snapshot(self):
        row = {
            **self.status,
            "physical_gamepad": self.physical,
            "controlled": self.owner is not None,
        }
        if self.extension:
            tick = int(row["timestamp"] * 1000)
            if not self.fixed_status_time:
                tick = max(self.latest_auto_tick + 1, time.monotonic_ns() // 1_000_000)
                self.latest_auto_tick = tick
                row["timestamp"] = time.time()
            row["sharkduck"] = {
                "fresh": row["servo_sample_fresh"],
                "sample_tick_ms": tick,
                "status_tick_ms": tick,
                "homed": True,
                "policy_enabled": True,
                "torque_state": "on",
                "sitting": False,
                "torque_off_pending": False,
                **row.get("sharkduck", {}),
            }
        return row

    def changed(self):
        self.revision += 1
        self.condition.notify_all()

    def change(self, command):
        with self.condition:
            if "status" in command:
                update = command["status"]
                self.fixed_status_time |= "timestamp" in update
                self.status.update(update)
            if "extension" in command:
                self.extension = bool(command["extension"])
            if "physical" in command:
                self.physical = bool(command["physical"])
                if self.physical:
                    self.owner = None
                    self.permits.clear()
            if "advance_ms" in command:
                self.now_ms += command["advance_ms"]
                self.permits = {
                    owner: permit for owner, permit in self.permits.items()
                    if self.now_ms < permit[1]
                }
                if self.owner is not None and self.owner not in self.permits:
                    self.owner = None
            if "drop_streams" in command:
                self.stream_generation += 1
            if "fault" in command:
                fault = command["fault"]
                self.faults.setdefault(fault["path"], []).append(fault)
            if "open_gate" in command:
                self.gates.setdefault(command["open_gate"], threading.Event()).set()
            self.changed()

    def enter(self, path):
        with self.condition:
            self.requests.append(path)
            pending = self.faults.get(path, [])
            fault = pending.pop(0) if pending else {}
            name = fault.get("gate")
            return fault, self.gates.setdefault(name, threading.Event()) if name else None

    def record_control(self, session, path, body):
        client, order = body.get("client"), body.get("seq")
        if not isinstance(client, str) or CLIENT.fullmatch(client) is None:
            return 400, {"error": "invalid client"}
        if type(order) is not int or order <= 0:
            return 400, {"error": "invalid sequence"}
        action = "release" if path == RELEASE else body.get("action")
        if action not in ("connect", "release", "webpad_state"):
            return 400, {"error": "unsupported fixture action"}

        axes, buttons = {}, []
        if action == "webpad_state":
            frame = body.get("frame")
            if not isinstance(frame, dict) or set(frame) != {"axes", "buttons"}:
                return 400, {"error": "expected frame axes and buttons"}
            axes, buttons = frame["axes"], frame["buttons"]
            if not isinstance(axes, dict) or set(axes) != set(AXES):
                return 400, {"error": "expected the V340 axes"}
            if any(
                type(value) not in (int, float) or not math.isfinite(value)
                or not (0 if key in ("lt", "rt") else -1) <= value <= 1
                or (key in ("dx", "dy") and value not in (-1, 0, 1))
                for key, value in axes.items()
            ):
                return 400, {"error": "invalid axis value"}
            if (not isinstance(buttons, list) or any(type(item) is not str for item in buttons)
                    or len(buttons) != len(set(buttons)) or not set(buttons) <= BUTTONS):
                return 400, {"error": "invalid buttons"}

        with self.condition:
            session_number = self.sessions[session]
            owner = (session_number, client)
            lane = (owner, "prepare" if action == "connect" else "input")
            if order <= self.sequence.get(lane, 0):
                return 409, {"error": "sequence behind accepted input"}
            self.sequence[lane] = order
            rejected = action == "webpad_state" and (
                self.physical or self.owner not in (None, owner)
            )
            self.frames.append({
                "session": session_number,
                "seq": order,
                "action": action,
                "axes": axes,
                "buttons": buttons,
                "accepted": not rejected,
            })
            if rejected:
                reason = "physical controller owns input" if self.physical else "another client owns input"
                return 409, {"error": reason}
            if action == "release" and self.owner == owner:
                self.owner = None
            if action == "webpad_state":
                self.owner = owner if any(axes.values()) or buttons else None
            self.changed()
            return 200, {
                "accepted": True,
                "available": True,
                "real_connected": self.physical,
                "input_active": self.owner is not None,
                "owner": f"fixture-owner-{self.owner[0]}" if self.owner else None,
                "input_mode": self.status["input_mode"],
            }


    def issue_permit(self, owner):
        permit = "fixture-permit-" + secrets.token_hex(10)
        self.permits[owner] = (permit, self.now_ms + PERMIT_WINDOW_MS)
        return permit

    def record_timed(self, token, path, body):
        client, order = body.get("client"), body.get("seq")
        if not isinstance(client, str) or CLIENT.fullmatch(client) is None:
            return 400, {"error": "invalid client"}
        if type(order) is not int or order <= 0:
            return 400, {"error": "invalid sequence"}
        with self.condition:
            owner = (self.sessions[token], client)
            lane = (owner, "timed")
            if order <= self.sequence.get(lane, 0):
                return 409, {"error": "sequence behind accepted input"}
            data = {"session": owner[0], "seq": order}
            if path == TIMED_RELEASE:
                self.sequence[lane] = order
                self.permits.pop(owner, None)
                if self.owner == owner:
                    self.owner = None
                self.changed()
                self.timed_releases.append(data)
                return 200, {"accepted": True, "owns_input": False, "input_active": False}
            authorized = not self.physical and self.owner in (None, owner)
            if path == ARM:
                self.arms.append({**data, "accepted": authorized})
                if not authorized:
                    return 409, {"error": "robot input occupied"}
                self.sequence[lane] = order
                return 200, {"accepted": True, "permit": self.issue_permit(owner)}
            return self.timed_action(owner, lane, data, body, authorized)

    def timed_action(self, owner, lane, data, body, authorized):
        operation = body.get("operation")
        permit = self.permits.get(owner)
        valid = permit and body.get("permit") == permit[0] and self.now_ms < permit[1]
        if not authorized or not valid:
            self.actions.append({**data, "operation": operation, "accepted": False})
            return 409, {"error": "authority or permit unavailable"}
        if operation not in (*COMMANDS, "frame", "skill"):
            return 400, {"error": "unknown operation"}
        self.sequence[lane] = data["seq"]
        self.permits.pop(owner)
        if operation == "frame":
            frame = body.get("frame", {})
            axes = frame.get("axes")
            buttons = frame.get("buttons")
            if not isinstance(axes, dict) or set(axes) != set(AXES):
                return 400, {"error": "timed frames require the V340 axes"}
            mode = body.get("mode", "drive")
            if buttons != [] or axes["dx"] != 0 or axes["dy"] != 0 or mode not in ("drive", "head"):
                return 400, {"error": "timed frames reject implicit action controls and invalid modes"}
            self.owner = owner if any(axes.values()) else None
            self.actions.append({
                **data, "operation": operation, "accepted": True,
                "axes": axes, "buttons": buttons, "mode": mode,
            })
            self.changed()
            return 200, {
                "accepted": True, "permit": self.issue_permit(owner),
                "owns_input": self.owner == owner, "input_active": self.owner == owner,
            }
        extension_state = self.snapshot().get("sharkduck", {})
        accepted = extension_state.get("fresh") is True
        self.actions.append({**data, "operation": operation, "accepted": accepted})
        if not accepted:
            return 409, {"error": "fresh state unavailable"}
        return 200, {"accepted": True}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    @property
    def scenario(self):
        return self.server.scenario

    def respond(self, code, value, extra_headers=()):
        payload = json.dumps(value, allow_nan=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(payload)))
        for name, value in extra_headers:
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(payload)

    def decode(self):
        if self.headers.get_content_type() != "application/json":
            raise ValueError("missing JSON content type")
        length = int(self.headers.get("Content-Length", "0"))
        if not 0 < length <= 65536:
            raise ValueError("invalid JSON size")
        value = json.loads(self.rfile.read(length))
        if not isinstance(value, dict):
            raise ValueError("expected JSON object")
        return value

    def token(self):
        jar = SimpleCookie(self.headers.get("Cookie", ""))
        return jar[COOKIE].value if COOKIE in jar else None

    def stream(self):
        self.send_response(HTTPStatus.OK)
        self.send_header("Content-Type", "text/event-stream; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        state = self.scenario
        revision = -1
        with state.condition:
            generation = state.stream_generation
        while True:
            with state.condition:
                state.condition.wait_for(
                    lambda: state.revision != revision or state.stream_generation != generation,
                    timeout=0.08 if state.extension and not state.fixed_status_time else 2,
                )
                if state.stream_generation != generation:
                    return
                payload = ": fixture heartbeat"
                if state.revision != revision or (state.extension and not state.fixed_status_time):
                    revision = state.revision
                    payload = "data: " + json.dumps(state.snapshot(), allow_nan=False)
            self.wfile.write((payload + "\n\n").encode())
            self.wfile.flush()

    def do_GET(self):
        self.dispatch()

    def do_POST(self):
        self.dispatch()

    def dispatch(self):
        try:
            self.route(urlsplit(self.path).path)
        except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError):
            self.close_connection = True
        except (ValueError, KeyError, TypeError) as failure:
            self.respond(400, {"error": str(failure)})

    def route(self, path):
        state = self.scenario
        method = self.command
        if method == "POST" and path == "/_fixture/scenario":
            state.change(self.decode())
            self.respond(200, {"ok": True})
            return
        if method == "GET" and path == "/_fixture/observations":
            with state.condition:
                observations = {
                    "requests": list(state.requests),
                    "frames": list(state.frames),
                    "actions": list(state.actions),
                    "arms": list(state.arms),
                    "timed_releases": list(state.timed_releases),
                }
            self.respond(200, observations)
            return

        fault, gate = state.enter(path)
        if gate is not None and not gate.wait(timeout=30):
            self.respond(503, {"error": "fixture gate expired"})
            return
        if fault.get("drop") is True:
            self.close_connection = True
            return
        if "code" in fault:
            if method == "POST":
                self.decode()
            self.respond(fault["code"], fault.get("body", {"error": "fixture failure"}))
            return

        if method == "GET" and path == HEALTH:
            self.respond(200, {"ready": True, "version": "1.0.340"})
            return
        token = self.token()
        with state.condition:
            authenticated = token in state.sessions
        if method == "GET" and path == HELLO:
            headers = ()
            if not authenticated:
                token = "fixture-" + secrets.token_hex(12)
                with state.condition:
                    state.sessions[token] = len(state.sessions) + 1
                headers = (("Set-Cookie", f"{COOKIE}={token}; Path=/; HttpOnly; SameSite=Strict"),)
            host, port = self.server.server_address
            self.respond(200, {
                "setup_hotspot": False,
                "hostname": "fixture-duck",
                "addresses": [host],
                "port": port,
            }, headers)
            return
        if not authenticated:
            self.respond(401, {"error": "fixture session missing"})
            return
        if method == "GET" and path == STATUS:
            with state.condition:
                data = state.snapshot()
            self.respond(200, data)
        elif method == "GET" and path == STREAM:
            self.stream()
        elif method == "POST" and path in (CONTROL, RELEASE):
            result = state.record_control(token, path, self.decode())
            if fault.get("drop_reply") is not True:
                self.respond(*result)
        elif state.extension and method == "GET" and path == CAPABILITIES:
            self.respond(200, {
                "version": 1, "commands": COMMANDS, "joint_status": True, "timed_input": True,
            })
        elif state.extension and method == "POST" and path in (ARM, ACTION, TIMED_RELEASE):
            result = state.record_timed(token, path, self.decode())
            reply_gate = fault.get("reply_gate")
            if reply_gate:
                with state.condition:
                    event = state.gates.setdefault(reply_gate, threading.Event())
                if not event.wait(timeout=30):
                    self.respond(503, {"error": "fixture reply gate expired"})
                    return
            if fault.get("drop_reply") is not True:
                self.respond(*result)
        else:
            self.respond(404, {"error": "endpoint outside fixture scope"})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    options = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", options.port), Handler) as server:
        server.scenario = Scenario()
        print(json.dumps({"port": server.server_port}), flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
