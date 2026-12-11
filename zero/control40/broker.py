"""Preserve stock readers; authorize only padd for the stock mutating lane."""

import os
from pathlib import Path
import select
import socket
import struct
import threading

from zero.control40.authority import PHYSICAL_WRITES, PhysicalPeerExpired, SubmittedUnknown
from zero.control40.native import MAX_LINE, decode, encode
from zero.sharkduck_extension import Denied

READS = frozenset((
    "hello", "robot.health", "robot.mode", "robot.model", "robot.policies",
    "robot.skills", "robot.busStatus", "robot.subscribe", "robot.rawSubscribe",
    "robot.startupStatus", "robot.startupSubscribe", "robot.safeToRestart",
    "robot.modelApi", "robot.remoteSessionActive", "pad.bindings",
))


def inherited_listener(expected_path):
    if os.environ.get("LISTEN_PID") != str(os.getpid()) or os.environ.get("LISTEN_FDS") != "1":
        raise ValueError("The broker requires its systemd-owned listener")
    listener = socket.socket(fileno=3)
    if listener.family != socket.AF_UNIX or listener.getsockname() != str(expected_path):
        raise ValueError("Unexpected public Unix listener")
    return listener


class PadIdentity:
    """Kernel credentials and service cgroup, never the claimed role in a payload."""

    def __init__(self, uid, cgroup):
        if type(uid) is not int or uid < 0 or not cgroup.endswith("/padd.service"):
            raise ValueError("Expected the configured padd system unit")
        self.uid, self.cgroup = uid, cgroup

    def attach(self, peer):
        pid, uid, _ = struct.unpack("3i", peer.getsockopt(
            socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize("3i")))
        if uid != self.uid or pid <= 1:
            return lambda: False
        process = Path("/proc") / str(pid)

        def start_ticks():
            text = (process / "stat").read_text(encoding="utf-8")
            return text[text.rindex(")") + 2:].split()[19]

        try:
            connected_pid_start = start_ticks()
        except (OSError, ValueError, IndexError):
            return lambda: False

        def still_padd():
            try:
                groups = (process / "cgroup").read_text(encoding="utf-8").splitlines()
                return (start_ticks() == connected_pid_start and
                        any(line.split(":", 2)[-1] == self.cgroup for line in groups))
            except (OSError, ValueError, IndexError):
                return False

        return still_padd


class Broker:
    def __init__(self, listener, native, authority, identity):
        self.listener = listener
        self.native = native
        self.authority = authority
        self.identity = identity
        self.capacity = threading.BoundedSemaphore(48)

    def serve(self, stopped):
        self.listener.settimeout(.25)
        while not stopped.is_set():
            try:
                peer, _ = self.listener.accept()
            except TimeoutError:
                continue
            except OSError:
                return
            if not self.capacity.acquire(blocking=False):
                peer.close()
                continue
            generation = self.authority.physical_generation
            threading.Thread(target=self._serve_one, args=(peer, generation), daemon=True).start()

    def _serve_one(self, peer, generation):
        try:
            with peer:
                peer.settimeout(.3)
                with self.native.connect(timeout=.3) as upstream:
                    self.relay(peer, upstream, self.identity.attach(peer), generation)
        except (OSError, ValueError):
            pass
        finally:
            self.capacity.release()

    def relay(self, peer, upstream, padd, generation):
        pending = bytearray()
        raw, seen_any = False, False
        physical_peer = padd() is True
        timeout = .25 if physical_peer else 45
        while True:
            if physical_peer and generation != self.authority.physical_generation:
                return
            ready, _, _ = select.select((upstream, peer), (), (), timeout)
            if not ready:
                if physical_peer:
                    continue
                return
            if upstream in ready:
                data = upstream.recv(65536)
                if not data:
                    return
                peer.sendall(data)
            if peer not in ready:
                continue
            data = peer.recv(65536)
            if not data:
                return
            # The raw subscription's dedicated socket becomes read-only after
            # its one request. Do not forward any later bytes to robotd.
            if raw:
                return
            pending.extend(data)
            if len(pending) > MAX_LINE * 2:
                return
            while b"\n" in pending:
                end = pending.index(b"\n") + 1
                line = bytes(pending[:end])
                del pending[:end]
                record = decode(line)
                method = record.get("method")
                params = record.get("params", {})
                ident = record.get("id")
                if not isinstance(method, str) or not isinstance(params, dict):
                    self.refuse(peer, ident)
                    continue
                if method == "robot.rawSubscribe":
                    if seen_any or pending or ident is None or params:
                        self.refuse(peer, ident)
                        return
                    upstream.sendall(line)
                    raw = True
                elif method in READS:
                    upstream.sendall(line)
                elif method in PHYSICAL_WRITES and physical_peer:
                    try:
                        result = self.authority.forward_physical(
                            method, params, expect_reply=ident is not None,
                            verified_peer=padd, peer_generation=generation,
                        )
                        if ident is not None:
                            peer.sendall(encode({"jsonrpc": "2.0", "id": ident, "result": result}))
                    except PhysicalPeerExpired:
                        # Stock padd reconnects after its old stream closes.
                        return
                    except (Denied, SubmittedUnknown, OSError):
                        self.refuse(peer, ident)
                else:
                    self.refuse(peer, ident)
                seen_any = True
            if len(pending) > MAX_LINE:
                return

    @staticmethod
    def refuse(peer, ident):
        if ident is not None:
            peer.sendall(encode({"jsonrpc": "2.0", "id": ident, "error": {
                "code": -32020, "message": "Control is reserved for the authorized local lane",
            }}))
