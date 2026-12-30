#!/usr/bin/env python3
"""Tells phones on the same network how the duck is standing: joint angles, tilt and heading.

Read only. It asks robotd for nothing but robot.subscribe, and only while a phone is watching.
Whatever a phone sends is thrown away, so nothing here can move the duck.

    ws://<duck>:8092/pose  ->  {"j": [15 joint angles, rad], "g": [gravity x, y, z], "y": heading, rad}

Run "sudo python3 duck_pose.py install" on the duck to set it up, "... uninstall" to take it away.
"""
import asyncio
import base64
import hashlib
import ipaddress
import json
import math
import os
import re
import shutil
import socket
import subprocess
import sys
import time
from pathlib import Path

PORT = 8092
ROBOTD = os.environ.get('DUCK_POSE_ROBOTD', '/run/robotd.sock')
RATE_HZ = 20
JOINTS = 15
MAX_PHONES = 4
MAX_LINE = 1 << 20
MAX_BACKLOG = 32 * 1024  # A phone this far behind has gone away.
HELLO_SECONDS = 5
RETRY_SECONDS = 2
NAME = 'duck-pose'
HOME = Path('/usr/local/lib/duck-pose')
UNIT = Path('/etc/systemd/system/duck-pose.service')
WS_MAGIC = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11'


def number(value, digits=4):
    is_number = type(value) in (int, float) and math.isfinite(value)
    return round(value, digits) if is_number else None


def pose_from(state):
    """The few numbers a phone needs, or None when this is not a usable state."""
    if not isinstance(state, dict):
        return None
    joints = state.get('joints')
    if not isinstance(joints, list) or len(joints) != JOINTS:
        return None
    safety, odom = state.get('safety'), state.get('odom')
    gravity = safety.get('gravity') if isinstance(safety, dict) else None
    if not isinstance(gravity, list) or len(gravity) != 3 or any(number(v) is None for v in gravity):
        gravity = None
    return {'j': [number(v) for v in joints], 'g': gravity and [number(v) for v in gravity],
            'y': number(odom.get('yaw')) if isinstance(odom, dict) else None}


def text_frame(text):
    data = text.encode()
    head = bytes([0x81, len(data)]) if len(data) < 126 else bytes([0x81, 126]) + len(data).to_bytes(2, 'big')
    return head + data


def host_of(value):
    return re.sub(r'^\w+://', '', value).rsplit(':', 1)[0].lower()


def refusal(request, headers, address):
    """Why this visitor is not let in, or None."""
    if not ipaddress.ip_address(address).is_private:
        return '403 Forbidden'
    if request[:2] != ['GET', '/pose'] or headers.get('upgrade', '').lower() != 'websocket' or not headers.get('sec-websocket-key'):
        return '404 Not Found'
    # Pages from elsewhere on the web must not read the duck through someone's browser.
    origin = headers.get('origin')
    if origin and host_of(origin) != host_of(headers.get('host', '')):
        return '403 Forbidden'
    return None


def notice_vanishing(peer):
    """A phone that left the Wi-Fi without a word is dropped after about ten seconds."""
    peer.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
    for name, value in (('TCP_KEEPIDLE', 5), ('TCP_KEEPINTVL', 2), ('TCP_KEEPCNT', 3)):
        if hasattr(socket, name):
            peer.setsockopt(socket.IPPROTO_TCP, getattr(socket, name), value)


class PoseServer:
    def __init__(self, robotd=ROBOTD):
        self.robotd, self.phones, self.reading = robotd, set(), None

    async def read_robot(self):
        while True:
            writer = None
            try:
                reader, writer = await asyncio.open_unix_connection(self.robotd, limit=MAX_LINE)
                request = {'jsonrpc': '2.0', 'id': 1, 'method': 'robot.subscribe', 'params': {'hz': RATE_HZ}}
                writer.write(json.dumps(request).encode() + b'\n')
                await writer.drain()
                while line := await reader.readline():
                    message = json.loads(line)
                    if message.get('id') == 1 and message.get('error'):
                        raise ValueError(f"robotd refused: {message['error']}")
                    if message.get('method') == 'robot.state':
                        pose = pose_from(message.get('params'))
                        if pose:
                            self.send(text_frame(json.dumps(pose, separators=(',', ':'))))
            except (OSError, ValueError, AttributeError) as error:
                print(f'robotd: {error}', file=sys.stderr, flush=True)
            finally:
                if writer:
                    writer.close()
            await asyncio.sleep(RETRY_SECONDS)

    def send(self, frame):
        for phone in list(self.phones):
            if phone.is_closing() or phone.transport.get_write_buffer_size() > MAX_BACKLOG:
                self.phones.discard(phone)
                phone.transport.abort()
            else:
                phone.write(frame)

    async def serve(self, reader, writer):
        try:
            notice_vanishing(writer.get_extra_info('socket'))
            head = await asyncio.wait_for(reader.readuntil(b'\r\n\r\n'), HELLO_SECONDS)
            first, *rest = head.decode('latin-1').split('\r\n')
            headers = {k.strip().lower(): v.strip() for k, _, v in (row.partition(':') for row in rest) if k}
            problem = refusal(first.split(' '), headers, writer.get_extra_info('peername')[0])
            if not problem and len(self.phones) >= MAX_PHONES:
                problem = '503 Service Unavailable'
            if problem:
                writer.write(f'HTTP/1.1 {problem}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n'.encode())
                await writer.drain()
                return
            accept = base64.b64encode(hashlib.sha1((headers['sec-websocket-key'] + WS_MAGIC).encode()).digest()).decode()
            writer.write(('HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n'
                          f'Sec-WebSocket-Accept: {accept}\r\n\r\n').encode())
            await writer.drain()
            self.phones.add(writer)
            if not self.reading:
                self.reading = asyncio.ensure_future(self.read_robot())
            while data := await reader.read(1024):
                if data[0] & 0x0F == 8:  # The phone says goodbye. Everything else is ignored.
                    break
        except (OSError, ValueError, asyncio.IncompleteReadError, asyncio.LimitOverrunError, asyncio.TimeoutError):
            pass  # The phone went away or did not speak properly.
        finally:
            self.phones.discard(writer)
            if not self.phones and self.reading:
                self.reading.cancel()
                self.reading = None
            writer.close()


async def run(port=PORT):
    server = await asyncio.start_server(PoseServer().serve, '0.0.0.0', port, limit=8192)
    async with server:
        await server.serve_forever()


def unit_text(user):
    return f"""[Unit]
Description=Duck pose for phones (read only)
After=network.target

[Service]
User={user}
ExecStart=/usr/bin/python3 -I -B {HOME}/duck_pose.py
Restart=always
RestartSec=5
Nice=10
CPUQuota=25%
MemoryMax=96M
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=full

[Install]
WantedBy=multi-user.target
"""


def try_out(port=PORT, seconds=12):
    """Connects the way a phone does. Returns 'pose', 'silent' (no joint angles yet) or 'down'."""
    result, deadline = 'down', time.monotonic() + seconds
    while time.monotonic() < deadline:
        try:
            with socket.create_connection(('127.0.0.1', port), 2) as peer:
                peer.sendall(b'GET /pose HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n'
                             b'Sec-WebSocket-Key: ZHVjay1wb3NlLWNoZWNrIQ==\r\nSec-WebSocket-Version: 13\r\n\r\n')
                peer.settimeout(5)
                data = b''
                while b'"j"' not in data:
                    part = peer.recv(4096)
                    if not part:
                        break
                    data += part
                    if b' 101 ' in data:
                        result = 'silent'
                if b'"j"' in data:
                    return 'pose'
        except OSError:
            pass
        time.sleep(.5)
    return result


def systemctl(*args, check=True):
    return subprocess.run(['systemctl', *args], check=check)


def install():
    user = os.environ.get('SUDO_USER', '')
    if os.geteuid() != 0 or not re.fullmatch(r'[a-z_][a-z0-9_-]*', user) or user == 'root':
        sys.exit('请用普通用户加 sudo 运行')
    HOME.mkdir(parents=True, exist_ok=True)
    HOME.chmod(0o755)
    shutil.copyfile(__file__, HOME / 'duck_pose.py')
    (HOME / 'duck_pose.py').chmod(0o644)
    UNIT.write_text(unit_text(user))
    UNIT.chmod(0o644)
    systemctl('daemon-reload')
    systemctl('enable', NAME)
    systemctl('restart', NAME)
    result = try_out()
    if result == 'pose':
        print('\n装好了，鸭子的动作已经能发给手机。')
    elif result == 'silent':
        subprocess.run(['journalctl', '--no-pager', '-n', '8', '-u', NAME], check=False)
        print('\n小程序装上了，但还没读到鸭子的动作。把上面的内容发给我。')
    else:
        systemctl('--no-pager', 'status', NAME, check=False)
        sys.exit('\n没启动成功，把上面的内容发给我。')


def uninstall():
    if os.geteuid() != 0:
        sys.exit('请加 sudo 运行')
    systemctl('disable', '--now', NAME, check=False)
    UNIT.unlink(missing_ok=True)
    (HOME / 'duck_pose.py').unlink(missing_ok=True)
    if HOME.is_dir():
        HOME.rmdir()
    systemctl('daemon-reload')
    print('已经从鸭子上删掉。')


if __name__ == '__main__':
    command = sys.argv[1] if len(sys.argv) > 1 else 'run'
    if command == 'install':
        install()
    elif command == 'uninstall':
        uninstall()
    else:
        asyncio.run(run())
