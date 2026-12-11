"""Explicit, limited mobile endpoints for the isolated control.40 profile."""

from argparse import ArgumentParser
from http.cookies import CookieError, SimpleCookie
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import hashlib
import hmac
import ipaddress
import json
import os
from pathlib import Path
import re
import secrets
import signal
import socket
import stat
import threading
import time

from zero.control40.authority import Authority, COMMANDS, SubmittedUnknown, neutral_commands
from zero.control40.broker import Broker, PadIdentity, inherited_listener
from zero.control40.native import BUILD, LaneRecord, LinuxProfile, MotionRpc, NativeMonitor, NativeRpc, NeutralMarker, PadWatch
from zero.sharkduck_extension import Denied, read_sequence

PREFIX = "/api/mobile"
COOKIE = "microduck_session"
CLIENT_ID = re.compile(r"[A-Za-z0-9_-]{8,80}")
MAX_REQUEST = 4096
SESSION_TTL = 900
DEFAULT_CONFIG = "/etc/sharkduck-control40/config.json"
PUBLIC_SOCKET = "/run/robotd.sock"
PRIVATE_SOCKET = "/run/sharkduck40-private/robotd.sock"
MARKER = "/run/sharkduck40-control/neutral.json"
LANE = "/run/sharkduck40-control/lane.json"
PRIVATE_GROUP = "sharkduck40"
ACTIVATION = Path("/etc/sharkduck-control40/control-enabled")
ACTIVATION_CONTENT = b"sharkduck-control40-profile-v1\n"


def control_enabled():
    try:
        metadata = ACTIVATION.lstat()
        return (stat.S_ISREG(metadata.st_mode) and metadata.st_uid == 0 and
                not (metadata.st_mode & 0o022) and ACTIVATION.read_bytes() == ACTIVATION_CONTENT)
    except OSError:
        return False


def _lan(value):
    if not isinstance(value, str):
        raise ValueError("A LAN IPv4 address is required")
    addr = ipaddress.IPv4Address(value)
    ranges = ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "127.0.0.0/8")
    if not any(addr in ipaddress.IPv4Network(range_) for range_ in ranges):
        raise ValueError("Bind and control addresses must be private IPv4")
    return str(addr)


def read_config(path):
    path = Path(path)
    meta = path.lstat()
    if (not stat.S_ISREG(meta.st_mode) or meta.st_uid != 0 or meta.st_mode & 0o022):
        raise ValueError("Configuration is not a protected regular file")
    data = json.loads(path.read_bytes())
    if not isinstance(data, dict) or set(data) != {"bind", "control_clients", "pad_uid", "pad_cgroup"}:
        raise ValueError("Unexpected profile configuration")
    addresses = data["control_clients"]
    if not isinstance(addresses, list) or not 1 <= len(addresses) <= 8:
        raise ValueError("Name the authorized phone addresses before activating control")
    return _lan(data["bind"]), frozenset(_lan(address) for address in addresses), PadIdentity(
        data["pad_uid"], data["pad_cgroup"],
    )


class Sessions:
    def __init__(self, clock=time.monotonic):
        self.clock = clock
        self.entries = {}
        self.lock = threading.Lock()

    def issue(self, address):
        token = secrets.token_hex(24)
        with self.lock:
            now = self.clock()
            self.entries = {key: value for key, value in self.entries.items() if value[1] > now}
            if len(self.entries) >= 128:
                raise Denied("busy", "Too many device sessions", 503)
            self.entries[token] = (address, now + SESSION_TTL)
        return token

    def get(self, address, header):
        try:
            cookie = SimpleCookie(header or "")
            token = cookie[COOKIE].value
        except (CookieError, KeyError):
            token = None
        with self.lock:
            record = self.entries.get(token)
            now = self.clock()
            if record is None or record[0] != address or record[1] <= now:
                raise Denied("session", "The device session expired", 401)
            self.entries[token] = (address, now + SESSION_TTL)
        return token


class MobileController:
    def __init__(self, authority, monitor, *, clients, hostname, stopped,
                 control_configured=lambda: True, faulted=lambda: False):
        self.authority = authority
        self.monitor = monitor
        self.clients = clients
        self.hostname = hostname
        self.stopped = stopped
        self.control_configured = control_configured
        self.faulted = faulted
        self.sessions = Sessions()
        self.stream_capacity = threading.BoundedSemaphore(5)

    def status(self):
        available, physical, occupied, relax = self.authority.state()
        row = self.monitor.status(
            hostname=self.hostname, available=available, physical=physical,
            occupied=occupied, pending_relax=relax,
        )
        row.setdefault("sharkduck", {})["control_fault"] = self.faulted()
        return row

    def get(self, path, address):
        if path == "/status":
            return self.status()
        if path == "/skills":
            sample = self.monitor.readback()
            return {"skills": sorted(sample.skills) if sample is not None else []}
        if path == "/sharkduck/capabilities":
            enabled = (self.control_configured() and address in self.clients and
                       not self.stopped.is_set())
            return {"version": 1, "timed_input": enabled, "joint_status": True,
                    "commands": list(COMMANDS) if enabled else []}
        raise Denied("route", "Unknown mobile endpoint", 404)

    def post(self, path, address, identity, data):
        if address not in self.clients or self.stopped.is_set():
            raise Denied("source", "This phone has not been authorized for control", 403)
        client = data.get("client")
        if not isinstance(client, str) or not CLIENT_ID.fullmatch(client):
            raise Denied("client", "Invalid control client", 400)
        owner = hmac.new(bytes.fromhex(identity), client.encode(), hashlib.sha256).hexdigest()[:40]
        seq = read_sequence(data)
        if path == "/sharkduck/arm":
            if set(data) != {"client", "seq"}:
                raise Denied("shape", "Invalid arm payload", 400)
            return self.authority.arm(owner, seq)
        if path == "/sharkduck/action":
            if set(data) - {"client", "seq", "operation", "permit", "frame", "mode", "skill"}:
                raise Denied("shape", "Invalid action payload", 400)
            return self.authority.dispatch(owner, seq, data)
        if path in ("/sharkduck/release", "/release"):
            if set(data) != {"client", "seq"}:
                raise Denied("shape", "Invalid release payload", 400)
            return self.authority.release(owner, seq)
        raise Denied("route", "Unknown mobile endpoint", 404)


def handler_for(controller):
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.0"

        def setup(self):
            self.request.settimeout(1.5)
            super().setup()

        def log_message(self, *_):
            pass

        def reply(self, value, status=200, cookie=None):
            data = json.dumps(value, separators=(",", ":"), allow_nan=False).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(data)))
            if cookie is not None:
                self.send_header("Set-Cookie", f"{COOKIE}={cookie}; Path={PREFIX}; HttpOnly; SameSite=Strict")
            self.end_headers()
            self.wfile.write(data)

        def error_reply(self, error):
            self.reply({"accepted": False, "reason": error.code}, error.status)

        def do_GET(self):
            try:
                if not self.path.startswith(PREFIX + "/"):
                    raise Denied("route", "Unknown route", 404)
                path, address = self.path[len(PREFIX):], self.client_address[0]
                if path == "/health":
                    self.reply({"ready": True, "version": BUILD, "protocol": "sharkduck-control40-v1"})
                elif path == "/hello":
                    self.reply({"hostname": controller.hostname, "setup_hotspot": False},
                               cookie=controller.sessions.issue(address))
                else:
                    controller.sessions.get(address, self.headers.get("Cookie"))
                    if path == "/status/stream":
                        self.stream_status(address)
                    else:
                        self.reply(controller.get(path, address))
            except Denied as error:
                self.error_reply(error)
            except OSError:
                return

        def stream_status(self, address):
            if not controller.stream_capacity.acquire(blocking=False):
                raise Denied("busy", "Too many telemetry streams", 503)
            try:
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                while not controller.stopped.is_set():
                    try:
                        controller.sessions.get(address, self.headers.get("Cookie"))
                        data = json.dumps(controller.status(), separators=(",", ":"), allow_nan=False)
                        self.wfile.write(("data: " + data + "\n\n").encode())
                        self.wfile.flush()
                    except (OSError, Denied):
                        return
                    controller.stopped.wait(.1)
            finally:
                controller.stream_capacity.release()

        def do_POST(self):
            try:
                if not self.path.startswith(PREFIX + "/"):
                    raise Denied("route", "Unknown route", 404)
                address = self.client_address[0]
                identity = controller.sessions.get(address, self.headers.get("Cookie"))
                length = int(self.headers.get("Content-Length", "0"))
                if not 1 <= length <= MAX_REQUEST:
                    raise ValueError("Invalid request length")
                body = json.loads(self.rfile.read(length))
                if not isinstance(body, dict):
                    raise ValueError("Expected an object")
                self.reply(controller.post(self.path[len(PREFIX):], address, identity, body))
            except Denied as error:
                self.error_reply(error)
            except ValueError:
                self.error_reply(Denied("request", "Invalid request", 400))
            except SubmittedUnknown:
                self.reply({"accepted": False, "outcome": "unknown"})
            except OSError:
                return

    return Handler


class MobileHttpServer(ThreadingHTTPServer):
    daemon_threads = True
    request_queue_size = 16

    def __init__(self, address, handler):
        self.capacity = threading.BoundedSemaphore(36)
        super().__init__(address, handler)

    def process_request(self, request, client_address):
        if not self.capacity.acquire(blocking=False):
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except BaseException:
            self.capacity.release()
            raise

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self.capacity.release()


def prepare(config):
    import grp
    bind, addresses, pad = read_config(config)
    native = NativeRpc(PRIVATE_SOCKET)
    profile = LinuxProfile(PUBLIC_SOCKET, PRIVATE_SOCKET, grp.getgrnam(PRIVATE_GROUP).gr_gid)
    native.verify()
    return bind, addresses, pad, native, profile, NeutralMarker(MARKER)


def resolve_previous_lane(native, profile, marker, lane):
    """Clear an interrupted writer only with independent proof of daemon reset."""
    try:
        origin = lane.get()
        neutral_due = marker.get() is not None
        if origin is None:
            return not neutral_due
        if not profile.valid():
            return False
        generation = native.generation()
        if generation == origin:
            return False
        started = time.monotonic()
        status = native.request("robot.busStatus")
        hardware = status.get("native")
        age = hardware.get("sample_age_ms") if isinstance(hardware, dict) else None
        if (status.get("build") != BUILD or status.get("fresh_sample") is not True or
                not isinstance(hardware, dict) or hardware.get("torque_state_confirmed") is not False or
                type(age) not in (int, float) or not 0 <= age < 350):
            return False
        if (not profile.valid() or native.generation() != generation or
                (time.monotonic() - started) * 1000 + age >= 350):
            return False
        marker.clear()
        lane.clear()
        return True
    except (OSError, ValueError, Denied, SubmittedUnknown):
        return False


def recover(config):
    """Re-enter read-only mode when an interrupted writer cannot be disproved."""
    _, _, _, native, profile, marker = prepare(config)
    resolve_previous_lane(native, profile, marker, LaneRecord(LANE))


def finish_control_lane(authority, motion, marker, faulted):
    confirmed = authority.shutdown()
    if not confirmed or faulted() or marker.get() is not None:
        return False
    return motion.finish(authority.require_isolation)


def run(config):
    bind, addresses, pad, native, profile, marker = prepare(config)
    lane = LaneRecord(LANE)
    blocked = not resolve_previous_lane(native, profile, marker, lane)
    stopped = threading.Event()
    monitor = NativeMonitor(native)
    motion = MotionRpc(native, lane, native.generation())
    pads = PadWatch()

    def faulted():
        return blocked or motion.failed or not profile.valid()

    authority = Authority(motion, monitor.readback, profile.valid, pads.state, marker,
                          remote_enabled=control_enabled, faulted=faulted)
    authority.tick()
    listener = inherited_listener(PUBLIC_SOCKET)
    broker = Broker(listener, native, authority, pad)
    hostname = socket.gethostname().strip()[:160] or "Microduck"
    mobile = MobileController(
        authority, monitor, clients=addresses, hostname=hostname, stopped=stopped,
        control_configured=control_enabled, faulted=faulted,
    )
    server = MobileHttpServer((bind, 8091), handler_for(mobile))
    signal.signal(signal.SIGTERM, lambda *_: stopped.set())
    signal.signal(signal.SIGINT, lambda *_: stopped.set())

    def read_native():
        while not stopped.is_set():
            monitor.capture()
            stopped.wait(.075)

    def expire_native_input():
        while not stopped.is_set():
            authority.tick()
            stopped.wait(.025)

    for work in (lambda: broker.serve(stopped), read_native,
                 lambda: monitor.subscribe_pose(stopped), expire_native_input, server.serve_forever):
        threading.Thread(target=work, daemon=True).start()
    try:
        stopped.wait()
    finally:
        try:
            finish_control_lane(authority, motion, marker, faulted)
        finally:
            motion.close()
            pads.close()
            listener.close()
            server.shutdown()
            server.server_close()


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--config", default=DEFAULT_CONFIG)
    parser.add_argument("--recover", action="store_true")
    args = parser.parse_args()
    if args.recover:
        recover(args.config)
    else:
        run(args.config)


if __name__ == "__main__":
    main()
