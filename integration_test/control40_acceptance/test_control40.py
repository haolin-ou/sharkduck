"""Control.40 safety tests against a synthetic daemon and Linux kernel credentials."""

from dataclasses import replace
from http.client import HTTPConnection
import json
import multiprocessing
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from zero.control40 import install, server
from zero.control40.authority import Authority, Readback, SubmittedUnknown
from zero.control40.broker import Broker, PadIdentity
from zero.control40.native import MotionRpc, NativeRpc, PadWatch
from zero.sharkduck_extension import Denied


AXES = dict(lx=0, ly=-.6, rx=.3, ry=.2, lt=.7, rt=0, dx=0, dy=0)
NEUTRAL_MOVE = ("robot.move", {"vx": 0, "vy": 0, "vyaw": 0})
NEUTRAL_HEAD = ("robot.head", {"neck_pitch": 0, "head_pitch": 0,
                              "head_yaw": 0, "head_roll": 0})
NEUTRAL_CALL = [("robot.mouth", {"open": 0}),
                ("robot.sound", {"tag": "wheee", "hold": False})]


def frame(permit, mode="head"):
    return {"operation": "frame", "permit": permit, "mode": mode,
            "frame": {"axes": dict(AXES), "buttons": []}}


class FakeDaemon:
    def __init__(self):
        self.submissions = []
        self.before_send = None
        self.fail_neutral = False
        self.uncertain_request = False

    def notify(self, commands, *, check):
        event = self.before_send
        self.before_send = None
        if event is not None:
            event()
        check()
        if self.fail_neutral and commands[0] == NEUTRAL_MOVE:
            raise OSError("Synthetic disconnect")
        self.submissions.extend(commands)

    def neutralize(self, commands, *, check):
        self.notify(commands, check=check)

    def request(self, method, params, *, check):
        check()
        self.submissions.append((method, params))
        if self.uncertain_request:
            raise SubmittedUnknown()
        return {"accepted": True}


class Marker:
    def __init__(self):
        self.value = None

    def set(self, *, head, calling):
        self.value = (head, calling)

    def clear(self):
        self.value = None


class AuthorityTests(unittest.TestCase):
    def setUp(self):
        self.now = 1_000_000_000
        self.native = FakeDaemon()
        self.marker = Marker()
        self.isolated = True
        self.physical = False
        self.sample = Readback(self.now, self.now + 350_000_000,
                               True, True, True, True, False, True, True,
                               frozenset({"fixture_skill"}))
        self.control = Authority(self.native, lambda: self.sample,
                                 lambda: self.isolated, lambda: self.physical,
                                 self.marker, clock=lambda: self.now)

    def send_frame(self, owner="cloud-first", mode="head"):
        permit = self.control.arm(owner, 1)["permit"]
        return self.control.dispatch(owner, 2, frame(permit, mode))["permit"]

    def test_expiry_neutralizes_all_active_channels_and_rejects_old_permit(self):
        renewed = self.send_frame()
        self.assertEqual(self.marker.value, (True, True))
        self.native.submissions.clear()
        self.now += 400_000_001
        self.control.tick()
        self.assertEqual(self.native.submissions,
                         [NEUTRAL_MOVE, NEUTRAL_HEAD, *NEUTRAL_CALL])
        self.assertIsNone(self.marker.value)
        with self.assertRaises(Denied):
            self.control.dispatch("cloud-first", 3, frame(renewed))
        self.assertEqual(len(self.native.submissions), 4)

    def test_padd_is_forwarded_after_phone_neutral_and_cannot_revive_old_hold(self):
        renewed = self.send_frame()
        self.native.submissions.clear()
        physical = ("robot.move", {"vx": .08, "vy": 0, "vyaw": 0})
        self.physical = (True, 1)
        self.control.tick()
        self.control.forward_physical(
            *physical, expect_reply=False, verified_peer=lambda: True,
            peer_generation=self.control.physical_generation,
        )
        self.assertEqual(self.native.submissions,
                         [NEUTRAL_MOVE, NEUTRAL_HEAD, *NEUTRAL_CALL, physical])
        with self.assertRaises(Denied):
            self.control.arm("other-owner", 1)
        self.assertTrue(self.control.state()[1])
        self.now += 800_000_000
        self.physical = (False, 2)
        self.sample = replace(self.sample, sample_at=self.now, valid_until=self.now + 300_000_000)
        self.control.tick()
        with self.assertRaises(Denied):
            self.control.dispatch("cloud-first", 3, frame(renewed))
        self.assertEqual(self.native.submissions,
                         [NEUTRAL_MOVE, NEUTRAL_HEAD, *NEUTRAL_CALL, physical, NEUTRAL_MOVE])
        self.assertTrue(self.send_frame("fresh-owner"))

    def test_physical_or_topology_changes_at_submission_prevent_the_old_nonzero_frame(self):
        for field, value in [("physical", True), ("physical", None), ("isolated", False)]:
            with self.subTest(field=field, value=value):
                self.setUp()
                permit = self.control.arm("old", 1)["permit"]
                self.native.before_send = lambda: setattr(self, field, value)
                with self.assertRaises(Denied):
                    self.control.dispatch("old", 2, frame(permit, "drive"))
                self.assertTrue(all(params.get("vx", 0) == 0 and
                                    params.get("open", 0) == 0 and
                                    not params.get("hold", False)
                                    for _, params in self.native.submissions))

    def test_failed_neutral_keeps_obligation_and_blocks_both_lanes_until_clear(self):
        self.send_frame(mode="drive")
        self.native.submissions.clear()
        self.native.fail_neutral = True
        self.now += 400_000_001
        self.control.tick()
        self.assertEqual(self.marker.value, (False, True))
        self.assertFalse(self.control.state()[0])
        with self.assertRaises(Denied):
            self.control.arm("new", 1)
        self.physical = (True, 1)
        self.control.tick()
        with self.assertRaises(Denied):
            self.control.forward_physical(
                "robot.move", {"vx": .1}, expect_reply=False, verified_peer=lambda: True,
                peer_generation=self.control.physical_generation,
            )
        self.physical = (False, 2)
        self.assertEqual(self.native.submissions, [])
        self.native.fail_neutral = False
        self.control.tick()
        self.assertEqual(self.native.submissions, [NEUTRAL_MOVE, *NEUTRAL_CALL])
        self.assertIsNone(self.marker.value)

    def test_unseen_attach_and_detach_invalidates_even_unspent_permit(self):
        self.physical = (False, 1)
        permit = self.control.arm("before-hotplug", 1)["permit"]
        self.physical = (False, 3)
        with self.assertRaises(Denied):
            self.control.dispatch("before-hotplug", 2, frame(permit, "drive"))
        self.assertEqual(self.native.submissions, [])
        self.assertTrue(self.control.arm("after-hotplug", 1)["accepted"])

    def test_hotplug_epoch_clears_active_input_even_if_pad_is_already_absent(self):
        self.physical = (False, 10)
        renewed = self.send_frame()
        self.native.submissions.clear()
        self.physical = (False, 12)
        self.control.tick()
        self.assertEqual(self.native.submissions,
                         [NEUTRAL_MOVE, NEUTRAL_HEAD, *NEUTRAL_CALL])
        self.assertIsNone(self.marker.value)
        with self.assertRaises(Denied):
            self.control.dispatch("cloud-first", 3, frame(renewed))

    def test_hotplug_during_final_send_check_cannot_submit_nonzero_frame(self):
        self.physical = (False, 4)
        permit = self.control.arm("before-send", 1)["permit"]
        self.native.before_send = lambda: setattr(self, "physical", (False, 6))
        with self.assertRaises(Denied):
            self.control.dispatch("before-send", 2, frame(permit, "drive"))
        self.assertTrue(all(params.get("vx", 0) == 0 and
                            params.get("open", 0) == 0 and
                            not params.get("hold", False)
                            for _, params in self.native.submissions))

    def test_release_tombstone_blocks_delayed_frame_even_with_newer_sequence(self):
        renewed = self.send_frame(mode="drive")
        self.native.submissions.clear()
        self.assertTrue(self.control.release("cloud-first", 4)["accepted"])
        for seq in (3, 5):
            with self.assertRaises(Denied):
                self.control.dispatch("cloud-first", seq, frame(renewed, "drive"))
        self.assertEqual(self.native.submissions, [NEUTRAL_MOVE, *NEUTRAL_CALL])

    def test_requires_readback_and_does_not_hide_uncertain_finite_action(self):
        self.sample = replace(self.sample, fresh=False)
        permit = self.control.arm("unknown", 1)["permit"]
        with self.assertRaises(Denied):
            self.control.dispatch("unknown", 2, frame(permit))
        self.assertEqual(self.native.submissions, [])
        self.native.uncertain_request = True
        permit = self.control.arm("release-torque", 1)["permit"]
        result = self.control.dispatch("release-torque", 2, {
            "operation": "relax", "permit": permit,
        })
        self.assertFalse(result["accepted"])
        self.assertEqual(result["outcome"], "unknown")
        self.assertEqual(self.native.submissions, [("robot.relax", {})])
        self.assertTrue(self.control.state()[3])


def request(sock, stream, mid, method, params=None):
    payload = {"jsonrpc": "2.0", "id": mid, "method": method, "params": params or {}}
    raw = (json.dumps(payload) + "\n").encode()
    # Exercise real fragmentation on the stock client path.
    sock.sendall(raw[:8])
    sock.sendall(raw[8:])
    return json.loads(stream.readline())


def stock_client(path, cgroup, uid, parent, leave_cgroup=False):
    try:
        if cgroup is not None:
            (Path(cgroup) / "cgroup.procs").write_text(str(os.getpid()))
        if uid is not None:
            os.setgroups([])
            os.setgid(uid)
            os.setuid(uid)
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
            sock.settimeout(2)
            sock.connect(path)
            with sock.makefile("rb") as stream:
                parent.send(request(sock, stream, 1, "robot.health"))
                # A payload claim never substitutes for Linux credential/cgroup verification.
                parent.send(request(sock, stream, 2, "robot.move", {"vx": .1, "role": "padd"}))
                if leave_cgroup:
                    parent.send(os.getpid())
                    parent.recv()
                    parent.send(request(sock, stream, 3, "robot.move", {"vx": .2}))
    except Exception as error:
        parent.send(error)
    finally:
        parent.close()


class SocketDaemon:
    def __init__(self, listener):
        self.listener = listener
        self.stopped = threading.Event()
        self.calls = []
        self.thread = threading.Thread(target=self.run, daemon=True)

    def run(self):
        self.listener.settimeout(.1)
        while not self.stopped.is_set():
            try:
                peer, _ = self.listener.accept()
            except TimeoutError:
                continue
            except OSError:
                return
            threading.Thread(target=self.serve, args=(peer,), daemon=True).start()

    def serve(self, peer):
        with peer, peer.makefile("rb") as stream:
            for row in stream:
                message = json.loads(row)
                self.calls.append(message["method"])
                if "id" in message:
                    reply = {"jsonrpc": "2.0", "id": message["id"], "result": {"accepted": True}}
                    peer.sendall((json.dumps(reply) + "\n").encode())


@unittest.skipUnless(sys.platform == "linux" and hasattr(socket, "SO_PEERCRED"),
                     "requires Linux Unix credentials")
class KernelBrokerTests(unittest.TestCase):
    def test_live_kernel_uid_cgroup_and_revocation(self):
        if os.geteuid() != 0 or not os.access("/sys/fs/cgroup", os.W_OK):
            self.skipTest("requires a writable disposable Linux cgroup v2 as root")
        cgroup = Path("/sys/fs/cgroup") / f"sharkduck-test-{os.getpid()}"
        allowed = cgroup / "padd.service"
        denied = cgroup / "other.service"
        cgroup.mkdir()
        self.addCleanup(cgroup.rmdir)
        allowed.mkdir()
        self.addCleanup(allowed.rmdir)
        denied.mkdir()
        self.addCleanup(denied.rmdir)

        with tempfile.TemporaryDirectory(prefix="sdk40-") as directory:
            # The stock/public side is accessible to the unprivileged test worker.
            os.chmod(directory, 0o755)
            public_path = str(Path(directory) / "public")
            private_path = str(Path(directory) / "private")
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as public, \
                    socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as private:
                public.bind(public_path)
                os.chmod(public_path, 0o666)
                public.listen()
                private.bind(private_path)
                private.listen()
                fixture = SocketDaemon(private)
                fixture.thread.start()
                stopped = threading.Event()
                rpc = NativeRpc(private_path)
                authority = Authority(rpc, lambda: None, lambda: True, lambda: True, Marker())
                authority.tick()
                identity = PadIdentity(0, f"/{cgroup.name}/padd.service")
                broker = Broker(public, rpc, authority, identity)
                background = threading.Thread(target=broker.serve, args=(stopped,), daemon=True)
                background.start()
                try:
                    self.check_client(public_path, allowed, 65534, accepted=False)
                    self.check_client(public_path, denied, None, accepted=False)
                    self.check_client(public_path, allowed, None, accepted=True, denied=denied)
                    self.assertEqual(fixture.calls.count("robot.health"), 3)
                    self.assertEqual(fixture.calls.count("robot.move"), 1)
                finally:
                    stopped.set()
                    fixture.stopped.set()
                    background.join(2)
                    fixture.thread.join(2)

    def check_client(self, endpoint, cgroup, uid, *, accepted, denied=None):
        ctx = multiprocessing.get_context("spawn")
        parent, child = ctx.Pipe()
        worker = ctx.Process(target=stock_client, args=(endpoint, cgroup, uid, child, denied is not None))
        worker.start()
        child.close()
        try:
            def get():
                self.assertTrue(parent.poll(3), "timed out reading the isolated worker")
                value = parent.recv()
                if isinstance(value, Exception):
                    raise value
                return value

            self.assertIn("result", get())
            self.assertIn("result" if accepted else "error", get())
            if denied is not None:
                pid = get()
                self.assertEqual(pid, worker.pid)
                (denied / "cgroup.procs").write_text(str(pid))
                parent.send(None)
                self.assertIn("error", get())
        finally:
            parent.close()
            worker.join(3)
            if worker.is_alive():
                worker.terminate()
                worker.join(3)
        self.assertEqual(worker.exitcode, 0)


@unittest.skipUnless(hasattr(socket, "AF_UNIX"), "requires a Unix socket")
class OrderedLaneTests(unittest.TestCase):
    def test_late_ack_isolated_and_cleanup_follows_input_on_one_stream(self):
        with tempfile.TemporaryDirectory(prefix="ordered-") as directory:
            path = str(Path(directory) / "daemon")
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as daemon:
                daemon.bind(path)
                daemon.listen()
                daemon.settimeout(1)
                received = []
                failures = []
                stopped = threading.Event()

                def serve():
                    try:
                        peer, _ = daemon.accept()
                        with peer, peer.makefile("rb") as stream:
                            peer.settimeout(1)
                            previous = None
                            for line in stream:
                                record = json.loads(line)
                                method, params = record["method"], record["params"]
                                received.append((method, params))
                                if method == "robot.stop":
                                    return
                                if method == "robot.enable":
                                    previous = record["id"]
                                    continue
                                if "id" not in record:
                                    continue
                                reply_ids = (previous, record["id"]) if previous is not None else (record["id"],)
                                previous = None
                                for reply_id in reply_ids:
                                    reply = {"jsonrpc": "2.0", "id": reply_id,
                                             "result": {"accepted": True}}
                                    peer.sendall((json.dumps(reply) + "\n").encode())
                    except (OSError, ValueError) as error:
                        failures.append(error)
                    finally:
                        stopped.set()

                sender = threading.Thread(target=serve, daemon=True)
                sender.start()
                native = NativeRpc(path)
                with patch.object(native, "connect", wraps=native.connect) as connects:
                    lane = MotionRpc(native)
                    self.addCleanup(lane.close)
                    check = lambda: None
                    held = ("robot.move", {"vx": .1, "vy": 0, "vyaw": 0})
                    lane.notify([held], check=check)
                    with self.assertRaises(SubmittedUnknown):
                        lane.request("robot.enable", {"on": True}, check=check)
                    lane.neutralize([NEUTRAL_MOVE, NEUTRAL_HEAD, *NEUTRAL_CALL], check=check)
                    with self.assertRaises(SubmittedUnknown):
                        lane.request("robot.stop", {}, check=check)
                    with self.assertRaises(OSError):
                        lane.notify([held], check=check)
                    connects.assert_called_once()
                self.assertTrue(stopped.wait(2))
                sender.join(1)
                self.assertEqual(failures, [])
                self.assertEqual(received, [held, ("robot.enable", {"on": True}),
                                           NEUTRAL_MOVE, NEUTRAL_HEAD, *NEUTRAL_CALL,
                                           ("robot.stop", {})])


@unittest.skipUnless(hasattr(socket, "AF_NETLINK"), "requires Linux netlink constants")
class PadFeedTests(unittest.TestCase):
    @staticmethod
    def event(n, subsystem="input", *, pid=0, flags=0):
        raw = (f"change@/devices/virtual/{subsystem}\0SUBSYSTEM={subsystem}"
               f"\0SEQNUM={n}\0").encode()
        return raw, [], flags, (pid, 1)

    def watch(self, effects):
        feed = Mock()
        feed.recvmsg.side_effect = effects
        inspect = Mock(return_value=False)
        with patch("zero.control40.native.socket.socket", return_value=feed):
            watch = PadWatch(inspect=inspect, clock=lambda: 1.0)
        self.addCleanup(watch.close)
        return watch, feed, inspect

    def test_kernel_input_events_advance_epoch_even_when_scan_still_absent(self):
        eagain = BlockingIOError()
        watch, _, inspect = self.watch([
            eagain, self.event(10, "net"), eagain,
            self.event(111, pid=500), self.event(11), self.event(12), eagain, eagain,
        ])
        self.assertEqual(watch.state(), (False, 0))
        self.assertEqual(watch.state(), (False, 0))
        self.assertEqual(watch.state(), (False, 1))
        self.assertEqual(watch.state(), (False, 1))
        self.assertEqual(inspect.call_count, 2)

    def test_event_loss_or_malformed_message_keeps_control_feed_unavailable(self):
        faults = [
            self.event(25),
            self.event(11, flags=socket.MSG_TRUNC),
            (b"truncated-without-nul", [], 0, (0, 1)),
            (b"SUBSYSTEM=input\0SEQNUM=11\0SEQNUM=12\0", [], 0, (0, 1)),
            OSError("No buffer space available"),
        ]
        for fault in faults:
            with self.subTest(fault=fault):
                watch, feed, inspect = self.watch([self.event(10, "net"), BlockingIOError(), fault])
                self.assertEqual(watch.state(), (False, 0))
                self.assertEqual(watch.state(), (None, 1))
                self.assertEqual(watch.state(), (None, 1))
                feed.close.assert_called_once()
                inspect.assert_called_once()

class MobileHttpTests(unittest.TestCase):
    setUp = AuthorityTests.setUp
    @unittest.skipUnless(sys.platform == "linux", "Linux loopback alias sources required")
    def test_real_http_binds_permit_to_authorized_source_and_cookie(self):
        with tempfile.TemporaryDirectory() as directory:
            activation = Path(directory) / "enable"
            with patch.object(server, "ACTIVATION", activation):
                self.control.remote_enabled = server.control_enabled
                stopped = threading.Event()
                fault = Mock(return_value=False)
                monitor = Mock()
                monitor.status.return_value = {"online": True}
                self.control.faulted = fault
                controller = server.MobileController(
                    self.control, monitor, clients={"127.0.0.2"}, hostname="synthetic-control40",
                    stopped=stopped, control_configured=server.control_enabled, faulted=fault,
                )
                with server.MobileHttpServer(("127.0.0.1", 0), server.handler_for(controller)) as http:
                    worker = threading.Thread(target=http.serve_forever, daemon=True)
                    worker.start()
                    try:
                        self.exercise_http(http.server_port, activation, fault)
                    finally:
                        stopped.set()
                        http.shutdown()
                        worker.join(2)

    def exercise_http(self, port, activation, fault):
        def call(addr, path, *, cookie=None, body=None):
            connection = HTTPConnection("127.0.0.1", port, 2, source_address=(addr, 0))
            try:
                headers = {"Cookie": cookie} if cookie else {}
                if body is not None:
                    headers.update({"Content-Type": "application/json"})
                connection.request("GET" if body is None else "POST", "/api/mobile" + path,
                                   None if body is None else json.dumps(body), headers)
                response = connection.getresponse()
                return response.status, json.load(response), response.getheader("Set-Cookie")
            finally:
                connection.close()

        trusted, untrusted = "127.0.0.2", "127.0.0.3"
        ok, _, cookie = call(trusted, "/hello")
        self.assertEqual(ok, 200)
        cookie = cookie.split(";", 1)[0]
        gates = "/sharkduck/"
        payload = {"client": "local-app", "seq": 1}
        self.assertFalse(call(trusted, gates + "capabilities", cookie=cookie)[1]["timed_input"])
        self.assertNotEqual(call(trusted, gates + "arm", cookie=cookie, body=payload)[0], 200)
        activation.write_bytes(server.ACTIVATION_CONTENT)
        if os.geteuid() != 0:
            self.assertFalse(call(trusted, gates + "capabilities", cookie=cookie)[1]["timed_input"])
            return
        os.chown(activation, 65534, 65534)
        self.assertFalse(call(trusted, gates + "capabilities", cookie=cookie)[1]["timed_input"])
        os.chown(activation, 0, 0)
        activation.chmod(0o666)
        self.assertFalse(call(trusted, gates + "capabilities", cookie=cookie)[1]["timed_input"])
        activation.chmod(0o644)
        self.assertTrue(call(trusted, gates + "capabilities", cookie=cookie)[1]["timed_input"])
        self.assertEqual(call(untrusted, gates + "arm", cookie=cookie, body=payload)[0], 401)
        unknown_cookie = call(untrusted, "/hello")[2].split(";", 1)[0]
        self.assertFalse(call(untrusted, gates + "capabilities", cookie=unknown_cookie)[1]["timed_input"])
        self.assertEqual(call(untrusted, gates + "arm", cookie=unknown_cookie, body=payload)[0], 403)
        status, armed, _ = call(trusted, gates + "arm", cookie=cookie, body=payload)
        self.assertEqual(status, 200)
        self.assertTrue(armed["accepted"])
        second_cookie = call(trusted, "/hello")[2].split(";", 1)[0]
        operation = {**frame(armed["permit"], "drive"), **payload, "seq": 2}
        self.assertNotEqual(call(trusted, gates + "action", cookie=second_cookie, body=operation)[0], 200)
        self.assertEqual(self.native.submissions, [])
        self.assertTrue(call(trusted, gates + "action", cookie=cookie, body=operation)[1]["accepted"])
        applied = list(self.native.submissions)
        fault.return_value = True
        self.assertTrue(call(trusted, gates + "capabilities", cookie=cookie)[1]["timed_input"])
        self.assertTrue(call(trusted, "/status", cookie=cookie)[1]["sharkduck"]["control_fault"])
        denied, _, _ = call(trusted, gates + "arm", cookie=cookie,
                            body={"client": "another-app", "seq": 1})
        self.assertNotEqual(denied, 200)
        release = call(trusted, gates + "release", cookie=cookie,
                       body={**payload, "seq": 3})[1]
        self.assertFalse(release["accepted"])
        self.assertEqual(release["outcome"], "unknown")
        self.assertEqual(self.native.submissions, applied)
        fault.return_value = False
        activation.unlink()
        self.control.tick()
        self.assertEqual(self.native.submissions[-3:], [NEUTRAL_MOVE, *NEUTRAL_CALL])
        self.assertFalse(call(trusted, gates + "capabilities", cookie=cookie)[1]["timed_input"])


class InstallRollbackTests(unittest.TestCase):
    def test_failed_handover_restores_stock_services_and_preserves_unmanaged_files(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            systemd = root / "systemd"
            journal = root / "journal" / "state.json"
            activation = root / "config" / "enabled"
            original = systemd / "robotd.service"
            systemd.mkdir()
            original.write_bytes(b"original ExecStart and settings")
            deployed = systemd / "robotd.service.d" / "90-sharkduck-control40.conf"
            split_probe = Mock()
            profile = Mock(bind="127.0.0.1", original=["robotd"], previously_active=(
                install.PAD, "mediad.service",
            ))
            profile.managed = profile.previously_active
            daemon_args = profile.original
            profile.files.return_value = {deployed: b"private listener override",
                                          activation: server.ACTIVATION_CONTENT}
            live = {install.ROBOT, *profile.previously_active}
            events = []

            def command(*args, **_kwargs):
                nonlocal daemon_args
                events.append(args)
                if args[:2] == ("systemctl", "start"):
                    live.add(args[2])
                    if args[2] == install.ROBOT:
                        daemon_args = (["robotd", "--socket", install.PRIVATE_SOCKET]
                                       if deployed.exists() else profile.original)
                if args[:2] == ("systemctl", "stop"):
                    live.discard(args[2])
                if args[:3] == ("systemctl", "enable", "--now"):
                    live.add(args[3])
                if args[:3] == ("systemctl", "disable", "--now"):
                    live.difference_update(args[3:])
                return subprocess.CompletedProcess(args, 0, "", "")

            watch = Mock()
            watch.state.return_value = (False, 0)
            with patch.multiple(
                install, ROOT=root / "app", JOURNAL=journal, ACTIVATION=activation,
                PRIVATE_DIR=root / "private", RECORD=root / "pending",
                command=command, active=live.__contains__, NativeRpc=split_probe,
                require_stationary=Mock(), pad_present=lambda: False,
                process_args=lambda _: daemon_args, PadWatch=lambda: watch,
                WRITER=root / "lane",
                healthcheck=Mock(side_effect=ValueError("new read-only health check failed")),
            ):
                with self.assertRaisesRegex(ValueError, "new read-only health check failed"):
                    install.install(profile)
            self.assertFalse(deployed.exists())
            self.assertFalse(activation.exists())
            self.assertFalse(journal.exists())
            self.assertEqual(original.read_bytes(), b"original ExecStart and settings")
            self.assertEqual(live, {install.ROBOT, *profile.previously_active})
            self.assertNotIn("mircoduck-udp.service", [item[-1] for item in events])
            self.assertEqual(events[-3:], [
                ("systemctl", "start", install.ROBOT),
                ("systemctl", "start", install.PAD),
                ("systemctl", "start", "mediad.service"),
            ])
            split_probe.return_value.verify.assert_called_once()


if __name__ == "__main__":
    unittest.main()
