"""Control.40 stock Bluetooth continuity and Unix owner preflight tests."""

from contextlib import contextmanager, redirect_stdout
import io
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import Mock, patch

from integration_test.control40_acceptance.test_control40 import SocketDaemon, request
from zero.control40 import install
from zero.control40.authority import Authority
from zero.control40.broker import Broker, PadIdentity
from zero.control40.native import NativeRpc


BTD = "btd.service"
TREE = "/system.slice"
WRITERS = {1001: install.PAD, 1002: BTD}
BROKER_PID = 1003
FOREIGN = 9001


def endpoints(path, owners, offset=0):
    """Two ss rows per connection, as returned by -H -x -n -p state established."""
    lines = []
    for n, pid in enumerate(owners, 1):
        listener, client = 4000 + n + offset, 5000 + n + offset
        lines.append(f'u_str 0 0 {path} {listener} * {client} users:(("robotd",pid=1000,fd={n}))')
        who = "" if pid is None else f' users:(("client-app",pid={pid},fd=5))'
        lines.append(f"u_str 0 0 * {client} {path} {listener}{who}")
    return "\n".join(lines) + "\n" if lines else ""


def call_preflight():
    argv = ["install.py", "--preflight", "--bind", "127.0.0.1", "--allow-client", "127.0.0.2"]
    with patch.object(sys, "argv", argv):
        install.main()


@contextmanager
def stock_system(*, btd_active, extra_client=None, unreadable=False, response=None,
                 btd_endpoint=None):
    with tempfile.TemporaryDirectory(prefix="btd-handover-") as directory:
        root = Path(directory)
        journal = root / "state.json"
        activation = root / "enabled"
        systemd = root / "systemd"
        live = {install.ROBOT, install.PAD} | ({BTD} if btd_active else set())
        managed = {install.PAD, BTD}
        command_log = []
        device_route = install.PUBLIC_SOCKET
        process_owners = {**WRITERS, BROKER_PID: install.SERVICE,
                          FOREIGN: "unmanaged-client.service"}
        original_read_text = Path.read_text

        def read_text(path, *args, **kwargs):
            parts = path.parts
            if path.name in ("cgroup", "comm") and path.parent.parent == Path("/proc"):
                number = int(parts[-2])
                if number not in process_owners:
                    raise OSError("owner vanished")
                if path.name == "comm":
                    return process_owners[number].removesuffix(".service")
                return f"0::{TREE}/{process_owners[number]}\n"
            return original_read_text(path, *args, **kwargs)

        def property_of(unit, name):
            if name == "User":
                return "root"
            if name == "Group":
                return "robot"
            if name == "Restart":
                return "always"
            if name == "ControlGroup":
                return f"{TREE}/{unit}" if unit in live else ""
            raise AssertionError((unit, name))

        def process_args(unit):
            if unit == install.ROBOT:
                return ["robotd", "--socket", device_route]
            if unit == BTD:
                return ["btd", "--robot-socket", btd_endpoint or install.PUBLIC_SOCKET]
            if unit == install.PAD:
                return ["padd", "--socket", install.PUBLIC_SOCKET]
            raise AssertionError(unit)

        def command(*args, **_kwargs):
            nonlocal device_route
            command_log.append(args)
            stdout = ""
            if args[0] == "ss":
                if unreadable:
                    raise subprocess.CalledProcessError(1, args, stderr="root socket inventory unavailable")
                if response is not None:
                    stdout = response
                else:
                    clients = [pid for pid, unit in WRITERS.items() if unit in live]
                    added = extra_client() if callable(extra_client) else extra_client
                    if added is not None:
                        clients.append(added)
                    stdout = endpoints(install.PUBLIC_SOCKET, clients)
                    if device_route == install.PRIVATE_SOCKET and install.SERVICE in live:
                        stdout += endpoints(install.PRIVATE_SOCKET, [BROKER_PID], offset=80)
            elif args[:2] == ("systemctl", "stop"):
                live.discard(args[2])
            elif args[:2] == ("systemctl", "start"):
                unit = args[2]
                if unit == install.ROBOT:
                    device_route = (install.PRIVATE_SOCKET if install.drop_in(install.ROBOT).exists()
                                    else install.PUBLIC_SOCKET)
                if unit == BTD and device_route == install.PRIVATE_SOCKET:
                    # The stock path now belongs to the broker. btd never
                    # changes its own private socket argument or writes directly.
                    assert install.SOCKET in live and install.SERVICE in live
                    assert "InaccessiblePaths=/run/sharkduck40-private" in install.drop_in(BTD).read_text()
                live.add(unit)
            elif args[:3] == ("systemctl", "enable", "--now"):
                live.add(args[3])
            elif args[:3] == ("systemctl", "disable", "--now"):
                live.difference_update(args[3:])
            return subprocess.CompletedProcess(args, 0, stdout, "")

        watch = Mock()
        watch.state.return_value = (False, 0)
        with patch.multiple(
            install, ROOT=root / "app", JOURNAL=journal, ACTIVATION=activation,
            SYSTEMD=systemd, CONFIG=root / "config", SYSUSERS=root / "sysusers",
            TMPFILES=root / "tmpfiles", PRIVATE_DIR=root / "private",
            RECORD=root / "neutral", WRITER=root / "lane",
            command=command, active=live.__contains__, present=managed.__contains__,
            property_of=property_of, process_args=process_args, NativeRpc=Mock(),
            require_stationary=Mock(), pad_present=lambda: False,
            pad_identity=lambda: (0, f"{TREE}/{install.PAD}"),
            healthcheck=Mock(), PadWatch=Mock(return_value=watch),
        ), patch.object(Path, "read_text", read_text):
            yield live, command_log, journal


@unittest.skipUnless(sys.platform == "linux" and os.geteuid() == 0, "requires local root preflight")
class BtdPreflightTests(unittest.TestCase):
    def test_apply_and_rollback_preserve_btd_activity_and_prevent_private_socket_bypass(self):
        for btd_was_active in (True, False):
            with self.subTest(btd_was_active=btd_was_active), stock_system(btd_active=btd_was_active) as state:
                live, calls, journal = state
                original = set(live)
                profile = install.preflight("127.0.0.1", ["127.0.0.2"])
                self.assertIn(BTD, profile.managed)
                self.assertEqual(BTD in profile.previously_active, btd_was_active)
                install.install(profile)
                self.assertEqual(BTD in live, btd_was_active)
                drop_in = install.drop_in(BTD)
                self.assertIn("InaccessiblePaths=/run/sharkduck40-private", drop_in.read_text())
                self.assertIn("After=sharkduck-control40.socket", drop_in.read_text())
                apply_calls = list(calls)
                if btd_was_active:
                    self.assertLess(apply_calls.index(("systemctl", "stop", BTD)),
                                    apply_calls.index(("systemctl", "stop", install.ROBOT)))
                    self.assertLess(apply_calls.index(("systemctl", "enable", "--now", install.SERVICE)),
                                    apply_calls.index(("systemctl", "start", BTD)))
                else:
                    self.assertNotIn(("systemctl", "start", BTD), apply_calls)
                install.rollback()
                self.assertEqual(live, original)
                self.assertFalse(drop_in.exists())
                self.assertFalse(journal.exists())
                self.assertFalse(any(BTD in item and item[1] in ("enable", "disable")
                                     for item in calls if item[0] == "systemctl"))

    def test_btd_pointing_to_a_private_endpoint_is_rejected_before_handover(self):
        with stock_system(btd_active=True, btd_endpoint=install.PRIVATE_SOCKET) as state:
            live, calls, journal = state
            original = set(live)
            with self.assertRaisesRegex(ValueError, "(?i)btd.*socket"):
                install.preflight("127.0.0.1", ["127.0.0.2"])
            self.assertEqual(live, original)
            self.assertFalse(journal.exists())
            self.assertFalse(any(item[0] == "systemctl" for item in calls))

    def test_unknown_client_is_rejected_before_any_service_changes(self):
        with stock_system(btd_active=True, extra_client=FOREIGN) as state:
            live, calls, journal = state
            original = set(live)
            output = io.StringIO()
            with redirect_stdout(output), self.assertRaisesRegex(ValueError, "(?i)client|socket|unit"):
                call_preflight()
            self.assertEqual(output.getvalue(), "")
            self.assertEqual(live, original)
            self.assertFalse(journal.exists())
            self.assertFalse(any(item[0] == "systemctl" for item in calls))

    def test_client_appearing_after_preflight_still_prevents_handover(self):
        added = None
        with stock_system(btd_active=True, extra_client=lambda: added) as state:
            live, calls, journal = state
            original = set(live)
            profile = install.preflight("127.0.0.1", ["127.0.0.2"])
            added = FOREIGN
            calls.clear()
            with self.assertRaisesRegex(ValueError, "(?i)client|socket|unit"):
                install.install(profile)
            self.assertEqual(live, original)
            self.assertFalse(any(item[:2] == ("systemctl", "stop") for item in calls))
            self.assertFalse(journal.exists())

    def test_unreadable_or_incomplete_root_inventory_is_not_a_ready_preflight(self):
        path = install.PUBLIC_SOCKET
        valid = endpoints(path, [1001])
        server_only, client_only = valid.splitlines()
        cases = (
            {"unreadable": True},
            {"response": server_only + "\n"},
            {"response": client_only + "\n"},
            {"response": "unrecognized socket inventory\n"},
            {"response": endpoints(path, [None])},
            {"response": valid.replace("4001", "no-inode", 1)},
        )
        for case in cases:
            with self.subTest(case=case), stock_system(btd_active=False, **case) as state:
                live, calls, journal = state
                original = set(live)
                output = io.StringIO()
                with redirect_stdout(output), self.assertRaises((ValueError, subprocess.CalledProcessError)):
                    call_preflight()
                self.assertEqual(output.getvalue(), "")
                self.assertEqual(live, original)
                self.assertFalse(journal.exists())
                self.assertFalse(any(item[0] == "systemctl" for item in calls))


@unittest.skipUnless(hasattr(socket, "SO_PEERCRED"), "requires Linux Unix credentials")
class BtdProxyTests(unittest.TestCase):
    def test_bluetooth_reads_continue_through_public_broker_while_motion_is_denied(self):
        with tempfile.TemporaryDirectory(prefix="btd-reads-") as directory, \
                socket.socket(socket.AF_UNIX) as public, socket.socket(socket.AF_UNIX) as private:
            root = Path(directory)
            public_path, private_path = str(root / "stock"), str(root / "private")
            public.bind(public_path)
            public.listen()
            private.bind(private_path)
            private.listen()
            daemon = SocketDaemon(private)
            daemon.thread.start()
            stopped = threading.Event()
            rpc = NativeRpc(private_path)
            authority = Mock(spec=Authority, physical_generation=1)
            # Current process has real Unix credentials but isn't in padd.service.
            identity = PadIdentity(os.getuid(), f"{TREE}/sharkduck-test/padd.service")
            broker = Broker(public, rpc, authority, identity)
            thread = threading.Thread(target=broker.serve, args=(stopped,), daemon=True)
            thread.start()
            reads = ["robot.health", "robot.policies", "robot.skills"]
            writes = ["robot.enable", "robot.do", "robot.init"]
            try:
                with socket.socket(socket.AF_UNIX) as bluetooth:
                    bluetooth.settimeout(2)
                    bluetooth.connect(public_path)
                    with bluetooth.makefile("rb") as stream:
                        for i, method in enumerate(reads + writes, 1):
                            reply = request(bluetooth, stream, i, method)
                            self.assertIn("result" if method in reads else "error", reply)
                            self.assertEqual(reply["id"], i)
                        self.assertIn("result", request(bluetooth, stream, 7, "robot.health"))
                self.assertEqual(daemon.calls, [*reads, "robot.health"])
                authority.forward_physical.assert_not_called()
            finally:
                stopped.set()
                daemon.stopped.set()
                thread.join(2)
                daemon.thread.join(2)


if __name__ == "__main__":
    unittest.main()
