"""Timed HTTP commands for the fixed V340 Zero mobile console."""

from contextlib import contextmanager
from dataclasses import dataclass
import math
import re
import secrets
import threading
import time


CAPABILITIES = {
    "version": 1,
    "timed_input": True,
    "commands": ["prepare_home", "stand", "relax"],
    "joint_status": True,
}
OPERATIONS = frozenset(("frame", "skill", *CAPABILITIES["commands"]))
AXES = ("lx", "ly", "rx", "ry", "lt", "rt", "dx", "dy")
PERMIT_NS = 350_000_000
ENTRY_NS = 60_000_000_000
MAX_CLIENTS = 1024


class Denied(Exception):
    def __init__(self, code, message, status=409):
        super().__init__(message)
        self.code = code
        self.status = status


@dataclass
class Entry:
    seq: int
    valid_until: int
    armed_at: int = 0
    arbiter_generation: int = 0
    deadline: int = 0
    token: str = ""
    closed: bool = False


class LeaseBook:
    """Single-use permits, bound to the upstream authenticated owner."""

    def __init__(self, clock=time.monotonic_ns):
        self.clock = clock
        self.entries = {}
        self.lock = threading.Lock()

    def _entry(self, owner, seq):
        now = self.clock()
        entry = self.entries.get(owner)
        if entry is None:
            if len(self.entries) >= MAX_CLIENTS:
                self.entries = {
                    key: value for key, value in self.entries.items()
                    if value.valid_until > now
                }
                if len(self.entries) >= MAX_CLIENTS:
                    raise Denied("busy", "控制会话暂满")
            entry = self.entries[owner] = Entry(0, now + ENTRY_NS)
        if seq <= entry.seq:
            raise Denied("stale_sequence", "已丢弃旧请求")
        entry.seq = seq
        entry.valid_until = now + ENTRY_NS
        return entry, now

    @staticmethod
    def _grant(entry, now):
        entry.token = secrets.token_urlsafe(24)
        entry.deadline = now + PERMIT_NS
        return entry.token

    def arm(self, owner, seq, armed_at, generation):
        with self.lock:
            entry, now = self._entry(owner, seq)
            if entry.closed or entry.armed_at:
                raise Denied("closed_session", "请用新输入开启新会话")
            entry.armed_at = armed_at
            entry.arbiter_generation = generation
            return self._grant(entry, now)

    def consume(self, owner, seq, token):
        with self.lock:
            entry, now = self._entry(owner, seq)
            if (entry.closed or not entry.token or now >= entry.deadline
                    or not secrets.compare_digest(entry.token, token)):
                entry.closed = True
                entry.token = ""
                raise Denied("expired_permit", "输入已过期，请重新操作")
            entry.token = ""
            return entry.armed_at, entry.deadline, entry.arbiter_generation

    @contextmanager
    def dispatch(self, owner, seq, deadline):
        # Invitation consumption and release are serialized with the actual pipe write.
        with self.lock:
            entry = self.entries.get(owner)
            if entry is None or entry.closed or entry.seq != seq or self.clock() >= deadline:
                raise Denied("expired_permit", "输入已过期，请重新操作")
            yield

    def renew(self, owner, seq, prior_deadline):
        with self.lock:
            entry = self.entries[owner]
            now = self.clock()
            if entry.closed or entry.seq != seq or now >= prior_deadline:
                return None
            return self._grant(entry, now)

    def release(self, owner, seq):
        with self.lock:
            entry, _ = self._entry(owner, seq)
            entry.closed = True
            entry.token = ""


def read_sequence(payload):
    seq = payload.get("seq")
    if type(seq) is not int or not 1 <= seq <= 2**53:
        raise Denied("invalid_sequence", "序号无效", 400)
    return seq


def frame_wire(data):
    if not isinstance(data, dict) or set(data) != {"axes", "buttons"}:
        raise Denied("invalid_frame", "输入格式无效", 400)
    axes, buttons = data["axes"], data["buttons"]
    if not isinstance(axes, dict) or set(axes) != set(AXES):
        raise Denied("invalid_frame", "摇杆格式无效", 400)
    for axis, value in axes.items():
        minimum = 0 if axis in ("lt", "rt") else -1
        if (type(value) not in (int, float) or not math.isfinite(value)
                or not minimum <= value <= 1):
            raise Denied("invalid_frame", "摇杆值无效", 400)
    if axes["dx"] != 0 or axes["dy"] != 0 or buttons != []:
        raise Denied("invalid_frame", "方向键及动作需使用独立入口", 400)
    return {"axes": axes, "buttons": []}


class PostureProbe:
    """A read-only robot.policies cache scoped to the native connection epoch."""

    def __init__(self, path, clock=time.monotonic_ns, reader=None):
        if reader is None:
            from remote_input import Robot
            reader = Robot(path, timeout=.10)
        self.reader = reader
        self.clock = clock
        self.lock = threading.Lock()
        self.sitting = None
        self.epoch = None
        self.expires = 0

    def read(self, epoch):
        with self.lock:
            now = self.clock()
            if epoch == self.epoch and now < self.expires:
                return self.sitting, self.expires
            if epoch != self.epoch:
                self.reader.close()
            self.epoch = epoch
            try:
                report = self.reader.request("robot.policies")
                value = report.get("sitting") if isinstance(report, dict) else None
            except (OSError, ValueError, TimeoutError):
                self.reader.close()
                value = None
            self.sitting = value if type(value) is bool else None
            self.expires = now + (240_000_000 if self.sitting is not None else 80_000_000)
            return self.sitting, self.expires


def _flags(store, snapshot, sitting):
    bus = snapshot.get("bus") or {}
    native = bus.get("native") or {}
    return {
        "fresh": snapshot.get("service_sample_fresh") is True,
        "service_ready": snapshot.get("service_compatible") is True,
        "motion": bus.get("mode") == "motion" and bus.get("phase") == "control",
        "homed": bus.get("homed") if type(bus.get("homed")) is bool else None,
        "policy_enabled": bus.get("policy_enabled") if type(bus.get("policy_enabled")) is bool else None,
        "torque_confirmed": native.get("torque_state_confirmed"),
        "torque_off_pending": bus.get("torque_off_pending"),
        "imu_ready": native.get("imu_ready"),
        "sitting": sitting if type(sitting) is bool else None,
        "connected": getattr(store, "ready", False),
    }


def command_ready(operation, flags):
    if not flags["connected"]:
        return False
    if operation == "relax":
        return True
    if not all(flags[key] is True for key in ("fresh", "service_ready", "motion", "imu_ready")):
        return False
    if flags["torque_off_pending"] is not False:
        return False
    if operation == "prepare_home":
        return flags["policy_enabled"] is False and flags["sitting"] is False
    if flags["homed"] is not True or flags["torque_confirmed"] is not True:
        return False
    if operation == "stand":
        return flags["sitting"] is False
    if operation == "frame":
        return flags["policy_enabled"] is True and flags["sitting"] is False
    return flags["policy_enabled"] is True and flags["sitting"] is not None


def add_status(row, snapshot, sample_at, captured_ns, *, sitting=None):
    bus = snapshot.get("bus") or {}
    native = bus.get("native") or {}
    fresh = row["online"] is True and snapshot.get("service_sample_fresh") is True
    imu = snapshot.get("imu") or {}
    joints = []
    for joint in snapshot.get("servos") or []:
        if type(joint.get("id")) is not int or not isinstance(joint.get("name"), str):
            continue
        angle = joint.get("angle_deg")
        joints.append({
            "id": joint["id"], "name": joint["name"],
            "angle_deg": angle if fresh and joint.get("status") == "live" and finite(angle) else None,
        })
    torque = native.get("torque_state_confirmed")
    row["sharkduck"] = {
        "fresh": fresh,
        "sample_tick_ms": round(sample_at * 1000) if sample_at is not None else None,
        "status_tick_ms": captured_ns // 1_000_000,
        "homed": bus.get("homed") if fresh else None,
        "policy_enabled": bus.get("policy_enabled") if fresh else None,
        "torque_off_pending": bus.get("torque_off_pending") if fresh else None,
        "torque_state": ("on" if torque is True else "off" if torque is False else None)
                        if fresh else None,
        "sitting": sitting if fresh else None,
        "roll_deg": imu.get("roll_deg") if fresh and imu.get("status") == "live"
                    and finite(imu.get("roll_deg")) else None,
        "pitch_deg": imu.get("pitch_deg") if fresh and imu.get("status") == "live"
                     and finite(imu.get("pitch_deg")) else None,
        "joints": joints,
    }
    return row


def finite(value):
    return type(value) in (int, float) and math.isfinite(value)


class Extension:
    def __init__(self, robot, maintenance, clock=time.monotonic_ns):
        self.robot = robot
        self.maintenance = maintenance
        self.clock = clock
        self.leases = LeaseBook(clock)

    @staticmethod
    def _public(owner, result):
        return {
            "accepted": result.get("accepted") is True,
            "available": result.get("available") is not False,
            "real_connected": result.get("real_connected") is True,
            "owns_input": result.get("owner") == owner and result.get("input_active") is True,
            "input_active": result.get("owner") == owner and result.get("input_active") is True,
            "input_mode": result.get("input_mode"),
            **({"reason": result["reason"]} if result.get("reason") else {}),
            **({"hold_ms": result["play_dead_hold_ms"]}
               if type(result.get("play_dead_hold_ms")) is int else {}),
        }

    def _interlock(self, generation):
        ctrl = self.robot.controller
        store = self.robot.store
        manual = getattr(store, "robotd_manual_stop", None)
        paused = getattr(store, "connection_paused", None)
        if ((manual is not None and manual.is_set()) or (paused is not None and paused.is_set())
                or self.maintenance(store) or ctrl.ai_input_owner is not None
                or generation != ctrl.ai_input_generation):
            raise Denied("interlock", "当前有更高优先级的设备操作")

    def arm(self, owner, seq):
        ctrl = self.robot.controller
        generation = ctrl.ai_input_generation
        self._interlock(generation)
        if not ctrl.input_lock.acquire(blocking=False):
            raise Denied("busy", "控制输入正在使用")
        try:
            self._interlock(generation)
            with ctrl.transport.write_lock:
                ctrl.transport._open_input()
                channel = ctrl.transport.input_channel
                if channel is None:
                    raise Denied("unavailable", "设备手柄接口不可用", 503)
                # Timestamp before probing. A hotplug event during or after
                # probe cannot accidentally place an old gesture into the new epoch.
                issued = self.clock()
                state = channel.request({"action": "sharkduck_probe", "owner": owner})
                if state.get("accepted") is not True:
                    return self._public(owner, state)
                self._interlock(generation)
                return {**self._public(owner, state),
                        "permit": self.leases.arm(owner, seq, issued, generation)}
        finally:
            ctrl.input_lock.release()

    def action(self, owner, seq, payload):
        operation = payload.get("operation")
        token = payload.get("permit")
        if not isinstance(operation, str) or operation not in OPERATIONS:
            raise Denied("unsupported", "设备不支持此操作", 400)
        if not isinstance(token, str) or not re.fullmatch(r"[A-Za-z0-9_-]{32}", token):
            raise Denied("invalid_permit", "操作许可无效", 400)
        armed_at, deadline, generation = self.leases.consume(owner, seq, token)
        message = {"action": "sharkduck_action", "owner": owner, "operation": operation,
                   "armed_at": armed_at, "deadline": deadline}
        if operation == "frame":
            message["frame"] = frame_wire(payload.get("frame"))
            mode = payload.get("mode", "drive")
            if mode not in ("drive", "head"):
                raise Denied("invalid_mode", "遥控模式无效", 400)
            message["mode"] = mode
        elif operation == "skill":
            skill = payload.get("skill")
            if not isinstance(skill, str) or not re.fullmatch(r"[a-z][a-z0-9_]{1,63}", skill):
                raise Denied("invalid_skill", "动作名称无效", 400)
            # The shared helper queries robot.skills and refuses unknown
            # names against the current device catalog before invoking robot.do.
            message["skill"] = skill
        return self._submit(owner, seq, operation, message, deadline, generation)

    def _submit(self, owner, seq, operation, message, deadline, generation):
        robot = self.robot
        ctrl = robot.controller
        self._interlock(generation)
        if self.clock() >= deadline:
            raise Denied("expired_permit", "输入已过期，请重新操作")
        if not ctrl.input_lock.acquire(blocking=False):
            raise Denied("busy", "控制输入正在使用")
        try:
            self._interlock(generation)
            # A faster snapshot cadence while touching the remote still uses one native stream.
            robot.store.demand(fast=True, wait=0)
            sampled_at = self.clock()
            native_epoch = robot.store.robotd_epoch
            snapshot = robot.store.peek()
            sitting, posture_end = (None, deadline)
            if operation != "relax":
                sitting, posture_end = robot.sharkduck_posture.read(native_epoch)
            if (robot.store.robotd_epoch != native_epoch
                    or not command_ready(operation, _flags(robot.store, snapshot, sitting))):
                raise Denied("not_ready", "当前机器状态未满足此操作")
            if operation != "relax":
                age_ms = snapshot.get("service_sample_age_ms")
                if not finite(age_ms) or not 0 <= age_ms < 500:
                    raise Denied("not_ready", "反馈样本年龄未知或已过期")
                message["deadline"] = min(
                    deadline, posture_end, sampled_at + int((500 - age_ms) * 1_000_000),
                )
            settings = (snapshot.get("system") or {}).get("pad_settings") or {}
            message["settings"] = settings if isinstance(settings, dict) else {}
            with ctrl.transport.write_lock:
                self._interlock(generation)
                if self.clock() >= message["deadline"] or robot.store.robotd_epoch != native_epoch:
                    raise Denied("expired_permit", "输入已过期，请重新操作")
                channel = ctrl.transport.input_channel
                if channel is None:
                    raise Denied("closed_session", "手柄会话已结束，请重新操作")
                try:
                    result = channel.request(
                        message, dispatch=self.leases.dispatch(owner, seq, message["deadline"]),
                    )
                except (TimeoutError, OSError):
                    return {"accepted": False, "outcome": "unknown", "code": "ack_missing"}
            public = self._public(owner, result)
            if result.get("outcome") == "unknown" or result.get("available") is False:
                public["accepted"] = False
                public["outcome"] = "unknown"
            if operation == "frame" and public["accepted"] and public["owns_input"]:
                permit = self.leases.renew(owner, seq, deadline)
                if permit is not None:
                    public["permit"] = permit
            return public
        finally:
            ctrl.input_lock.release()

    def release(self, owner, seq):
        self.leases.release(owner, seq)
        ctrl = self.robot.controller
        with ctrl.input_lock:
            with ctrl.transport.write_lock:
                channel = ctrl.transport.input_channel
                if channel is None:
                    return {"accepted": False, "outcome": "unknown", "code": "ack_missing"}
                if ctrl.ai_input_owner is not None:
                    return {"accepted": True, "owns_input": False}
                try:
                    return self._public(owner, channel.request({"action": "close", "owner": owner}))
                except (TimeoutError, OSError):
                    return {"accepted": False, "outcome": "unknown", "code": "ack_missing"}

    def selftest(self):
        ctrl = self.robot.controller
        with ctrl.input_lock, ctrl.transport.write_lock:
            ctrl.transport._open_input()
            channel = ctrl.transport.input_channel
            if channel is None:
                return {"accepted": False}
            reply = channel.request({"action": "sharkduck_probe", "owner": "0" * 40, "selftest": True})
            return {"accepted": reply.get("accepted") is True,
                    "helper_version": reply.get("helper_version")}

    def route(self, handler, identity, path, post):
        if path == "/api/mobile/sharkduck/capabilities" and not post:
            return handler.reply(CAPABILITIES)
        if path == "/api/mobile/sharkduck/selftest" and post and handler.client_address[0] == "127.0.0.1":
            return handler.reply(self.selftest())
        operations = {"arm": self.arm, "release": self.release, "action": self.action}
        name = path.rsplit("/", 1)[-1]
        if not post or name not in operations:
            return handler.reply({"accepted": False, "code": "not_found"}, 404)
        try:
            body = handler.read_json()
            allowed = {"client", "seq"}
            if name == "action":
                allowed |= {"operation", "permit", "frame", "mode", "skill"}
            if set(body) - allowed:
                raise Denied("invalid_request", "请求存在未定义字段", 400)
            owner = handler.owner(identity, body)
            seq = read_sequence(body)
            if name == "arm" and seq != 1:
                raise Denied("invalid_sequence", "许可会话必须从序号一开始", 400)
            result = operations[name](owner, seq, body) if name == "action" else operations[name](owner, seq)
        except Denied as error:
            return handler.reply({"accepted": False, "code": error.code, "reason": str(error)}, error.status)
        except (TimeoutError, OSError):
            return handler.reply({"accepted": False, "outcome": "unknown", "code": "unavailable"}, 503)
        if result.get("outcome") == "unknown":
            return handler.reply(result, 202)
        return handler.reply(result, 200 if result.get("accepted") else 409)
