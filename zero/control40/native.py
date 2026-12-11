"""Local, typed API 40 I/O. The network server cannot submit arbitrary RPC."""

from dataclasses import dataclass
import json
import math
import os
from pathlib import Path
import socket
import stat
import struct
import tempfile
import time

from zero.control40.authority import NATIVE_SAMPLE_NS, Readback, SubmittedUnknown
from zero.sharkduck_extension import Denied, finite

BUILD = "1fa8438-feetech-ft6-control.40"
API_VERSION = 40
MAX_LINE = 262144
JOINT_NAMES = (
    "left_hip_yaw", "left_hip_roll", "left_hip_pitch", "left_knee", "left_ankle",
    "neck_pitch", "head_pitch", "head_yaw", "head_roll", "mouth",
    "right_hip_yaw", "right_hip_roll", "right_hip_pitch", "right_knee", "right_ankle",
)


def encode(record):
    return (json.dumps(record, separators=(",", ":"), allow_nan=False) + "\n").encode()


def decode(line):
    if len(line) > MAX_LINE or not line.endswith(b"\n"):
        raise ValueError("Truncated or oversized IPC record")
    result = json.loads(line)
    if not isinstance(result, dict) or result.get("jsonrpc") != "2.0":
        raise ValueError("Invalid IPC message")
    return result


class NativeRpc:
    def __init__(self, path):
        self.path = str(path)

    def connect(self, timeout=.15):
        client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        client.settimeout(timeout)
        try:
            client.connect(self.path)
        except BaseException:
            client.close()
            raise
        return client

    def request(self, method, params=None, *, check=lambda: None):
        data = encode({"jsonrpc": "2.0", "id": 1, "method": method, "params": params or {}})
        with self.connect() as client:
            check()
            try:
                client.sendall(data)
                with client.makefile("rb") as reader:
                    response = decode(reader.readline(MAX_LINE + 1))
            except (OSError, ValueError) as error:
                raise SubmittedUnknown() from error
        if response.get("id") != 1:
            raise SubmittedUnknown()
        if "error" in response:
            raise Denied("native_refusal", "The device rejected the request")
        result = response.get("result")
        if not isinstance(result, dict):
            raise SubmittedUnknown()
        return result

    def generation(self):
        with self.connect() as client:
            pid, _, _ = struct.unpack("3i", client.getsockopt(
                socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize("3i")))
        if pid <= 1:
            raise ValueError("Cannot identify the current robotd process")
        stat_line = (Path("/proc") / str(pid) / "stat").read_text()
        started = int(stat_line[stat_line.rindex(")") + 2:].split()[19])
        if started <= 0:
            raise ValueError("Cannot verify the current robotd generation")
        return pid, started

    def verify(self):
        reply = self.request("hello", {"api_version": API_VERSION})
        if reply.get("api_version") != API_VERSION:
            raise ValueError("The private socket does not speak API 40")
        if self.request("robot.busStatus").get("build") != BUILD:
            raise ValueError("The device control.40 build was not recognized")



class MotionRpc:
    """One ordered Linux IPC writer for both App and physical input.

    An acknowledgement timeout keeps the same lane, so a later neutral request
    has to follow whatever the daemon received. A broken lane stays closed.
    """

    def __init__(self, native, record=None, generation=None):
        self.native = native
        self.record = record
        self.generation = generation
        self.recorded = False
        self.client = None
        self.buffer = bytearray()
        self.serial = 0
        self.failed = False

    def _socket(self):
        if self.failed:
            raise OSError("The ordered device control lane failed")
        if self.client is None:
            self.client = self.native.connect(timeout=.025)
        return self.client

    def _break(self):
        self.failed = True
        if self.client is not None:
            self.client.close()
            self.client = None

    def close(self):
        self._break()

    def _packet(self, method, params, by_id=None):
        return encode({"jsonrpc": "2.0", "method": method, "params": params,
                       **({"id": by_id} if by_id is not None else {})})

    def _write(self, payload, check):
        client = self._socket()
        if self.record is not None and not self.recorded:
            self.record.claim(self.generation)
            self.recorded = True
        check()
        try:
            client.sendall(payload)
        except OSError as error:
            self._break()
            raise SubmittedUnknown() from error

    def notify(self, commands, *, check):
        self._write(b"".join(self._packet(method, params) for method, params in commands), check)

    def _outgoing(self, method, params):
        self.serial += 1
        return self.serial, self._packet(method, params, self.serial)

    def _answer(self, by_id, deadline):
        client = self._socket()
        while time.monotonic() < deadline:
            while b"\n" in self.buffer:
                end = self.buffer.index(b"\n") + 1
                raw = bytes(self.buffer[:end])
                del self.buffer[:end]
                try:
                    reply = decode(raw)
                except ValueError as error:
                    self._break()
                    raise SubmittedUnknown() from error
                if reply.get("id") != by_id:
                    continue
                if "error" in reply:
                    raise Denied("native_refusal", "The device rejected the request")
                result = reply.get("result")
                if not isinstance(result, dict):
                    raise SubmittedUnknown()
                return result
            try:
                data = client.recv(65536)
                if not data or len(self.buffer) + len(data) > MAX_LINE * 2:
                    raise OSError("Ordered lane returned an invalid record")
                self.buffer.extend(data)
            except TimeoutError:
                continue
            except OSError as error:
                self._break()
                raise SubmittedUnknown() from error
        raise SubmittedUnknown()

    def finish(self, check):
        """Close an orderly generation only after an in-order read barrier."""
        if not self.recorded:
            return True
        if self.failed:
            return False
        try:
            result = self.request("robot.health", {}, check=check)
            if type(result.get("healthy")) is not bool:
                return False
            self.record.clear()
            return True
        except (Denied, OSError, SubmittedUnknown):
            return False

    def request(self, method, params, *, check):
        by_id, packet = self._outgoing(method, params)
        self._write(packet, check)
        return self._answer(by_id, time.monotonic() + .12)

    def neutralize(self, commands, *, check):
        outgoing = [(method, *self._outgoing(method, params)) for method, params in commands]
        self._write(b"".join(packet for _, _, packet in outgoing), check)
        deadline = time.monotonic() + .12
        for method, by_id, _ in outgoing:
            result = self._answer(by_id, deadline)
            # A voice configured off cannot have a playing held sound.
            if (result.get("accepted") is not True and
                    not (method == "robot.sound" and result.get("accepted") is False)):
                raise SubmittedUnknown()


def _bool(value):
    return value if type(value) is bool else None


def _dict(value):
    return value if isinstance(value, dict) else {}


def _radians(value):
    return math.degrees(value) if finite(value) else None


@dataclass(frozen=True)
class Snapshot:
    readback: Readback
    bus: dict
    health: dict
    joints: list


class NativeMonitor:
    """Publishes only a new reported servo cycle, with its conservative age."""

    def __init__(self, rpc, clock=time.monotonic_ns):
        self.rpc = rpc
        self.clock = clock
        self.latest = None
        self.last_cycle = None
        self.last_health = {}
        self.health_at = 0
        self.built_in = frozenset()
        self.state = None
        self.state_tick = None

    def capture(self):
        try:
            now = self.clock()
            if now - self.health_at >= 1_400_000_000 or not self.last_health:
                self.last_health = self.rpc.request("robot.health")
                catalog = self.rpc.request("robot.skills").get("built_in")
                self.built_in = (frozenset(name for name in catalog if isinstance(name, str))
                                 if isinstance(catalog, list) else frozenset())
                self.health_at = self.clock()
            start = self.clock()
            policies = self.rpc.request("robot.policies")
            bus = self.rpc.request("robot.busStatus")
            if bus.get("build") != BUILD:
                raise ValueError("Unknown control build")
            cycle = bus.get("cycle")
            if type(cycle) is not int or cycle < 0:
                self.latest = None
                return
            if self.last_cycle is not None and cycle < self.last_cycle:
                # The device has restarted; restart the controller through verified startup.
                raise ValueError("Robot sample counter reset")
            if cycle == self.last_cycle:
                return
            self.last_cycle = cycle
            native = _dict(bus.get("native"))
            age = native.get("sample_age_ms")
            age_ok = finite(age) and 0 <= age < 350
            sample_at = start - int(age * 1_000_000) if age_ok else start
            rows = native.get("joints")
            joints = []
            joint_ages = []
            if isinstance(rows, list) and len(rows) == len(JOINT_NAMES):
                for name, row in zip(JOINT_NAMES, rows):
                    if not isinstance(row, dict) or type(row.get("id")) is not int:
                        joints.clear()
                        break
                    age_joint = row.get("sample_age_ms")
                    live = (row.get("feedback_fresh") is True and finite(age_joint)
                            and 0 <= age_joint < 350)
                    if live:
                        joint_ages.append(age_joint)
                    joints.append({
                        "id": row["id"], "name": name, "live": live,
                        "angle_deg": _radians(row.get("position_rad")) if live else None,
                    })
            if age_ok and joint_ages:
                sample_at = start - int(max(age, *joint_ages) * 1_000_000)
            raw_homed = _bool(bus.get("homed"))
            sitting = (_bool(policies.get("sitting"))
                       if raw_homed is not None and raw_homed is _bool(policies.get("homed"))
                       else None)
            names = policies.get("skills")
            skills = frozenset(name for name in names if isinstance(name, str)) if isinstance(names, list) else frozenset()
            skills |= self.built_in
            dynamic_imu = _bool(native.get("imu_ready"))
            health_imu = _dict(self.last_health.get("imu"))
            if health_imu.get("frozen") is True:
                dynamic_imu = False
            fresh = (age_ok and bus.get("fresh_sample") is True and
                     bus.get("all_joints_fresh") is True and len(joints) == len(JOINT_NAMES) and
                     all(item["live"] and item["angle_deg"] is not None for item in joints) and
                     len({joint["id"] for joint in joints}) == len(JOINT_NAMES))
            sample = Readback(
                sample_at=sample_at,
                valid_until=sample_at + NATIVE_SAMPLE_NS,
                motion=(self.last_health.get("healthy") is True and
                        bus.get("mode") == "motion" and bus.get("phase") == "control"),
                fresh=fresh,
                imu_ready=dynamic_imu,
                homed=raw_homed,
                sitting=sitting,
                policy_enabled=_bool(bus.get("policy_enabled")),
                torque_on=_bool(native.get("torque_state_confirmed")),
                skills=skills,
            )
            self.latest = Snapshot(sample, bus, self.last_health, joints)
        except (OSError, ValueError, Denied, SubmittedUnknown):
            self.latest = None

    def subscribe_pose(self, stopped):
        while not stopped.is_set():
            self.state_tick = None
            try:
                with self.rpc.connect(timeout=.8) as client:
                    client.sendall(encode({"jsonrpc": "2.0", "id": 1,
                                           "method": "robot.subscribe", "params": {"hz": 10}}))
                    with client.makefile("rb") as reader:
                        accept = decode(reader.readline(MAX_LINE + 1))
                        if accept.get("id") != 1 or _dict(accept.get("result")).get("accepted") is not True:
                            raise ValueError("Device pose subscription was refused")
                        while not stopped.is_set():
                            packet = decode(reader.readline(MAX_LINE + 1))
                            if packet.get("id") is not None or packet.get("method") != "robot.state":
                                continue
                            frame = _dict(packet.get("params"))
                            tick = frame.get("t")
                            if (not finite(tick) or tick < 0 or
                                    (self.state_tick is not None and tick <= self.state_tick)):
                                continue
                            self.state_tick = tick
                            self.state = self.clock(), frame
            except (OSError, ValueError):
                self.state = None
                stopped.wait(.3)

    def readback(self):
        latest = self.latest
        return latest.readback if latest is not None else None

    def status(self, *, hostname, available, physical, occupied, pending_relax):
        now = self.clock()
        latest = self.latest
        row = {
            "online": latest is not None and
                      now - latest.readback.sample_at < 2_000_000_000,
            "hostname": hostname,
            "firmware": BUILD,
            "physical_gamepad": physical if available else None,
            "controlled": occupied,
            "sharkduck": {"status_tick_ms": now // 1_000_000, "fresh": False},
        }
        if latest is None:
            return row
        sample, bus, health = latest.readback, latest.bus, latest.health
        age = (now - sample.sample_at) / 1_000_000
        fresh = bool(sample.fresh and now < sample.valid_until)
        row.update({
            "mode": bus.get("mode"),
            "phase": bus.get("phase") if sample.motion else None,
            "cpu_temp_c": health.get("cpu_temp_c"),
            "battery_v": _dict(health.get("battery")).get("volts"),
            "hottest_servo_c": _dict(health.get("motors")).get("max_c"),
            "servo_online": sum(item["live"] for item in latest.joints) if latest.joints else None,
            "servo_total": len(latest.joints) if latest.joints else None,
            "servo_sample_fresh": fresh,
            "servo_sample_age_ms": age if fresh else None,
            "imu_ready": sample.imu_ready if fresh else None,
        })
        joints = [{"id": item["id"], "name": item["name"],
                   "angle_deg": item["angle_deg"] if fresh else None}
                  for item in latest.joints]
        state = self.state
        pose = state[1] if state is not None and now - state[0] < NATIVE_SAMPLE_NS else {}
        quat = _dict(pose.get("imu")).get("quat")
        roll, pitch = orientation(quat) if sample.imu_ready is True else (None, None)
        row["sharkduck"].update({
            "fresh": fresh,
            "fallen": _bool(_dict(pose.get("safety")).get("fallen")),
            "roll_deg": roll,
            "pitch_deg": pitch,
            "sample_tick_ms": sample.sample_at // 1_000_000,
            "homed": sample.homed,
            "policy_enabled": sample.policy_enabled,
            "sitting": sample.sitting,
            "torque_off_pending": pending_relax,
            "torque_state": "on" if sample.torque_on is True else "off" if sample.torque_on is False else None,
            "joints": joints,
        })
        return row


def orientation(value):
    if (not isinstance(value, list) or len(value) != 4 or
            not all(finite(component) and abs(component) <= 1.1 for component in value)):
        return None, None
    length = math.sqrt(sum(component * component for component in value))
    if not .9 <= length <= 1.1:
        return None, None
    w, x, y, z = (component / length for component in value)
    roll = math.atan2(2 * (w * x + y * z), 1 - 2 * (x * x + y * y))
    pitch = math.asin(max(-1, min(1, 2 * (w * y - z * x))))
    return math.degrees(roll), math.degrees(pitch)


class NeutralMarker:
    """Process-death cleanup record. It contains only which owned axes to clear."""

    def __init__(self, path):
        self.path = Path(path)

    def set(self, *, head, calling):
        data = json.dumps({"head": head, "calling": calling},
                          separators=(",", ":")).encode()
        # Replacement is atomic; no persistent-disk I/O is necessary in /run.
        temporary = self.path.with_suffix(".next")
        with temporary.open("wb") as output:
            output.write(data)
        os.replace(temporary, self.path)

    def clear(self):
        self.path.unlink(missing_ok=True)

    def get(self):
        if not self.path.is_file():
            return None
        data = json.loads(self.path.read_bytes())
        if set(data) != {"head", "calling"} or any(type(x) is not bool for x in data.values()):
            raise ValueError("Unreadable neutral cleanup record")
        return data


class LaneRecord:
    """An unclosed writer generation prevents another lane to that robotd."""

    def __init__(self, path):
        self.path = Path(path)

    def get(self):
        try:
            fields = json.loads(self.path.read_bytes())
        except FileNotFoundError:
            return None
        if (not isinstance(fields, list) or len(fields) != 2 or
                any(type(value) is not int or value <= 0 for value in fields)):
            raise ValueError("Unreadable control lane record")
        return tuple(fields)

    def claim(self, generation):
        if (not isinstance(generation, tuple) or len(generation) != 2 or
                any(type(value) is not int or value <= 0 for value in generation)):
            raise ValueError("Missing control lane generation")
        temporary = None
        try:
            with tempfile.NamedTemporaryFile(dir=self.path.parent, mode="w",
                                             encoding="ascii", delete=False) as writer:
                temporary = Path(writer.name)
                json.dump(list(generation), writer)
            os.link(temporary, self.path)
        finally:
            if temporary is not None:
                temporary.unlink(missing_ok=True)

    def clear(self):
        self.path.unlink(missing_ok=True)


class LinuxProfile:
    """Concrete checks for private robotd socket and our activated public endpoint."""

    def __init__(self, public, private, private_group):
        self.public = Path(public)
        self.private = Path(private)
        self.private_group = private_group
        self.public_identity = self._socket_id(self.public)
        self.private_identity = self._socket_id(self.private)
        if not self.valid():
            raise ValueError("The Unix sockets do not form an isolated control profile")

    @staticmethod
    def _socket_id(path):
        value = path.lstat()
        if not stat.S_ISSOCK(value.st_mode):
            raise ValueError("Expected Unix socket")
        return value.st_dev, value.st_ino

    def valid(self):
        try:
            directory = self.private.parent.lstat()
            return (
                self.public != self.private and
                stat.S_ISDIR(directory.st_mode) and directory.st_uid == 0 and
                directory.st_gid == self.private_group and
                stat.S_IMODE(directory.st_mode) == 0o750 and
                self.public_identity == self._socket_id(self.public) and
                self.private_identity == self._socket_id(self.private) and
                self.public_identity != self.private_identity
            )
        except (OSError, ValueError):
            return False


def pad_present(root=Path("/sys/class/input")):
    """An unreadable input topology is not evidence that no pad is attached."""
    if not root.is_dir():
        return None

    def bitmap(path):
        words = path.read_text(encoding="ascii").split()
        return int("".join(word.zfill(16) for word in words), 16) if words else 0

    try:
        for node in root.glob("event*"):
            capabilities = node / "device" / "capabilities"
            key = bitmap(capabilities / "key")
            axes = bitmap(capabilities / "abs")
            if axes & 3 == 3 and key & ((1 << 0x130) | (1 << 0x120)):
                return True
    except (OSError, ValueError):
        return None
    return False


class PadWatch:
    """Subscribe before reading sysfs. Even a connected-then-removed pad
    advances the epoch and invalidates old intent.
    """

    def __init__(self, inspect=pad_present, clock=time.monotonic):
        self.inspect = inspect
        self.clock = clock
        self.channel = None
        self.epoch = 0
        self.current = None
        self.last_scan = None
        self.last_sequence = None
        try:
            channel = socket.socket(socket.AF_NETLINK, socket.SOCK_DGRAM, 15)
            try:
                channel.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 262144)
                channel.bind((0, 1))
                channel.setblocking(False)
            except OSError:
                channel.close()
                raise
            self.channel = channel
        except (AttributeError, OSError):
            # Read-only access remains usable without a reliable kernel feed.
            pass

    def state(self):
        if self.channel is None:
            return None, self.epoch
        changed = False
        try:
            for _ in range(256):
                try:
                    raw, _, flags, sender = self.channel.recvmsg(65536)
                except BlockingIOError:
                    break
                if sender[0] != 0:
                    continue
                if flags & socket.MSG_TRUNC:
                    raise OSError("Truncated kernel input event")
                if not raw.endswith(b"\0"):
                    raise OSError("Malformed kernel device event")
                elements = raw.split(b"\0")
                sequence_fields = [part[7:] for part in elements if part.startswith(b"SEQNUM=")]
                if len(sequence_fields) != 1 or not sequence_fields[0].isdigit():
                    raise OSError("Kernel device event has no verified sequence")
                sequence = int(sequence_fields[0])
                if self.last_sequence is not None and sequence != self.last_sequence + 1:
                    raise OSError("Kernel device event sequence was interrupted")
                self.last_sequence = sequence
                if b"SUBSYSTEM=input" in elements:
                    # Unexpected input events also invalidate a previous epoch.
                    changed = True
            else:
                raise OSError("Too many pending kernel device events")
        except OSError:
            self.close()
            self.epoch += 1
            return None, self.epoch
        now = self.clock()
        if changed:
            self.epoch += 1
        if changed or self.last_scan is None or now - self.last_scan > .2:
            self.current = self.inspect()
            self.last_scan = now
        return self.current, self.epoch

    def close(self):
        if self.channel is not None:
            self.channel.close()
            self.channel = None
