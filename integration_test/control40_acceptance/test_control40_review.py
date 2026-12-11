"""Behavioral regressions for review findings on the API40 control bridge."""

from contextlib import contextmanager
import inspect
import json
import multiprocessing
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import threading
import unittest
from unittest.mock import Mock, patch

from integration_test.control40_acceptance import test_control40 as shared
from integration_test.control40_acceptance.test_control40 import (
    Marker, NEUTRAL_CALL, NEUTRAL_HEAD, NEUTRAL_MOVE,
    SocketDaemon, frame, stock_client,
)
from zero.control40 import install, server
from zero.control40.authority import Authority, SubmittedUnknown
from zero.control40.broker import Broker, PadIdentity
from zero.control40.native import MotionRpc, NativeRpc, NeutralMarker


class PhysicalBehaviorTests(unittest.TestCase):
    setUp = shared.AuthorityTests.setUp

    def test_right_trigger_chirps_once_per_rising_edge(self):
        permit = self.control.arm("fixture-owner", 1)["permit"]
        counts = []
        for sequence, right_trigger in enumerate((.8, .8, 0., .8), 2):
            operation = frame(permit, "drive")
            operation["frame"]["axes"].update(lt=0., rt=right_trigger)
            reply = self.control.dispatch("fixture-owner", sequence, operation)
            self.assertTrue(reply["accepted"])
            permit = reply["permit"]
            counts.append(self.native.submissions.count(("robot.sound", {"tag": "chirp"})))
        self.assertEqual(counts, [1, 1, 1, 2])

    def test_physical_disappearance_clears_applied_head_mouth_and_held_sound(self):
        self.physical = (True, 1)
        commands = [
            ("robot.head", {"neck_pitch": .1, "head_pitch": .3, "head_yaw": .2, "head_roll": .4}),
            ("robot.mouth", {"open": .8}),
            ("robot.sound", {"tag": "wheee", "hold": True}),
        ]
        for method, values in commands:
            self.control.forward_physical(method, values, expect_reply=False,
                                          **self.physical_auth())
        self.assertEqual(self.native.submissions, commands)
        # Stock padd forgets its controller on unplug. It submits no stop frame.
        self.physical = (False, 2)
        self.now += 800_000_000
        self.control.tick()
        self.assertEqual(self.native.submissions[len(commands):],
                         [NEUTRAL_MOVE, NEUTRAL_HEAD, *NEUTRAL_CALL])

    def physical_auth(self):
        # New production checks this predicate adjacent to the actual write.
        # The frozen implementation cannot accept the argument.
        supported = inspect.signature(self.control.forward_physical).parameters
        options = {}
        if "verified_peer" in supported:
            options["verified_peer"] = lambda: True
        if "peer_generation" in supported:
            self.control.tick()
            options["peer_generation"] = self.control.physical_generation
        return options


@unittest.skipUnless(hasattr(socket, "AF_UNIX"), "requires Unix sockets")
class BrokenLaneTests(unittest.TestCase):
    def test_applied_axes_are_not_falsely_released_after_ack_disconnect(self):
        with tempfile.TemporaryDirectory(prefix="failed-writer-") as directory:
            root = Path(directory)
            path = str(root / "native.sock")
            marker = NeutralMarker(root / "neutral.json")
            lane_path = root / "lane.json"
            current = {}
            peers = []
            failures = []
            started = threading.Event()
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as listener:
                listener.bind(path)
                listener.listen()
                listener.settimeout(.15)
                stopping = threading.Event()

                def serve():
                    while not stopping.is_set():
                        try:
                            peer, _ = listener.accept()
                        except TimeoutError:
                            continue
                        except OSError:
                            return
                        peers.append(peer)
                        first = len(peers) == 1
                        try:
                            with peer, peer.makefile("rb") as stream:
                                for row in stream:
                                    packet = json.loads(row)
                                    method = packet["method"]
                                    ident = packet.get("id")
                                    if first and ident is not None:
                                        # Earlier held inputs are applied. Break the ordered
                                        # stream before acknowledging any recovery write.
                                        break
                                    current[method] = packet["params"]
                                    if method == "robot.sound":
                                        started.set()
                                    if ident is not None:
                                        ack = {"jsonrpc": "2.0", "id": ident,
                                               "result": {"accepted": True}}
                                        peer.sendall((json.dumps(ack) + "\n").encode())
                        except (OSError, ValueError) as error:
                            failures.append(error)

                daemon = threading.Thread(target=serve, daemon=True)
                daemon.start()
                try:
                    native = NativeRpc(path)
                    current_generation = (12345, 8000)
                    with patch.object(native, "generation", create=True,
                                      side_effect=lambda: current_generation), \
                            patch.object(native, "request", return_value={
                                "build": "1fa8438-feetech-ft6-control.40", "fresh_sample": True,
                                "native": {"torque_state_confirmed": False, "sample_age_ms": 5},
                            }):
                        motion = MotionRpc(native)
                        self.addCleanup(motion.close)
                        marker.set(head=True, calling=True)
                        # Record represents the writer that already touched the old daemon.
                        lane_path.write_text("[12345,8000]", encoding="ascii")
                        motion.notify([
                            ("robot.head", {"head_pitch": .5}),
                            ("robot.mouth", {"open": .8}),
                            ("robot.sound", {"tag": "wheee", "hold": True}),
                        ], check=lambda: None)
                        self.assertTrue(started.wait(2))
                        self.assertTrue(current["robot.sound"]["hold"])
                        with self.assertRaises(SubmittedUnknown):
                            motion.neutralize([NEUTRAL_MOVE, NEUTRAL_HEAD, *NEUTRAL_CALL],
                                              check=lambda: None)
                        self.assertTrue(motion.failed)
                        profile = Mock()
                        profile.valid.return_value = True
                        with patch.object(server, "prepare", return_value=(
                                None, None, None, native, profile, marker,
                            )), patch.object(server, "LANE", str(lane_path), create=True):
                            server.recover("isolated fixture")
                            self.assertEqual(len(peers), 1, "Opened a second writer on the same daemon")
                            self.assertEqual(marker.get(), {"head": True, "calling": True})
                            self.assertEqual(current["robot.head"], {"head_pitch": .5})
                            self.assertEqual(current["robot.mouth"], {"open": .8})
                            self.assertTrue(current["robot.sound"]["hold"])
                            self.assertTrue(lane_path.exists())

                            current_generation = (12345, 9000)
                            native.request.return_value["native"]["sample_age_ms"] = 500
                            server.recover("isolated fixture")
                            self.assertTrue(lane_path.exists(), "Stale readback cleared the fence")
                            native.request.return_value["native"]["sample_age_ms"] = 5
                            current.clear()  # a new synthetic daemon begins without old intents
                            server.recover("isolated fixture")
                            self.assertIsNone(marker.get())
                            self.assertFalse(lane_path.exists())
                            self.assertEqual(len(peers), 1)
                    self.assertEqual(failures, [])
                finally:
                    stopping.set()
                    daemon.join(1)


@contextmanager
def install_fixture(test, *, bridge):
    with tempfile.TemporaryDirectory(prefix="handover-") as directory:
        root = Path(directory)
        journal = root / "state.json"
        marker = root / "pending"
        activation = root / "enabled"
        deployed = root / "robotd-override"
        original = root / "original"
        original.write_bytes(b"stock")
        writers = (install.PAD, "mediad.service")
        profile = Mock(bind="127.0.0.1", original=["robotd"], previously_active=writers,
                       managed=writers)
        daemon_args = (["robotd", "--socket", install.PRIVATE_SOCKET] if bridge
                       else profile.original)
        files = {deployed: b"override", activation: server.ACTIVATION_CONTENT}
        profile.files.return_value = files
        live = {install.ROBOT, *writers}
        if bridge:
            live.update((install.SOCKET, install.SERVICE))
        events = []
        flags = {"torque": False, "change_on_stop": False, "fail_start": False,
                 "fail_verify": False}
        pauses = []

        def command(*args, **_kwargs):
            nonlocal daemon_args
            events.append(args)
            if args[:2] == ("systemctl", "stop"):
                unit = args[2]
                live.discard(unit)
                if unit in writers and flags["change_on_stop"]:
                    flags["torque"] = True
            if args[:2] == ("systemctl", "start"):
                if flags["fail_start"] and args[2] in writers:
                    flags["fail_start"] = False
                    raise OSError("stock writer temporarily failed")
                live.add(args[2])
                if args[2] == install.ROBOT:
                    daemon_args = (["robotd", "--socket", install.PRIVATE_SOCKET]
                                   if deployed.exists() else profile.original)
            if args[:3] == ("systemctl", "enable", "--now"):
                live.add(args[3])
            if args[:3] == ("systemctl", "disable", "--now"):
                live.difference_update(args[3:])
            return subprocess.CompletedProcess(args, 0, "", "")

        def probe(path):
            rpc = Mock(path=path)

            def verify():
                if flags["fail_verify"] and path == install.PUBLIC_SOCKET:
                    raise OSError("stock readback temporarily failed")

            rpc.verify.side_effect = verify
            return rpc

        def stationary(rpc):
            checks = tuple(sorted(live))
            pauses.append((rpc.path, checks, flags["torque"]))
            if flags["torque"]:
                raise ValueError("torque is on")
            if rpc.path == install.PRIVATE_SOCKET and not deployed.exists():
                raise ValueError("private socket disappeared after stock restore")

        watch = Mock()
        watch.state.return_value = (False, 0)
        with patch.multiple(
            install, ROOT=root / "app", JOURNAL=journal, ACTIVATION=activation,
            PRIVATE_DIR=root / "private", RECORD=marker, WRITER=root / "lane",
            command=command, active=live.__contains__, NativeRpc=probe,
            require_stationary=stationary, pad_present=lambda: False,
            process_args=lambda _: daemon_args, healthcheck=Mock(), PadWatch=lambda: watch,
            create=True,
        ), patch.object(install.time, "sleep"):
            if bridge:
                for path, data in files.items():
                    path.write_bytes(data)
                journal.write_text(json.dumps({
                    "files": {str(path): install.digest(data) for path, data in files.items()},
                    "active": list(writers), "managed": list(writers), "phase": "active",
                }), encoding="utf-8")
            yield profile, journal, activation, writers, live, events, flags, pauses
        test.assertEqual(original.read_bytes(), b"stock")


class HandoverBehaviorTests(unittest.TestCase):
    def test_install_rechecks_torque_after_old_writer_stop_and_does_not_restart(self):
        with install_fixture(self, bridge=False) as info:
            profile, _, activation, writers, live, events, flags, pauses = info
            flags["change_on_stop"] = True
            with self.assertRaises(ValueError):
                install.install(profile)
            self.assertIn(install.ROBOT, live)
            self.assertNotIn(("systemctl", "stop", install.ROBOT), events)
            self.assertFalse(activation.exists())
            self.assertTrue(any(on and all(unit not in states for unit in writers)
                                for _, states, on in pauses))

    def test_rollback_rechecks_torque_after_old_writer_stop_and_does_not_restart(self):
        with install_fixture(self, bridge=True) as info:
            _, journal, _, writers, live, events, flags, pauses = info
            flags["change_on_stop"] = True
            with self.assertRaises(ValueError):
                install.rollback()
            self.assertTrue(journal.exists())
            self.assertIn(install.ROBOT, live)
            self.assertNotIn(("systemctl", "stop", install.ROBOT), events)
            self.assertTrue(any(on and all(unit not in states for unit in writers)
                                for _, states, on in pauses))

    def test_rollback_can_resume_after_stock_client_start_or_final_probe_failure(self):
        for error in ("fail_start", "fail_verify"):
            with self.subTest(error=error), install_fixture(self, bridge=True) as info:
                _, journal, _, writers, live, events, flags, _ = info
                flags[error] = True
                with self.assertRaises(OSError):
                    install.rollback()
                self.assertTrue(journal.exists())
                self.assertIn(install.ROBOT, live)
                restarts = events.count(("systemctl", "start", install.ROBOT))
                flags[error] = False
                install.rollback()
                self.assertFalse(journal.exists())
                self.assertEqual(live, {install.ROBOT, *writers})
                self.assertEqual(events.count(("systemctl", "start", install.ROBOT)), restarts)


@unittest.skipUnless(hasattr(socket, "SO_PEERCRED"), "requires Linux Unix credentials")
class QueuedKernelIdentityTests(unittest.TestCase):
    def test_real_cgroup_revocation_between_queue_and_motion_send_is_denied(self):
        if os.geteuid() != 0 or not os.access("/sys/fs/cgroup", os.W_OK):
            self.skipTest("requires a writable disposable Linux cgroup v2 as root")
        cgroup = Path("/sys/fs/cgroup") / f"sharkduck-queue-{os.getpid()}"
        cgroup.mkdir()
        self.addCleanup(cgroup.rmdir)
        allowed, denied = cgroup / "padd.service", cgroup / "other.service"
        for subgroup in (allowed, denied):
            subgroup.mkdir()
            self.addCleanup(subgroup.rmdir)
        entered = threading.Event()

        class ObservableAuthority(Authority):
            def forward_physical(self, *args, **kwargs):
                entered.set()
                return super().forward_physical(*args, **kwargs)

        with tempfile.TemporaryDirectory(prefix="peer-queue-") as directory:
            root = Path(directory)
            public_path, private_path = str(root / "public"), str(root / "private")
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as public, \
                    socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as private:
                public.bind(public_path)
                public.listen()
                private.bind(private_path)
                private.listen()
                fixture = SocketDaemon(private)
                fixture.thread.start()
                stopped = threading.Event()
                rpc = NativeRpc(private_path)
                motion = MotionRpc(rpc)
                self.addCleanup(motion.close)
                authority = ObservableAuthority(motion, lambda: None, lambda: True,
                                               lambda: True, Marker())
                authority.tick()
                identity = PadIdentity(0, f"/{cgroup.name}/padd.service")
                broker = Broker(public, rpc, authority, identity)
                relay = threading.Thread(target=broker.serve, args=(stopped,), daemon=True)
                relay.start()
                ctx = multiprocessing.get_context("spawn")
                parent, child = ctx.Pipe()
                worker = ctx.Process(target=stock_client, args=(public_path, allowed, None, child))
                try:
                    with authority.lock:
                        worker.start()
                        child.close()
                        self.assertTrue(parent.poll(3))
                        self.assertIn("result", parent.recv())
                        self.assertTrue(entered.wait(.7), "physical write never reached the queue")
                        (denied / "cgroup.procs").write_text(str(worker.pid))
                    self.assertTrue(parent.poll(3))
                    self.assertIn("error", parent.recv())
                    self.assertNotIn("robot.move", fixture.calls)
                finally:
                    parent.close()
                    if worker.pid is not None:
                        worker.join(2)
                        if worker.is_alive():
                            worker.terminate()
                            worker.join(2)
                    stopped.set()
                    fixture.stopped.set()
                    relay.join(2)
                    fixture.thread.join(2)


if __name__ == "__main__":
    unittest.main()
