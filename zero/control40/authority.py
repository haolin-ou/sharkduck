"""API 40 input ownership. Linux and HTTP are adapters of this same gate."""

from dataclasses import dataclass
import re
import threading
import time

from zero.sharkduck_extension import Denied, LeaseBook, frame_wire

COMMANDS = {
    "prepare_home": ("robot.init", {}),
    "stand": ("robot.enable", {"on": True, "toggle": False}),
    "relax": ("robot.relax", {}),
}
OPERATIONS = frozenset(("frame", "skill", *COMMANDS))
LEASE_NS = 400_000_000
NATIVE_SAMPLE_NS = 350_000_000
TOKEN = re.compile(r"[A-Za-z0-9_-]{32}")
SKILL = re.compile(r"[a-z][a-z0-9_]{1,63}")
PHYSICAL_WRITES = frozenset((
    "robot.move", "robot.head", "robot.pose", "robot.mouth", "robot.sound",
    "robot.init", "robot.enable", "robot.relax", "robot.do", "robot.stop",
    "robot.shutdown", "robot.rebootMotors", "robot.setMode",
))


class SubmittedUnknown(Exception):
    """The native IPC write began, but its result is unavailable."""

class PhysicalPeerExpired(Denied):
    """The stock padd connection belongs to a retired input epoch."""

    def __init__(self):
        super().__init__("expired_physical_peer", "Reconnect the physical input lane", 409)



@dataclass(frozen=True)
class Readback:
    sample_at: int
    valid_until: int
    motion: bool
    fresh: bool
    imu_ready: bool | None
    homed: bool | None
    sitting: bool | None
    policy_enabled: bool | None
    torque_on: bool | None
    skills: frozenset[str]


@dataclass
class ActiveInput:
    owner: str
    mode: str
    expires: int
    head: bool = False
    calling: bool = False
    holding: bool = False
    rt_pressed: bool = False


@dataclass
class PhysicalMotion:
    generation: int
    head: bool = False
    mouth: bool = False
    holding: bool = False
    pose: bool = False

    def record(self, method, params):
        self.head |= method == "robot.head"
        self.mouth |= method == "robot.mouth"
        self.holding |= method == "robot.sound" and params.get("tag") == "wheee"
        self.pose |= method == "robot.pose"

    def neutral(self):
        commands = neutral_commands(head=self.head, calling=False)
        if self.pose:
            commands.append(("robot.pose", {"active": False}))
        if self.mouth:
            commands.append(("robot.mouth", {"open": 0}))
        if self.holding:
            commands.append(("robot.sound", {"tag": "wheee", "hold": False}))
        return commands


def _reply(accepted, *, physical, owner=False, permit=None, mode=None, unknown=False):
    return {
        "accepted": accepted,
        "available": physical is not None,
        "real_connected": physical is True,
        "owns_input": owner,
        "input_active": owner,
        **({"permit": permit} if permit is not None else {}),
        **({"input_mode": mode} if mode is not None else {}),
        **({"outcome": "unknown"} if unknown else {}),
    }


def _stick(value):
    return value if abs(value) >= .1 else 0


def _drive_commands(axes, mode, was_head, was_holding, was_mouth_active):
    lx, ly = _stick(axes["lx"]), -_stick(axes["ly"])
    rx, ry = _stick(axes["rx"]), -_stick(axes["ry"])
    velocity = dict(vx=ly * .3, vy=-lx * .3, vyaw=-rx * 1.5)
    head = dict(neck_pitch=ry, head_pitch=-ly, head_yaw=-lx, head_roll=rx)
    holding = axes["lt"] >= .3
    mouth = max(axes["lt"], axes["rt"])
    commands = [("robot.move", velocity if mode == "drive" else dict.fromkeys(velocity, 0))]
    if mode == "head" or was_head:
        commands.append(("robot.head", head if mode == "head" else dict.fromkeys(head, 0)))
    if mouth > 0 or was_mouth_active:
        commands.append(("robot.mouth", {"open": mouth}))
    if holding or was_holding:
        commands.append(("robot.sound", {"tag": "wheee", "hold": holding}))
    return commands


def neutral_commands(*, head, calling):
    commands = [("robot.move", {"vx": 0, "vy": 0, "vyaw": 0})]
    if head:
        commands.append(("robot.head", {
            "neck_pitch": 0, "head_pitch": 0, "head_yaw": 0, "head_roll": 0,
        }))
    if calling:
        commands += [("robot.mouth", {"open": 0}),
                     ("robot.sound", {"tag": "wheee", "hold": False})]
    return commands


class Authority:
    """All native writes, including trusted padd writes, cross this mutex."""

    def __init__(self, native, readback, topology, pad, marker, clock=time.monotonic_ns,
                 remote_enabled=lambda: True, faulted=lambda: False):
        self.native = native
        self.readback = readback
        self.topology = topology
        self.pad = pad
        self.marker = marker
        self.clock = clock
        self.remote_enabled = remote_enabled
        self.faulted = faulted
        self.leases = LeaseBook(clock)
        self.lock = threading.RLock()
        self.active = None
        self.epoch = 0
        self.physical = None
        self.physical_motion = None
        self.pad_presence = None
        self.pad_epoch = None
        self.physical_generation = 0
        self.pending_relax_after = None
        self.available = False
        self.closed = False

    def _verify(self):
        """Freeze closed whenever Linux isolation, input visibility or neutral cleanup fails."""
        try:
            isolated = self.topology() is True
            observation = self.pad() if isolated else None
            enabled = self.remote_enabled() is True and not self.faulted()
        except (OSError, ValueError):
            isolated, observation, enabled = False, None, False
        if isinstance(observation, tuple):
            valid = (len(observation) == 2 and type(observation[1]) is int and
                     observation[1] >= 0)
            present, pad_epoch = observation if valid else (None, None)
        else:
            present, pad_epoch = observation, None
        hotplug = pad_epoch is not None and self.pad_epoch is not None and pad_epoch != self.pad_epoch
        if hotplug and pad_epoch < self.pad_epoch:
            present = None
        elif pad_epoch is not None:
            self.pad_epoch = pad_epoch
        physical = present if type(present) is bool else None
        changed = hotplug or physical is not self.pad_presence
        self.pad_presence = physical
        if changed:
            self.physical_generation += 1
        physical_cleared = True
        if (self.physical_motion is not None and
                (changed or self.physical_motion.generation != self.physical_generation)):
            physical_cleared = self._neutralize_physical()
        available = isolated and enabled and physical is not None and physical_cleared
        if changed or physical is not self.physical or available != self.available:
            self.epoch += 1
            self.physical, self.available = physical, available
        if self.active and (changed or not available or physical or self.clock() >= self.active.expires):
            available = self._neutralize() and available
        if self.pending_relax_after is not None:
            sample = self.readback()
            if (sample is not None and sample.fresh and self.clock() < sample.valid_until
                    and sample.sample_at > self.pending_relax_after and sample.torque_on is False):
                self.pending_relax_after = None
        return available

    def _neutralize(self):
        # Keep a durable obligation if neutral submission fails. No later owner
        # may run before the outstanding neutral commands reach the local daemon.
        active = self.active
        if active is None:
            return True
        self.epoch += 1
        active.expires = 0
        try:
            self.native.neutralize(
                neutral_commands(head=active.head, calling=active.calling),
                check=self.require_isolation,
            )
            self.marker.clear()
        except (OSError, Denied, SubmittedUnknown):
            return False
        self.active = None
        return True

    def _neutralize_physical(self):
        if self.physical_motion is None:
            return True
        self.epoch += 1
        try:
            self.native.neutralize(
                self.physical_motion.neutral(), check=self.require_isolation,
            )
        except (OSError, Denied, SubmittedUnknown):
            return False
        self.physical_motion = None
        return True

    def require_isolation(self):
        if self.topology() is not True or self.faulted():
            raise Denied("isolated_path_unavailable", "Control isolation is not verified", 503)

    def state(self):
        with self.lock:
            available = self._verify()
            return available, self.physical, self.active is not None, self.pending_relax_after is not None

    def tick(self):
        with self.lock:
            self._verify()

    def shutdown(self):
        with self.lock:
            self.closed = True
            app_confirmed = self._neutralize()
            physical_confirmed = self._neutralize_physical()
            return app_confirmed and physical_confirmed

    def _eligible(self, owner, generation=None):
        if (self.closed or not self._verify() or self.physical is not False or
                (self.active is not None and self.active.owner != owner) or
                (generation is not None and generation != self.epoch)):
            raise Denied("owner", "A higher-priority input or an uncertain control path is active")

    def arm(self, owner, seq):
        with self.lock:
            self._eligible(owner)
            start = self.clock()
            token = self.leases.arm(owner, seq, start, self.epoch)
            return _reply(True, physical=False, permit=token)

    def _ready(self, operation):
        sample = self.readback()
        if operation == "relax":
            return sample
        if (sample is None or not sample.motion or not sample.fresh or
                sample.imu_ready is not True or self.clock() >= sample.valid_until):
            raise Denied("not_ready", "The current device feedback is unavailable")
        pending = self.pending_relax_after
        if pending is not None:
            if sample.sample_at <= pending or sample.torque_on is not False:
                raise Denied("not_ready", "Torque release remains unconfirmed")
            self.pending_relax_after = None
        if operation == "prepare_home":
            ready = sample.sitting is False and sample.policy_enabled is False
        elif operation == "stand":
            ready = sample.homed is True and sample.torque_on is True and sample.sitting is False
        else:
            ready = (sample.homed is True and sample.torque_on is True and
                     sample.policy_enabled is True and
                     (sample.sitting is False if operation == "frame" else sample.sitting is not None))
        if not ready:
            raise Denied("not_ready", "Robot posture does not allow this action")
        return sample

    def action(self, owner, seq, body):
        operation, token = body.get("operation"), body.get("permit")
        if not isinstance(operation, str) or operation not in OPERATIONS:
            raise Denied("invalid_operation", "Unsupported operation", 400)
        if not isinstance(token, str) or not TOKEN.fullmatch(token):
            raise Denied("invalid_permit", "Invalid permit", 400)
        with self.lock:
            self._eligible(owner)
            _, deadline, generation = self.leases.consume(owner, seq, token)
            self._eligible(owner, generation)
            sample = self._ready(operation)
            if operation != "relax":
                deadline = min(deadline, sample.valid_until)

            def check():
                self._eligible(owner, generation)
                if self.clock() >= deadline:
                    raise Denied("expired_permit", "Input expired")
                if operation != "relax":
                    current = self._ready(operation)
                    if operation == "skill" and body.get("skill") not in current.skills:
                        raise Denied("invalid_skill", "The device action is no longer available")

            previous_relax = self.pending_relax_after
            try:
                with self.leases.dispatch(owner, seq, deadline):
                    if operation == "frame":
                        return self._frame(owner, deadline, body, check)
                    if self.active is not None:
                        raise Denied("owner", "Release continuous input before an action")
                    if operation == "skill":
                        skill = body.get("skill")
                        if not isinstance(skill, str) or not SKILL.fullmatch(skill) or skill not in sample.skills:
                            raise Denied("invalid_skill", "Unknown device action", 400)
                        method, params = "robot.do", {"skill": skill}
                    else:
                        method, params = COMMANDS[operation]
                    # Block subsequent app motion while an explicit release is in flight,
                    # including if its transport receipt becomes unknown.
                    if operation == "relax":
                        self.pending_relax_after = self.clock()
                    result = self.native.request(method, params, check=check)
                accepted = result.get("accepted")
                if type(accepted) is not bool:
                    raise SubmittedUnknown()
                if operation == "relax" and accepted is False:
                    self.pending_relax_after = previous_relax
                return _reply(accepted, physical=self.physical)
            except (OSError, Denied):
                if operation == "relax":
                    self.pending_relax_after = previous_relax
                raise
            except SubmittedUnknown:
                if self.active and self.active.owner == owner:
                    self._neutralize()
                return _reply(False, physical=self.physical, unknown=True)

    def _frame(self, owner, deadline, body, check):
        mode = body.get("mode")
        if mode not in ("drive", "head"):
            raise Denied("invalid_mode", "Unsupported input mode", 400)
        axes = frame_wire(body.get("frame"))["axes"]
        previous = self.active
        head = mode == "head" or bool(previous and previous.head)
        holding = axes["lt"] >= .3
        rt_pressed = axes["rt"] >= .3
        mouth_active = max(axes["lt"], axes["rt"]) > 0
        calling = mouth_active or bool(previous and previous.calling)
        chirp = rt_pressed and not (previous and previous.rt_pressed)
        self.marker.set(head=head, calling=calling)

        def begin_write():
            check()
            self.active = ActiveInput(owner, mode, self.clock() + LEASE_NS,
                                      head, calling, holding, rt_pressed)

        try:
            self.native.notify(
                _drive_commands(axes, mode, bool(previous and previous.mode == "head"),
                                bool(previous and previous.holding),
                                bool(previous and previous.calling)),
                check=begin_write,
            )
            if chirp:
                result = self.native.request("robot.sound", {"tag": "chirp"}, check=check)
                accepted = result.get("accepted")
                if type(accepted) is not bool:
                    raise SubmittedUnknown()
                if not accepted:
                    cleared = self._neutralize()
                    return _reply(False, physical=self.physical, unknown=not cleared)
        except (OSError, Denied):
            if self.active is not None:
                self._neutralize()
            else:
                self.marker.clear()
            raise
        # Renewal is outside the LeaseBook dispatch lock.
        return _reply(True, physical=False, owner=True, mode=mode)

    def dispatch(self, owner, seq, body):
        with self.lock:
            result = self.action(owner, seq, body)
            if body.get("operation") != "frame" or result["accepted"] is not True:
                return result
            entry = self.leases.entries[owner]
            token = self.leases.renew(owner, seq, entry.deadline)
            if token is None:
                self._neutralize()
                return _reply(False, physical=self.physical, unknown=True)
            return {**result, "permit": token}

    def release(self, owner, seq):
        with self.lock:
            self.leases.release(owner, seq)
            confirmed = (not self.faulted() and
                         (self.active is None or self.active.owner != owner or self._neutralize()))
            return _reply(confirmed, physical=self.physical, unknown=not confirmed)

    def forward_physical(self, method, params, *, expect_reply, verified_peer, peer_generation):
        if method not in PHYSICAL_WRITES:
            raise Denied("unsupported", "Unsupported physical input operation", 400)

        def check():
            self._verify()
            if self.pad_presence is not True or peer_generation != self.physical_generation:
                raise PhysicalPeerExpired()
            if (self.physical_motion is not None and
                    self.physical_motion.generation != self.physical_generation):
                raise Denied("neutral_unconfirmed", "Previous physical input is still clearing", 503)
            self.require_isolation()
            if self.closed or verified_peer() is not True:
                raise Denied("lost_physical_peer", "The physical input identity changed", 503)

        with self.lock:
            check()
            if self.active and not self._neutralize():
                raise Denied("neutral_unconfirmed", "Previous input is still clearing", 503)
            previous_relax = self.pending_relax_after

            def before_write():
                check()
                if (method in ("robot.move", "robot.head", "robot.pose", "robot.mouth") or
                        (method == "robot.sound" and params.get("tag") == "wheee")):
                    if self.physical_motion is None:
                        self.physical_motion = PhysicalMotion(peer_generation)
                    self.physical_motion.record(method, params)
                if method == "robot.relax":
                    self.pending_relax_after = self.clock()

            try:
                if expect_reply:
                    result = self.native.request(method, params, check=before_write)
                    if method == "robot.relax" and result.get("accepted") is False:
                        self.pending_relax_after = previous_relax
                    return result
                self.native.notify([(method, params)], check=before_write)
                return None
            except (OSError, Denied):
                self.pending_relax_after = previous_relax
                raise
