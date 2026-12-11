"""Control.40 shutdown and physical connection generation regressions."""

import inspect
import json
from pathlib import Path
import socket
import tempfile
import threading
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

from integration_test.control40_acceptance import test_control40 as shared
from zero.control40 import server
from zero.control40.authority import Authority
from zero.control40.broker import Broker
from zero.control40.native import LaneRecord, NeutralMarker
from zero.sharkduck_extension import Denied


def forward(authority, method, params):
    options = {"expect_reply": True, "verified_peer": lambda: True}
    if "peer_generation" in inspect.signature(authority.forward_physical).parameters:
        options["peer_generation"] = authority.physical_generation
    return authority.forward_physical(method, params, **options)


class ShutdownFenceTests(unittest.TestCase):
    def test_live_motion_stream_does_not_clear_persisted_lane_on_neutral_refusal(self):
        with tempfile.TemporaryDirectory(prefix="shutdown-fence-") as directory:
            folder = Path(directory)
            lane_path = folder / "lane.json"
            marker = NeutralMarker(folder / "phone.json")
            native = Mock()
            native.generation.return_value = (150, 6000)
            profile = Mock()
            profile.valid.return_value = True
            daemon_events = []
            pending = []

            def write(payload):
                for raw in payload.splitlines():
                    item = json.loads(raw)
                    event = (item["method"], item.get("params", {}))
                    daemon_events.append(event)
                    if "id" in item:
                        # Healthy IPC and no App marker. The device refuses
                        # physical head neutral only, after applying head input.
                        result = {"healthy": True} if event[0] == "robot.health" else {
                            "accepted": event != shared.NEUTRAL_HEAD,
                        }
                        pending.append((json.dumps({
                            "jsonrpc": "2.0", "id": item["id"], "result": result,
                        }) + "\n").encode())

            connection = Mock()
            connection.sendall.side_effect = write
            connection.recv.side_effect = lambda _: pending.pop(0)
            native.connect.return_value = connection
            stopped = threading.Event()
            stopped.set()
            setup = (None, (), Mock(), native, profile, marker)
            pads = Mock()
            pads.state.return_value = (True, 1)

            def authority_factory(*args, **kwargs):
                authority = Authority(*args, **kwargs)
                authority.tick()
                self.assertTrue(forward(authority, "robot.head", {"head_pitch": .5})["accepted"])
                return authority

            with patch.multiple(
                server, LANE=str(lane_path), prepare=Mock(return_value=setup),
                PadWatch=Mock(return_value=pads), signal=Mock(), inherited_listener=Mock(),
                NativeMonitor=Mock(), MobileController=Mock(), MobileHttpServer=Mock(),
                Authority=authority_factory,
                threading=SimpleNamespace(Event=lambda: stopped, Thread=Mock()),
            ):
                server.run("synthetic-service")
                self.assertIn(("robot.head", {"head_pitch": .5}), daemon_events)
                self.assertIn(shared.NEUTRAL_HEAD, daemon_events)
                self.assertIsNone(marker.get())
                self.assertEqual((LaneRecord(lane_path).get(),
                                  ("robot.health", {}) in daemon_events),
                                 ((150, 6000), False),
                                 "A health barrier does not confirm physical neutral")
                server.recover("synthetic-service")
                self.assertEqual(LaneRecord(lane_path).get(), (150, 6000))

                def reopened_authority(*args, **kwargs):
                    authority = Authority(*args, **kwargs)
                    authority.tick()
                    self.assertFalse(authority.state()[0])
                    with self.assertRaises(Denied):
                        forward(authority, "robot.head", {"head_pitch": .5})
                    return authority

                with patch.object(server, "Authority", reopened_authority):
                    server.run("synthetic-service-restart")
                self.assertEqual(LaneRecord(lane_path).get(), (150, 6000))
            native.connect.assert_called_once()


@unittest.skipUnless(hasattr(socket, "AF_UNIX"), "requires Unix sockets")
class StalePhysicalConnectionTests(unittest.TestCase):
    setUp = shared.AuthorityTests.setUp

    def connect(self, bridge):
        client, peer = socket.socketpair()
        upstream, native_peer = socket.socketpair()
        for sock in (client, peer, upstream, native_peer):
            self.addCleanup(sock.close)
        client.settimeout(1)
        args = [peer, upstream, lambda: True]
        if "generation" in inspect.signature(bridge.relay).parameters:
            args.append(self.control.physical_generation)

        def worker():
            with peer, upstream:
                bridge.relay(*args)

        stream_worker = threading.Thread(target=worker, daemon=True)
        stream_worker.start()
        stream = client.makefile("rb")
        self.addCleanup(stream.close)

        def close():
            client.shutdown(socket.SHUT_RDWR)
            stream_worker.join(2)

        self.addCleanup(close)
        return client, stream

    def test_current_physical_stream_keeps_priority_after_applying_native_input(self):
        self.physical = (True, 1)
        self.control.tick()
        bridge = Broker(None, None, self.control, None)
        pad, stream = self.connect(bridge)
        mouth = ("robot.mouth", {"open": .8})
        self.assertIn("result", shared.request(pad, stream, 1, *mouth))
        self.assertEqual(self.native.submissions, [mouth])
        self.assertEqual(self.control.state()[:2], (True, True))
        with self.assertRaises(Denied):
            self.control.arm("another-phone", 1)

    def test_held_padd_buffer_cannot_replay_on_reattachment(self):
        self.physical = (True, 1)
        self.control.tick()
        bridge = Broker(None, None, self.control, None)
        old, previous = self.connect(bridge)
        head = ("robot.head", {"head_pitch": .35})
        mouth = ("robot.mouth", {"open": .8})
        for ident, command in enumerate((head, mouth), 1):
            self.assertIn("result", shared.request(old, previous, ident, *command))

        # Hot unplug has no final stock padd packet. The bridge confirms
        # neutral, then another physical pad is attached without reusing the stream.
        self.now += 900_000_000
        self.physical = (False, 2)
        self.control.tick()
        self.assertIn(shared.NEUTRAL_HEAD, self.native.submissions)
        self.assertIn(("robot.mouth", {"open": 0}), self.native.submissions)
        self.physical = (True, 3)
        self.control.tick()

        prior = list(self.native.submissions)
        try:
            denied = shared.request(old, previous, 3, *mouth)
        except (OSError, ValueError):
            denied = None
        if denied:
            self.assertIn("error", denied)
        self.assertEqual(self.native.submissions, prior, "An old stream reached the daemon")

        fresh, current = self.connect(bridge)
        self.assertIn("result", shared.request(fresh, current, 1, *mouth))
        self.assertEqual(self.native.submissions[-1], mouth)


if __name__ == "__main__":
    unittest.main()
