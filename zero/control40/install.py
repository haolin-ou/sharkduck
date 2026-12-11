"""Prepare, activate or roll back the control.40 broker without replacing firmware."""

from argparse import ArgumentParser
from contextlib import contextmanager
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import sys
import time
from urllib.request import ProxyHandler, build_opener

from zero.control40.authority import SubmittedUnknown
from zero.control40.native import BUILD, LaneRecord, NativeRpc, PadWatch, pad_present
from zero.control40.server import ACTIVATION, ACTIVATION_CONTENT, LANE, MARKER, PRIVATE_SOCKET, PUBLIC_SOCKET, _lan
from zero.sharkduck_extension import Denied

HERE = Path(__file__).resolve().parent
SERVICE = "sharkduck-control40.service"
SOCKET = "sharkduck-control40.socket"
ROBOT = "robotd.service"
PAD = "padd.service"
LEGACY = ("btd.service", "mediad.service", "mircoduck-udp.service", "duckpilot-gateway.service")
ROOT = Path("/opt/sharkduck-control40")
JOURNAL = Path("/var/lib/sharkduck-control40/installed.json")
SYSTEMD = Path("/etc/systemd/system")
CONFIG = Path("/etc/sharkduck-control40/config.json")
SYSUSERS = Path("/etc/sysusers.d/sharkduck-control40.conf")
TMPFILES = Path("/etc/tmpfiles.d/sharkduck-control40.conf")
RECORD = Path(MARKER)
WRITER = Path(LANE)
PRIVATE_DIR = Path(PRIVATE_SOCKET).parent
SAFE_ARG = re.compile(r"[A-Za-z0-9_=/.,:+-]+")
SOCKET_PROCESS = re.compile(r",pid=(\d+),fd=\d+\)")
SAFE_PROCESS_NAME = re.compile(r"[A-Za-z0-9_.-]{1,32}")


SOCKET_UNIT = """[Unit]
Description=SharkDuck API 40 mediated local robot socket
After=robotd.service
Requires=robotd.service

[Socket]
ListenStream=/run/robotd.sock
SocketUser=root
SocketGroup=robot
SocketMode=0660
RemoveOnStop=yes

[Install]
WantedBy=sockets.target
"""

SERVICE_UNIT = """[Unit]
Description=SharkDuck API 40 input authority and dashboard interface
After=robotd.service sharkduck-control40.socket
Requires=robotd.service sharkduck-control40.socket

[Service]
Type=simple
User=sharkduck40
Group=sharkduck40
SupplementaryGroups=robot
WorkingDirectory=/opt/sharkduck-control40
Environment=PYTHONDONTWRITEBYTECODE=1
ExecStartPre=/usr/bin/python3 -m zero.control40.server --recover
ExecStart=/usr/bin/python3 -m zero.control40.server
ExecStopPost=/usr/bin/python3 -m zero.control40.server --recover
Restart=on-failure
RestartSec=1s
NoNewPrivileges=yes
PrivateTmp=yes
PrivateDevices=yes
ProtectSystem=strict
ProtectHome=yes
CapabilityBoundingSet=
RestrictAddressFamilies=AF_UNIX AF_INET AF_NETLINK
RuntimeDirectory=sharkduck40-control
RuntimeDirectoryMode=0700
RuntimeDirectoryPreserve=yes

[Install]
WantedBy=multi-user.target
"""

LEGACY_DROP_IN = """[Unit]
Wants=sharkduck-control40.socket
After=sharkduck-control40.socket

[Service]
InaccessiblePaths=/run/sharkduck40-private
"""


def command(*parts, check=True):
    return subprocess.run(parts, check=check, timeout=45, text=True, capture_output=True)


def property_of(unit, field):
    return command("systemctl", "show", unit, "--property", field, "--value").stdout.strip()


def active(unit):
    return command("systemctl", "is-active", "--quiet", unit, check=False).returncode == 0


def present(unit):
    return property_of(unit, "LoadState") == "loaded"


def process(unit):
    pid = int(property_of(unit, "MainPID"))
    if pid <= 1:
        raise ValueError("The expected system service has no running process")
    return Path(f"/proc/{pid}")


def process_args(unit):
    path = process(unit) / "cmdline"
    args = path.read_bytes().rstrip(b"\0").decode("utf-8").split("\0")
    if not args or any(not SAFE_ARG.fullmatch(value) for value in args):
        raise ValueError("The service arguments require a manual deployment review")
    return args


def effective_socket(args, option):
    if args.count(option) > 1:
        raise ValueError("The service has an ambiguous socket option")
    equals = [arg[len(option) + 1:] for arg in args if arg.startswith(option + "=")]
    if len(equals) > 1 or (equals and option in args):
        raise ValueError("The service has an ambiguous socket option")
    if equals:
        return equals[0]
    if option in args:
        index = args.index(option) + 1
        if index >= len(args):
            raise ValueError("The service arguments are incomplete")
        return args[index]
    return PUBLIC_SOCKET


def private_robot_args(original):
    if effective_socket(original, "--socket") != PUBLIC_SOCKET:
        raise ValueError("The existing robotd socket is not the recognized public path")
    args = list(original)
    if "--socket" in args:
        args[args.index("--socket") + 1] = PRIVATE_SOCKET
    elif any(arg.startswith("--socket=") for arg in args):
        index = next(i for i, arg in enumerate(args) if arg.startswith("--socket="))
        args[index] = "--socket=" + PRIVATE_SOCKET
    else:
        args.extend(("--socket", PRIVATE_SOCKET))
    return args


def pad_identity():
    proc = process(PAD)
    owner = proc.stat().st_uid
    paths = [line.split(":", 2)[-1] for line in (proc / "cgroup").read_text().splitlines()]
    groups = set(path for path in paths if path.endswith("/padd.service"))
    if len(groups) != 1:
        raise ValueError("The active physical gamepad service has no supported cgroup")
    return owner, groups.pop()


def require_stationary(rpc):
    rpc.verify()
    result = rpc.request("robot.busStatus")
    native = result.get("native")
    if (not isinstance(native, dict) or native.get("torque_state_confirmed") is not False or
            result.get("fresh_sample") is not True or type(native.get("sample_age_ms")) is not int or
            not 0 <= native["sample_age_ms"] < 350):
        raise ValueError("Service reconfiguration requires fresh, confirmed torque-off readback")


@dataclass(frozen=True)
class Profile:
    bind: str
    clients: tuple
    original: list
    managed: tuple
    previously_active: tuple
    pad_uid: int
    pad_cgroup: str

    def files(self):
        sources = {"zero/sharkduck_extension.py": HERE.parent / "sharkduck_extension.py"}
        sources.update({f"zero/control40/{name}": HERE / name for name in (
            "authority.py", "native.py", "broker.py", "server.py",
        )})
        data = {ROOT / file: path.read_bytes() for file, path in sources.items()}
        data |= {
            SYSTEMD / SOCKET: SOCKET_UNIT.encode(),
            SYSTEMD / SERVICE: SERVICE_UNIT.encode(),
            SYSUSERS: b"u sharkduck40 - \"SharkDuck API 40 bridge\"\n",
            TMPFILES: b"d /run/sharkduck40-private 0750 root sharkduck40 -\n",
            ACTIVATION: ACTIVATION_CONTENT,
            CONFIG: json.dumps({
                "bind": self.bind, "control_clients": self.clients,
                "pad_uid": self.pad_uid, "pad_cgroup": self.pad_cgroup,
            }, indent=2).encode(),
            drop_in(ROBOT): ("[Service]\nExecStart=\nExecStart=" +
                             " ".join(private_robot_args(self.original)) + "\n").encode(),
        }
        data.update({drop_in(unit): LEGACY_DROP_IN.encode() for unit in self.managed})
        return data


def drop_in(unit):
    return SYSTEMD / f"{unit}.d" / "90-sharkduck-control40.conf"


def connected_socket_clients(output, path):
    """Return client inode / owners, including clients with missing attribution."""
    path = str(path)
    endpoints = {}
    targets = {}
    for line in output.splitlines():
        endpoint, _, processes = line.partition(" users:")
        fields = endpoint.split()
        if not fields:
            continue
        if (len(fields) < 5 or fields[0] not in ("u_str", "u_dgr", "u_seq") or
                not fields[-3].isdigit() or not fields[-1].isdigit()):
            raise ValueError("Cannot identify established local robotd socket endpoints")
        local, kernel_id, remote, remote_id = fields[-4:]
        inode, peer_inode = int(kernel_id), int(remote_id)
        if not inode or not peer_inode:
            if path in (local, remote):
                raise ValueError("An established robotd socket endpoint has no valid inode")
            continue
        owners = endpoints.setdefault((inode, peer_inode), set())
        owners.update(int(pid) for pid in SOCKET_PROCESS.findall(processes))
        if local == path and remote == path:
            raise ValueError("Cannot distinguish an established robotd socket from its peer")
        if remote == path:
            client, server = inode, peer_inode
        elif local == path:
            client, server = peer_inode, inode
        else:
            continue
        if targets.setdefault(client, server) != server:
            raise ValueError("An established robotd socket reports inconsistent peers")
    return {
        inode: tuple(sorted(endpoints.get((inode, peer), ()))) if (peer, inode) in endpoints else ()
        for inode, peer in targets.items()
    }


def _client_group(pid):
    try:
        lines = (Path("/proc") / str(pid) / "cgroup").read_text().splitlines()
    except OSError:
        return ()
    return tuple(fields[-1] for line in lines if len(fields := line.split(":", 2)) == 3)


def _client_label(pid):
    try:
        name = (Path("/proc") / str(pid) / "comm").read_text().strip()
    except OSError:
        name = ""
    if not SAFE_PROCESS_NAME.fullmatch(name):
        name = "unidentified process"
    return f"{name} (PID {pid})"


def check_existing_clients(path, managed):
    """Find unmanaged local IPC users before altering any service."""
    sockets = command("ss", "-H", "-x", "-n", "-p", "state", "established").stdout
    clients = connected_socket_clients(sockets, path)
    if not clients:
        return {}
    groups = {}
    for unit in managed:
        group = property_of(unit, "ControlGroup")
        if group.startswith("/") and group != "/":
            groups[unit] = group.rstrip("/")
    counts = {}
    blocked = set()
    for inode, owners in clients.items():
        if not owners:
            blocked.add(f"unidentified socket inode {inode}")
            continue
        units = set()
        for pid in owners:
            memberships = _client_group(pid)
            matching = {unit for unit, group in groups.items()
                        if any(path == group or path.startswith(group + "/")
                               for path in memberships)}
            if len(matching) != 1:
                blocked.add(_client_label(pid))
            units.update(matching)
        for unit in units:
            counts[unit] = counts.get(unit, 0) + 1
    if blocked:
        raise ValueError("Unmanaged robotd IPC clients: " + ", ".join(sorted(blocked)))
    return counts


def preflight(bind, clients):
    if sys.platform != "linux" or os.geteuid() != 0:
        raise ValueError("Preflight requires the Linux owner account on the selected Zero")
    if JOURNAL.exists():
        raise ValueError("An existing SharkDuck control profile must be rolled back first")
    if property_of(ROBOT, "User") not in ("", "root") or property_of(ROBOT, "Group") != "robot":
        raise ValueError("The robotd service identity differs from the supported profile")
    original = process_args(ROBOT)
    private_robot_args(original)
    if effective_socket(process_args(PAD), "--socket") != PUBLIC_SOCKET:
        raise ValueError("The physical controller does not use the expected local path")
    if property_of(PAD, "Restart") not in ("on-failure", "always"):
        raise ValueError("The physical controller service cannot reconnect after the old input lane closes")
    managed = (PAD,) + tuple(unit for unit in LEGACY if present(unit))
    for unit in ("btd.service", "mediad.service"):
        if unit in managed and active(unit):
            if effective_socket(process_args(unit), "--robot-socket") != PUBLIC_SOCKET:
                raise ValueError(f"{unit} does not use the expected local robot socket")
    pad_uid, pad_group = pad_identity()
    check_existing_clients(PUBLIC_SOCKET, managed)
    require_stationary(NativeRpc(PUBLIC_SOCKET))
    if pad_present() is not False:
        raise ValueError("The physical input topology must be visible and idle before handover")
    profile = Profile(_lan(bind), tuple(sorted({_lan(address) for address in clients})),
                      original, managed, tuple(unit for unit in managed if active(unit)),
                      pad_uid, pad_group)
    if not 1 <= len(profile.clients) <= 8 or profile.bind in profile.clients:
        raise ValueError("At least one exact phone IPv4 is required")
    if ROOT.exists() or PRIVATE_DIR.exists() or any(path.exists() or path.is_symlink()
                                                   for path in profile.files()):
        raise ValueError("An existing file or runtime path would collide with installation")
    return profile


def digest(payload):
    return hashlib.sha256(payload).hexdigest()


@contextmanager
def installation_lock():
    import fcntl
    path = "/run/lock/sharkduck-control40.lock"
    with open(path, "a+b") as lock:
        fcntl.flock(lock.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield


def save_journal(recorded):
    JOURNAL.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(dir=JOURNAL.parent, prefix="install-", delete=False) as output:
            temporary = Path(output.name)
            output.write(json.dumps(recorded, indent=2).encode())
            output.flush()
            os.fsync(output.fileno())
        os.replace(temporary, JOURNAL)
        directory = os.open(JOURNAL.parent, os.O_RDONLY | os.O_DIRECTORY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def transition(recorded, phase):
    recorded["phase"] = phase
    save_journal(recorded)


def write_new(path, contents):
    path.parent.mkdir(mode=0o755, parents=True, exist_ok=True)
    with path.open("xb") as writer:
        writer.write(contents)
    os.chmod(path, 0o644)


def stop_units(units):
    for unit in units:
        if active(unit):
            command("systemctl", "stop", unit)


def healthcheck(bind):
    client = build_opener(ProxyHandler({}))
    deadline = time.monotonic() + 45
    url = f"http://{bind}:8091/api/mobile/health"
    while time.monotonic() < deadline:
        try:
            with client.open(url, timeout=.4) as response:
                result = json.load(response)
                if (result.get("protocol") == "sharkduck-control40-v1" and
                        result.get("version") == BUILD):
                    NativeRpc(PRIVATE_SOCKET).verify()
                    NativeRpc(PUBLIC_SOCKET).verify()
                    return
        except (OSError, ValueError, SubmittedUnknown, Denied):
            time.sleep(.25)
    raise ValueError("The new local service did not pass a read-only health check")


def quiescent_sample(path, managed, watch, epoch):
    if any(active(unit) for unit in managed):
        raise ValueError("A managed input writer is still running")
    deadline = time.monotonic() + 1
    while True:
        sockets = command("ss", "-H", "-x", "-n", "state", "established").stdout
        if not any(str(path) in row.split() for row in sockets.splitlines()):
            break
        if time.monotonic() >= deadline:
            raise ValueError("A process still has the robot input socket open")
        time.sleep(.03)
    require_stationary(NativeRpc(path))
    if watch.state() != (False, epoch):
        raise ValueError("Physical input changed during the service handover")


def idle_epoch(watch):
    present, epoch = watch.state()
    if present is not False:
        raise ValueError("Physical input is unavailable or attached")
    return epoch


def install(profile):
    files = profile.files()
    recorded = {
        "files": {str(path): digest(body) for path, body in files.items()},
        "active": list(profile.previously_active),
        "managed": list(profile.managed),
    }
    transition(recorded, "staged")
    watch = PadWatch()
    try:
        for path, contents in files.items():
            if path != ACTIVATION:
                write_new(path, contents)
        command("systemd-sysusers", str(SYSUSERS))
        command("systemd-tmpfiles", "--create", str(TMPFILES))
        epoch = idle_epoch(watch)
        check_existing_clients(PUBLIC_SOCKET, profile.managed)
        require_stationary(NativeRpc(PUBLIC_SOCKET))
        if process_args(ROBOT) != profile.original:
            raise ValueError("The device configuration changed before handover")
        transition(recorded, "stock-quiescing")
        stop_units(reversed(profile.managed))
        transition(recorded, "handover")
        quiescent_sample(PUBLIC_SOCKET, profile.managed, watch, epoch)
        command("systemctl", "stop", ROBOT)
        command("systemctl", "daemon-reload")
        command("systemctl", "start", ROBOT)
        command("systemctl", "enable", "--now", SOCKET)
        command("systemctl", "enable", "--now", SERVICE)
        healthcheck(profile.bind)
        for unit in profile.previously_active:
            command("systemctl", "start", unit)
        require_stationary(NativeRpc(PRIVATE_SOCKET))
        if watch.state() != (False, epoch):
            raise ValueError("Physical input changed before activation")
        transition(recorded, "active")
        write_new(ACTIVATION, ACTIVATION_CONTENT)
    except BaseException:
        rollback()
        raise
    finally:
        watch.close()


def _remove_files(files):
    for path in files:
        path.unlink(missing_ok=True)
    if PRIVATE_DIR.is_dir():
        PRIVATE_DIR.rmdir()
    for path in (ROOT / "zero/control40", ROOT / "zero", ROOT):
        if path.is_dir():
            path.rmdir()


def _restored_rpc():
    old = NativeRpc(PUBLIC_SOCKET)
    for attempt in range(48):
        try:
            old.verify()
            return old
        except (OSError, ValueError, Denied, SubmittedUnknown):
            if attempt == 47:
                raise
            time.sleep(.25)


def restore_stock(recorded, files):
    _remove_files(files)
    command("systemctl", "daemon-reload")
    if not active(ROBOT):
        command("systemctl", "start", ROBOT)
    elif effective_socket(process_args(ROBOT), "--socket") != PUBLIC_SOCKET:
        raise ValueError("The running service is not the original public robotd")
    old = _restored_rpc()
    if RECORD.exists() or WRITER.exists():
        # This phase is written only after the prior private robotd stopped.
        # If a lane identity survives, require a different daemon as well.
        original = LaneRecord(WRITER).get()
        if original is not None and old.generation() == original:
            raise ValueError("The previous motion lane has not been retired")
        require_stationary(old)
        RECORD.unlink(missing_ok=True)
        WRITER.unlink(missing_ok=True)
    for unit in recorded["active"]:
        if not active(unit):
            command("systemctl", "start", unit)
    JOURNAL.unlink()


def rollback():
    if not JOURNAL.is_file():
        raise ValueError("No SharkDuck control profile journal exists")
    recorded = json.loads(JOURNAL.read_bytes())
    files = {Path(path): checksum for path, checksum in recorded["files"].items()}
    for path, checksum in files.items():
        if path.is_symlink() or (path.exists() and digest(path.read_bytes()) != checksum):
            raise ValueError("An installed file changed; preserve and review it before rollback")
    phase = recorded["phase"]
    if phase == "staged":
        _remove_files(files)
        JOURNAL.unlink()
        return
    if phase in ("stock-quiescing", "restore-stock"):
        restore_stock(recorded, files)
        return
    if phase not in ("handover", "active", "control-quiescing"):
        raise ValueError("Unknown installation journal phase")

    ACTIVATION.unlink(missing_ok=True)
    # A failed stock-stop command can leave the original daemon alive.
    # Restore its original services without restarting this daemon.
    if active(ROBOT) and effective_socket(process_args(ROBOT), "--socket") == PUBLIC_SOCKET:
        transition(recorded, "restore-stock")
        restore_stock(recorded, files)
        return

    managed = recorded.get("managed", recorded["active"])
    if active(ROBOT):
        check_existing_clients(PRIVATE_SOCKET, (SERVICE,))
    watch = PadWatch()
    try:
        epoch = idle_epoch(watch)
        transition(recorded, "control-quiescing")
        stop_units(reversed(managed))
        if active(SERVICE):
            command("systemctl", "stop", SERVICE)
        command("systemctl", "disable", "--now", SERVICE, SOCKET, check=False)
        if active(SERVICE) or active(SOCKET):
            raise ValueError("The control broker did not stop")
        if active(ROBOT):
            quiescent_sample(PRIVATE_SOCKET, managed, watch, epoch)
            command("systemctl", "stop", ROBOT)
            if active(ROBOT):
                raise ValueError("The private robotd service did not stop")
        transition(recorded, "restore-stock")
    finally:
        watch.close()
    restore_stock(recorded, files)


def main():
    parser = ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--check-source", action="store_true")
    mode.add_argument("--preflight", action="store_true")
    mode.add_argument("--apply", action="store_true")
    mode.add_argument("--rollback", action="store_true")
    parser.add_argument("--bind")
    parser.add_argument("--allow-client", action="append", default=[])
    parser.add_argument("--confirm-control-profile", action="store_true",
                        help="Acknowledge robotd restart and that old remote writers become read-only")
    args = parser.parse_args()
    if args.check_source:
        for file in HERE.glob("*.py"):
            compile(file.read_bytes(), str(file), "exec")
        print("control.40 adapter source compiled")
        return
    if args.rollback:
        with installation_lock():
            rollback()
        print("Original service path restored")
        return
    if not args.bind:
        parser.error("--bind is required for preflight and installation")
    if args.preflight:
        profile = preflight(args.bind, args.allow_client)
        print(json.dumps({"firmware": BUILD, "services": profile.managed,
                          "stationary": True, "change": "none"}))
        return
    if not args.confirm_control_profile:
        parser.error("Activation requires explicit acknowledgement of the service handover")
    with installation_lock():
        install(preflight(args.bind, args.allow_client))
    print("Isolated control profile active")


if __name__ == "__main__":
    main()
