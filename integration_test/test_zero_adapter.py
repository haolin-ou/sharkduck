"""Independent safety tests for the actual Zero adapter and timed helper."""
from contextlib import nullcontext
import copy
from pathlib import Path
import sys
import threading
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "zero"))
from sharkduck_extension import Denied, Extension, PostureProbe, add_status
from sharkduck_timed_input import guarded_command

OWNER_A = "a" * 40
OWNER_B = "b" * 40
FRAME = {
    "axes": {"lx": 0, "ly": 0.45, "rx": 0, "ry": 0, "dx": 0, "dy": 0, "lt": 0, "rt": 0},
    "buttons": [],
}
READY = {
    "service_sample_fresh": True,
    "service_sample_age_ms": 0,
    "service_compatible": True,
    "bus": {
        "mode": "motion",
        "phase": "control",
        "homed": True,
        "policy_enabled": True,
        "torque_off_pending": False,

        "native": {"torque_state_confirmed": True, "imu_ready": True},
    },
}


class ActionRefused(Exception):
    pass


class Clock:
    def __init__(self):
        self.now = 1_000_000_000

    def __call__(self):
        return self.now

    def advance(self, milliseconds):
        self.now += milliseconds * 1_000_000


class Store:
    ready = True
    robotd_epoch = 1

    def __init__(self):
        self.snapshot = copy.deepcopy(READY)

    def demand(self, *, fast, wait):
        assert fast and wait == 0

    def peek(self):
        return self.snapshot


class RobotEndpoint:
    sharkduck_guard = None

    def __init__(self):
        self.calls = []
        self.on_request = lambda: None
        self.result = {"accepted": True}

    def request(self, method, parameters=None):
        self.on_request()
        if self.sharkduck_guard:
            self.sharkduck_guard()
        self.calls.append((method, parameters))
        return self.result

    def close(self):
        pass


class RemoteInput:
    failure = None
    owner = None
    real = False
    mode = "drive"
    event_epoch = 0
    sharkduck_after_ns = 0

    def __init__(self, clock):
        self.clock = clock
        self.robot = RobotEndpoint()

    def events(self):
        pass

    def set_physical(self, value):
        self.real = value
        self.event_epoch += 1
        self.sharkduck_after_ns = self.clock()
        if value:
            self.owner = None

    def status(self, accepted=True, reason=None):
        return {
            "accepted": accepted,
            "reason": reason,
            "available": True,
            "owner": self.owner,
            "input_active": self.owner is not None,
            "real_connected": self.real,
            "input_mode": self.mode,
        }

    def release(self, *, takeover=False):
        self.owner = None

    def frame(self, frame):
        return frame["axes"], frame["buttons"]

    def original(self, message):
        if message["action"] == "state":
            axes = message["frame"]["axes"]
            self.robot.request("robot.move", {"forward": axes["ly"]})
            self.owner = message["owner"] if any(axes.values()) else None
        elif message["action"] == "skill":
            self.robot.request("robot.do", {"skill": message["skill"]})
        return self.status()


class Channel:
    def __init__(self, control):
        self.control = control
        self.calls = []
        self.after_dispatch = lambda _: None
        self.before_write = lambda _: None

    def request(self, message, dispatch=None):
        operation = message["action"]
        self.before_write(operation)
        with dispatch if dispatch is not None else nullcontext():
            self.calls.append(operation)
        if operation == "close":
            if self.control.owner == message["owner"]:
                self.control.release()
            return self.control.status()
        result = guarded_command(self.control, message, self.control.original, ActionRefused)
        self.after_dispatch(operation)
        return result


class Transport:
    def __init__(self, channel):
        self.input_channel = channel
        self.write_lock = threading.Lock()

    def _open_input(self):
        assert self.input_channel is not None


class ZeroAdapterTests(unittest.TestCase):
    def setUp(self):
        self.clock = Clock()
        time_patch = patch("sharkduck_timed_input.time.monotonic_ns", self.clock)
        time_patch.start()
        self.addCleanup(time_patch.stop)
        self.control = RemoteInput(self.clock)
        self.channel = Channel(self.control)
        self.store = Store()
        controller = SimpleNamespace(
            transport=Transport(self.channel),
            input_lock=threading.Lock(),
            ai_input_owner=None,
            ai_input_generation=0,
        )
        self.posture = RobotEndpoint()
        self.posture.result = {"sitting": False}
        self.service = SimpleNamespace(
            controller=controller,
            store=self.store,
            sharkduck_posture=PostureProbe("virtual", clock=self.clock, reader=self.posture),
        )
        self.adapter = Extension(self.service, lambda _: False, self.clock)

    def arm(self, owner=OWNER_A, seq=1):
        return self.adapter.arm(owner, seq)["permit"]

    def frame(self, owner, seq, permit):
        return self.adapter.action(owner, seq, {
            "operation": "frame", "permit": permit, "frame": FRAME, "mode": "drive",
        })

    def test_steady_input_rolls_permits_without_rearming(self):
        permit = self.arm()
        issued = {permit}
        for order in range(2, 8):
            self.clock.advance(110)
            received = self.frame(OWNER_A, order, permit)
            self.assertIs(received["owns_input"], True)
            permit = received["permit"]
            self.assertNotIn(permit, issued)
            issued.add(permit)
        self.assertEqual(self.channel.calls.count("sharkduck_probe"), 1)
        self.assertEqual(self.control.robot.calls, [("robot.move", {"forward": 0.45})] * 6)

    def test_held_old_frame_arrives_after_unreceived_release_and_new_owner(self):
        old = self.arm()
        self.clock.advance(350)
        new = self.arm(OWNER_B)
        self.assertTrue(self.frame(OWNER_B, 2, new)["accepted"])
        before = len(self.control.robot.calls)
        with self.assertRaisesRegex(Denied, "过期"):
            self.frame(OWNER_A, 2, old)
        self.assertEqual(len(self.control.robot.calls), before)
        self.assertEqual(self.control.owner, OWNER_B)

    def test_processed_release_retires_both_late_frame_and_arm(self):
        permit = self.arm()
        self.adapter.release(OWNER_A, 3)
        with self.assertRaises(Denied):
            self.frame(OWNER_A, 2, permit)
        with self.assertRaises(Denied):
            self.adapter.arm(OWNER_A, 4)
        self.assertEqual(self.control.robot.calls, [])
        self.assertTrue(self.frame(OWNER_B, 2, self.arm(OWNER_B))["accepted"])

    def test_arm_never_extends_an_existing_permit_or_moves_motors(self):
        original = self.arm()
        self.clock.advance(349)
        with self.assertRaises(Denied):
            self.adapter.arm(OWNER_A, 2)
        self.clock.advance(1)
        with self.assertRaises(Denied):
            self.frame(OWNER_A, 3, original)
        self.assertEqual(self.control.robot.calls, [])

    def test_permit_is_bound_to_owner_and_consumed_once(self):
        permit = self.arm()
        with self.assertRaises(Denied):
            self.frame(OWNER_B, 1, permit)
        accepted = self.frame(OWNER_A, 2, permit)
        self.assertTrue(accepted["accepted"])
        with self.assertRaises(Denied):
            self.frame(OWNER_A, 3, permit)
        self.assertEqual(len(self.control.robot.calls), 1)

    def test_socket_submission_after_expiry_cannot_reach_native_rpc(self):
        permit = self.arm()
        self.control.robot.on_request = lambda: self.clock.advance(350)
        result = self.frame(OWNER_A, 2, permit)
        self.assertFalse(result["accepted"])
        self.assertNotIn("permit", result)
        self.assertEqual(self.control.robot.calls, [])

    def test_physical_takeover_at_final_native_submission_denies_discrete_action(self):
        self.store.snapshot["bus"]["policy_enabled"] = False
        permit = self.arm()
        self.control.robot.on_request = lambda: self.control.set_physical(True)
        result = self.adapter.action(OWNER_A, 2, {
            "operation": "prepare_home", "permit": permit,
        })
        self.assertFalse(result["accepted"])
        self.assertTrue(result["real_connected"])
        self.assertEqual(self.control.robot.calls, [])

    def test_physical_handover_rejects_same_permit_even_after_controller_releases(self):
        permit = self.arm()
        self.clock.advance(1)
        self.control.set_physical(True)
        self.clock.advance(1)
        self.control.set_physical(False)
        result = self.frame(OWNER_A, 2, permit)
        self.assertFalse(result["accepted"])
        self.assertEqual(self.control.robot.calls, [])

    def test_raw_v340_without_sitting_uses_only_readonly_authoritative_policy(self):
        self.assertNotIn("sitting", self.store.snapshot["bus"])
        self.assertTrue(self.frame(OWNER_A, 2, self.arm())["accepted"])
        self.assertEqual(self.posture.calls, [("robot.policies", None)])
        self.adapter.release(OWNER_A, 3)
        self.posture.result = {}
        self.store.robotd_epoch += 1
        with self.assertRaises(Denied) as blocked:
            self.frame(OWNER_B, 2, self.arm(OWNER_B))
        self.assertEqual(blocked.exception.code, "not_ready")
        self.assertEqual(self.posture.calls, [("robot.policies", None)] * 2)
        self.assertEqual(self.control.robot.calls, [("robot.move", {"forward": 0.45})])

    def test_release_before_actual_channel_write_blocks_stale_dispatch(self):
        permit = self.arm()
        def retire(operation):
            if operation == "sharkduck_action":
                self.adapter.leases.release(OWNER_A, 3)

        self.channel.before_write = retire
        with self.assertRaises(Denied):
            self.frame(OWNER_A, 2, permit)
        self.assertEqual(self.channel.calls, ["sharkduck_probe"])
        self.assertEqual(self.control.robot.calls, [])

    def test_stale_state_disallows_motion_commands_before_ipc(self):
        self.store.snapshot["service_sample_fresh"] = False
        for owner, operation in ((OWNER_A, "stand"), (OWNER_B, "prepare_home")):
            permit = self.arm(owner)
            with self.assertRaises(Denied) as blocked:
                self.adapter.action(owner, 2, {"operation": operation, "permit": permit})
            self.assertEqual(blocked.exception.code, "not_ready")
        self.assertEqual(self.channel.calls, ["sharkduck_probe"] * 2)
        self.assertEqual(self.control.robot.calls, [])

    def test_explicit_actions_do_not_invent_button_edges(self):
        self.store.snapshot["bus"]["policy_enabled"] = False
        self.assertTrue(self.adapter.action(
            OWNER_A, 2, {"operation": "prepare_home", "permit": self.arm()},
        )["accepted"])
        self.assertTrue(self.adapter.action(
            OWNER_B, 2, {"operation": "stand", "permit": self.arm(OWNER_B)},
        )["accepted"])
        owner = "c" * 40
        self.assertTrue(self.adapter.action(
            owner, 2, {"operation": "relax", "permit": self.arm(owner)},
        )["accepted"])
        self.assertEqual(self.control.robot.calls, [
            ("robot.init", {}), ("robot.enable", {"on": True, "toggle": False}), ("robot.relax", {}),
        ])

    def test_raw_buttons_and_directional_skill_do_not_use_timed_frames(self):
        unsafe = (
            {**FRAME, "buttons": ["select"]},
            {**FRAME, "buttons": ["start"]},
            {**FRAME, "axes": {**FRAME["axes"], "dx": -1}},
        )
        for char, frame in zip("abc", unsafe):
            owner = char * 40
            permit = self.arm(owner)
            with self.assertRaises(Denied):
                self.adapter.action(owner, 2, {
                    "operation": "frame", "permit": permit, "frame": frame,
                })
        self.assertEqual(self.control.robot.calls, [])

    def test_arm_racing_with_physical_takeover_is_fenced_before_any_frame(self):
        def handover(operation):
            if operation == "sharkduck_probe":
                self.clock.advance(1)
                self.control.set_physical(True)
                self.clock.advance(1)
                self.control.set_physical(False)

        self.channel.after_dispatch = handover
        try:
            permit = self.adapter.arm(OWNER_A, 1).get("permit")
            if permit is not None:
                self.assertFalse(self.frame(OWNER_A, 2, permit)["accepted"])
        except Denied:
            pass
        self.assertEqual(self.control.robot.calls, [])

    def test_missing_ack_reports_unknown_after_one_native_call(self):
        self.store.snapshot["bus"]["policy_enabled"] = False
        permit = self.arm()

        def drop_ack(operation):
            if operation == "sharkduck_action":
                raise TimeoutError("synthetic ACK loss")

        self.channel.after_dispatch = drop_ack
        body = {"operation": "prepare_home", "permit": permit}
        result = self.adapter.action(OWNER_A, 2, body)
        self.assertEqual(result["outcome"], "unknown")
        self.assertFalse(result["accepted"])
        with self.assertRaises(Denied):
            self.adapter.action(OWNER_A, 3, body)
        self.assertEqual(self.control.robot.calls, [("robot.init", {})])

    def test_status_preserves_zero_unknown_and_stale_without_permit(self):
        snapshot = self.store.snapshot
        snapshot["servos"] = [
            {"id": 1, "name": "zero", "status": "live", "angle_deg": 0},
            {"id": 2, "name": "missing", "status": "live", "angle_deg": None},
            {"id": 3, "name": "last", "status": "stale", "angle_deg": 3.5},
        ]
        snapshot["imu"] = {"status": "live", "roll_deg": 0, "pitch_deg": None}
        self.arm()
        row = add_status({"online": True}, snapshot, 1.0, self.clock())
        detail = row["sharkduck"]
        self.assertEqual([joint["angle_deg"] for joint in detail["joints"]], [0, None, None])
        self.assertEqual(detail["roll_deg"], 0)
        self.assertIsNone(detail["pitch_deg"])
        self.assertNotIn("permit", str(row))


if __name__ == "__main__":
    unittest.main(verbosity=2)
