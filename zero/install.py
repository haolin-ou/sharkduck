#!/usr/bin/env python3
"""Stage, install, or roll back the SharkDuck extension for the original V340 Zero console."""

import argparse
from contextlib import contextmanager
import hashlib
import http.cookiejar
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request


PIN = "a8973f2f19857a2f39c3f60c15f157d33d333c06"
SOURCE_HASHES = {
    "zero_web.py": "fe76199c3b85c935e3005b786a1855fcdb99b7214a7336c61569fa4eb7581e78",
    "zero_robot.py": "eb7d6b2c0f6706d846101128255f2b662ec132ed5711a91809543e0c18d52901",
    "remote_input.py": "e078a7c9c9eb67aea2f891e27b17f7fd11d253e5a667c739c53273a6e770435a",
    "input_channel.py": "731774810e123324ca721b993fa2cdf41d3b9a24c4f768a612731d82a9ef2413",
}
EXTENSIONS = ("sharkduck_extension.py", "sharkduck_timed_input.py")
ROOT = Path("/opt/microduck-mobile")
CURRENT = ROOT / "current"
BACKUP = ROOT / "sharkduck-original"
SERVICE = "microduck-mobile.service"
STATE = Path("/var/lib/microduck-mobile")


def splice(text, old, new):
    if text.count(old) != 1:
        raise RuntimeError("Unexpected V340 integration anchor")
    return text.replace(old, new, 1)


def adapt_web(text):
    original = "def make_server("
    begin = text.index(original)
    declaration = text.index("\n", begin)
    text = text[:declaration + 1] + (
        "    from sharkduck_extension import Extension\n"
        "    from workspace_policy import maintenance_active\n"
        "    sharkduck = Extension(robot, maintenance_active)\n"
    ) + text[declaration + 1:]
    text = splice(
        text,
        "                    return self.stream(robot.status_stream())",
        "                    return self.stream(robot.status_stream(_sharkduck=self.headers.get('X-SharkDuck-Client') == '1'))",
    )
    return splice(
        text,
        "            if post:\n                data = self.read_json()",
        "            if path.startswith('/api/mobile/sharkduck/'):\n"
        "                return sharkduck.route(self, identity, path, post)\n"
        "            if post:\n                data = self.read_json()",
    )


def adapt_robot(text):
    text = splice(
        text, "        self.shutdown_at = 0.0",
        "        self.shutdown_at = 0.0\n"
        "        from sharkduck_extension import PostureProbe\n"
        "        self.sharkduck_posture = PostureProbe(self.path)",
    )
    text = splice(text, "    def status(self, *, _cached=False):",
                  "    def status(self, *, _cached=False):\n"
                  "        from sharkduck_extension import add_status")
    text = splice(
        text,
        "        snap = Store.snapshot(self.store, record=False)\n        bus, system",
        "        with self.store.lock:\n"
        "            snap = Store.snapshot(self.store, record=False)\n"
        "            sharkduck_sample_at = self.store.bus_sample_at\n"
        "            sharkduck_epoch = self.store.robotd_epoch\n"
        "        bus, system",
    )
    text = splice(text, "        return {'online':online,", "        response = {'online':online,")
    text = splice(
        text,
        "\n    def status_stream(self):",
        "\n        sharkduck_sitting = None\n"
        "        if sample_fresh:\n"
        "            sharkduck_sitting, posture_deadline = self.sharkduck_posture.read(sharkduck_epoch)\n"
        "            if self.store.robotd_epoch != sharkduck_epoch or time.monotonic_ns() >= posture_deadline:\n"
        "                sharkduck_sitting = None\n"
        "        return add_status(response, snap, sharkduck_sample_at, time.monotonic_ns(), sitting=sharkduck_sitting)\n\n"
        "    def status_stream(self, *, _sharkduck=False):",
    )
    text = splice(
        text,
        "            while not store.closed:\n                with store.cv:",
        "            while not store.closed:\n"
        "                if _sharkduck: store.demand(fast=True, wait=0)\n"
        "                with store.cv:",
    )
    return splice(
        text,
        "store.frame_at >= frame_at + .8, timeout=1.2)",
        "store.frame_at >= frame_at + (.18 if _sharkduck else .8), "
        "timeout=.35 if _sharkduck else 1.2)",
    )


def adapt_input(text):
    text = splice(
        text, "        self.event_epoch = 0",
        "        self.event_epoch = 0\n"
        "        self.sharkduck_after_ns = time.monotonic_ns()",
    )
    text = splice(
        text, "                control.event_epoch += 1",
        "                control.event_epoch += 1\n"
        "                control.sharkduck_after_ns = time.monotonic_ns()",
    )
    text = splice(
        text, "        self.ident += 1\n        self.peer.sendall(",
        "        if guard := getattr(self, 'sharkduck_guard', None): guard()\n"
        "        self.ident += 1\n        self.peer.sendall(",
    )
    text = splice(
        text, "        self.connect()\n        self.peer.sendall(b''.join(",
        "        self.connect()\n"
        "        if guard := getattr(self, 'sharkduck_guard', None): guard()\n"
        "        self.peer.sendall(b''.join(",
    )
    return splice(
        text,
        "                try:\n                    result = control.command(row.get('command'))\n"
        "                except ActionRefused as exc:",
        "                try:\n"
        "                    command = row.get('command')\n"
        "                    if isinstance(command, dict) and command.get('action') in ('sharkduck_probe', 'sharkduck_action'):\n"
        "                        from sharkduck_timed_input import guarded_command\n"
        "                        result = guarded_command(control, command, control.command, ActionRefused)\n"
        "                    else:\n"
        "                        result = control.command(command)\n"
        "                except ActionRefused as exc:",
    )


def adapt_channel(text):
    text = splice(text, "import json\n", "import json\nfrom contextlib import nullcontext\n")
    text = splice(
        text,
        "    def request(self,command):",
        "    def request(self,command,dispatch=None):",
    )
    begin = "                self.proc.stdin.write("
    end = "                self.proc.stdin.flush()"
    first = text.index(begin)
    last = text.index(end, first) + len(end)
    block = text[first:last]
    return text[:first] + "                with dispatch if dispatch is not None else nullcontext():\n" + (
        "\n".join("    " + line for line in block.split("\n"))
    ) + text[last:]


def source_inputs(source):
    patches = {
        "zero_web.py": adapt_web,
        "zero_robot.py": adapt_robot,
        "remote_input.py": adapt_input,
        "input_channel.py": adapt_channel,
    }
    output = {}
    for name, digest in SOURCE_HASHES.items():
        original = (source / name).read_bytes().replace(b"\r\n", b"\n")
        if hashlib.sha256(original).hexdigest() != digest:
            raise RuntimeError(f"{name}: this is not the pinned V340 release")
        output[name] = patches[name](original.decode("utf-8"))
    here = Path(__file__).resolve().parent
    for name in EXTENSIONS:
        output[name] = (here / name).read_text(encoding="utf-8")
    for name, text in output.items():
        compile(text, name, "exec")
    return output


def stage(source, destination):
    source = source.resolve(strict=True)
    destination = destination.resolve()
    if destination == source or source in destination.parents or destination.exists():
        raise RuntimeError("Choose a fresh staging directory outside the source")
    files = source_inputs(source)
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent, prefix=".sharkduck-stage-") as pending:
        overlay = Path(pending) / "overlay"
        shutil.copytree(source, overlay, symlinks=True, ignore=shutil.ignore_patterns("__pycache__"))
        for name, text in files.items():
            target = overlay / name
            if target.is_symlink():
                raise RuntimeError(f"Refusing symlinked Python entry {name}")
            target.write_bytes(text.encode("utf-8"))
        metadata = {
            "version": 1,
            "upstream_commit": PIN,
            "original": source.name,
            "files": {name: hashlib.sha256(text.encode("utf-8")).hexdigest()
                      for name, text in files.items()},
        }
        (overlay / "SHARKDUCK-INTEGRATION.json").write_text(
            json.dumps(metadata, indent=2) + "\n", encoding="utf-8",
        )
        os.replace(overlay, destination)


def switch(link, target):
    # On the real device both names are under the verified root and the target is relative.
    with tempfile.TemporaryDirectory(dir=ROOT, prefix=".sharkduck-link-") as pending:
        temp = Path(pending) / "next"
        temp.symlink_to(target)
        os.replace(temp, link)


def device_ready():
    if os.name != "posix" or not hasattr(os, "geteuid") or os.geteuid() != 0:
        raise RuntimeError("Run this operation on the Zero as root")
    if not CURRENT.is_symlink() or CURRENT.resolve().parent != ROOT.resolve():
        raise RuntimeError("The V340 current release link was not recognized")
    working = subprocess.check_output(
        ["systemctl", "show", "--property=WorkingDirectory", "--value", SERVICE], text=True,
    ).strip()
    entry = subprocess.check_output(
        ["systemctl", "show", "--property=ExecStart", "--value", SERVICE], text=True,
    ).strip()
    if working != str(CURRENT) or str(CURRENT / "zero_web.py") not in entry:
        raise RuntimeError("The standard V340 systemd unit was not recognized")


@contextmanager
def deployment_lock():
    import fcntl
    with (STATE / "install.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def verify_endpoint(extended):
    session = urllib.request.build_opener(
        urllib.request.ProxyHandler({}),
        urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()),
    )
    origin = "http://127.0.0.1:8091/api/mobile/"
    for _ in range(12):
        try:
            with session.open(origin + "health", timeout=1) as response:
                health = json.load(response)
            if health.get("version") != "1.0.340" or health.get("ready") is not True:
                raise RuntimeError("Unexpected Zero mobile health")
            with session.open(origin + "hello", timeout=1):
                pass
            try:
                with session.open(origin + "sharkduck/capabilities", timeout=1) as response:
                    actual = json.load(response)
            except urllib.error.HTTPError as error:
                if not extended and error.code == 404:
                    return
                raise
            if extended and actual.get("version") == 1 and actual.get("timed_input") is True:
                probe = urllib.request.Request(
                    origin + "sharkduck/selftest", data=b"{}", method="POST",
                    headers={"Content-Type": "application/json"},
                )
                with session.open(probe, timeout=2) as response:
                    handshake = json.load(response)
                if handshake.get("accepted") is True and handshake.get("helper_version") == 1:
                    return
        except (OSError, ValueError):
            pass
        time.sleep(.4)
    raise RuntimeError("Zero mobile service did not pass its loopback health check")


def restart():
    subprocess.run(["systemctl", "restart", SERVICE], check=True)


def install_on_zero():
    device_ready()
    original = CURRENT.resolve(strict=True)
    if BACKUP.exists() or BACKUP.is_symlink():
        raise RuntimeError("An installation rollback link already exists")
    files = source_inputs(original)
    fingerprint = hashlib.sha256("".join(files.values()).encode("utf-8")).hexdigest()[:16]
    target = ROOT / ("sharkduck-v1-" + fingerprint)
    if not target.exists():
        stage(original, target)
    else:
        for name, text in files.items():
            if (target / name).read_bytes() != text.encode("utf-8"):
                raise RuntimeError("The existing overlay failed its integrity check")
    switch(BACKUP, original.name)
    try:
        switch(CURRENT, target.name)
        restart()
        verify_endpoint(True)
    except Exception:
        switch(CURRENT, original.name)
        restart()
        BACKUP.unlink()
        raise
    print("SharkDuck v1 status and capability endpoints verified on this Zero")


def rollback_on_zero():
    device_ready()
    if not BACKUP.is_symlink() or BACKUP.resolve().parent != ROOT.resolve():
        raise RuntimeError("No valid SharkDuck rollback link")
    active = CURRENT.resolve(strict=True)
    original = BACKUP.resolve(strict=True)
    source_inputs(original)
    if not active.name.startswith("sharkduck-v1-") or not (active / "SHARKDUCK-INTEGRATION.json").is_file():
        raise RuntimeError("The active release is no longer the SharkDuck overlay")
    try:
        switch(CURRENT, original.name)
        restart()
        verify_endpoint(False)
    except Exception:
        switch(CURRENT, active.name)
        restart()
        raise
    BACKUP.unlink()
    print("Original V340 mobile release restored")


def main():
    args = argparse.ArgumentParser(description=__doc__)
    group = args.add_mutually_exclusive_group(required=True)
    group.add_argument("--check", type=Path, metavar="V340_CONSOLE")
    group.add_argument("--stage", type=Path, nargs=2, metavar=("V340_CONSOLE", "DESTINATION"))
    group.add_argument("--install", action="store_true")
    group.add_argument("--rollback", action="store_true")
    selected = args.parse_args()
    try:
        if selected.check:
            inputs = source_inputs(selected.check)
            print(json.dumps({"pinned_source": PIN, "compiled_files": list(inputs)}))
        elif selected.stage:
            stage(*selected.stage)
        else:
            device_ready()
            with deployment_lock():
                if selected.install:
                    install_on_zero()
                else:
                    rollback_on_zero()
    except (OSError, RuntimeError, subprocess.CalledProcessError) as error:
        print(f"SharkDuck installer: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
