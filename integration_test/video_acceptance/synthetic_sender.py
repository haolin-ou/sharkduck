"""Loopback-only V340 control and mediad-compatible synthetic WebRTC sender."""

import argparse
import asyncio
import itertools
import json
import sys
import threading
from datetime import datetime
from http.server import ThreadingHTTPServer
from pathlib import Path

import aioice.ice
from aiortc import RTCConfiguration, RTCPeerConnection, RTCRtpSender, RTCSessionDescription
from aiortc import VideoStreamTrack
from aiortc.sdp import candidate_from_sdp
from av import VideoFrame
from PIL import Image, ImageDraw, ImageFont
from websockets.asyncio.server import serve
from websockets.exceptions import ConnectionClosed

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "fixtures"))
from v340_fixture import Handler, Scenario


WIDTH, HEIGHT = 640, 360
LOOPBACK = "127.0.0.1"
EMULATOR_HOST = "10.0.2.2"
PRODUCER = "synthetic-camera"


def record(event, **data):
    print(json.dumps({"time": datetime.now().astimezone().isoformat(),
                      "event": event, **data}), flush=True)


class ControlHandler(Handler):
    def stream(self):
        with self.scenario.condition:
            number = self.scenario.sessions[self.token()]
        record("control-sse-open", control_session=number)
        try:
            super().stream()
        finally:
            record("control-sse-close", control_session=number)


class TestPattern(VideoStreamTrack):
    def __init__(self, session_id):
        super().__init__()
        self.session_id = session_id
        self.frames = 0
        self.heading = ImageFont.load_default(size=32)
        self.label = ImageFont.load_default(size=21)

    async def recv(self):
        pts, time_base = await self.next_timestamp()
        self.frames += 1
        frame = Image.new("RGB", (WIDTH, HEIGHT), (25, 33, 54))
        draw = ImageDraw.Draw(frame)
        colors = ["#ef3237", "#41ce61", "#3478e5", "#eccc39"]
        for index, (x, y) in enumerate([(14, 14), (526, 14), (14, 266), (526, 266)]):
            draw.rectangle((x, y, x + 98, y + 80), fill=colors[index])
            draw.text((x + 13, y + 22), "ABCD"[index], fill="#101522", font=self.heading)
        draw.text((168, 113), "SYNTHETIC RTC", fill="white", font=self.heading)
        draw.text((168, 158), f"{self.session_id}     frame {self.frames:06}",
                  fill="white", font=self.label)
        travel = 120 + (self.frames * 9) % 360
        draw.rectangle((travel, 212, travel + 65, 245), fill="#ec35df")
        result = VideoFrame.from_image(frame)
        result.pts, result.time_base = pts, time_base
        return result


class CameraFixture:
    def __init__(self, drop_marker):
        self.drop_marker = drop_marker
        self.identifiers = itertools.count(1)

    async def receive(self, websocket):
        number = next(self.identifiers)
        session_id = f"video-{number}"
        peer = None
        track = None
        pending_ice = []

        async def send(message_type, **body):
            await websocket.send(json.dumps({"type": message_type, **body}))

        async def watch_drop():
            while not self.drop_marker.exists():
                await asyncio.sleep(0.15)
            self.drop_marker.unlink()
            record("video-transport-drop", video_session=session_id)
            await websocket.close(code=1012, reason="synthetic camera interrupted")

        def log_peer_state():
            record("rtc-connection-state", video_session=session_id,
                   state=peer.connectionState, ice=peer.iceConnectionState)

        async def report_rtp():
            while True:
                await asyncio.sleep(2)
                stats = await peer.getStats()
                for row in stats.values():
                    if row.type == "outbound-rtp" and row.kind == "video":
                        record("outbound-video-rtp", video_session=session_id, frames=track.frames,
                               packets=row.packetsSent, bytes=row.bytesSent)

        record("websocket-open", video_session=session_id, path=websocket.request.path)
        drop_task = asyncio.create_task(watch_drop())
        stats_task = None
        try:
            await send("welcome", peerId=f"viewer-{number}")
            async for raw in websocket:
                message = json.loads(raw)
                method = message.get("type")
                if method == "list":
                    record("producer-list", video_session=session_id)
                    await send("list", producers=[{"id": PRODUCER, "meta": {"name": PRODUCER}}])
                elif method == "startSession" and message.get("peerId") == PRODUCER and peer is None:
                    peer = RTCPeerConnection(RTCConfiguration(iceServers=[]))
                    peer.on("connectionstatechange", log_peer_state)
                    track = TestPattern(session_id)
                    peer.addTrack(track)
                    codecs = [codec for codec in RTCRtpSender.getCapabilities("video").codecs
                              if codec.mimeType == "video/H264"]
                    peer.getTransceivers()[0].setCodecPreferences(codecs)
                    channel = peer.createDataChannel("control")
                    channel.on("open", lambda: channel.send(json.dumps({
                        "method": "media.video", "params": {
                            "width": WIDTH, "height": HEIGHT, "rotate": 0,
                        },
                    })))
                    await send("sessionStarted", sessionId=session_id, peerId=PRODUCER)
                    await peer.setLocalDescription(await peer.createOffer())
                    sdp = peer.localDescription.sdp.replace(LOOPBACK, EMULATOR_HOST)
                    record("offer", video_session=session_id, codec="H264",
                           candidates=[line for line in sdp.splitlines()
                                       if line.startswith("a=candidate:")])
                    await send("peer", sessionId=session_id, sdp={"type": "offer", "sdp": sdp})
                    stats_task = asyncio.create_task(report_rtp())
                elif method == "endSession" and message.get("sessionId") == session_id:
                    record("client-end-session", video_session=session_id)
                    break
                elif method == "peer" and peer and message.get("sessionId") == session_id:
                    if message.get("sdp", {}).get("type") == "answer":
                        answer = message["sdp"]["sdp"]
                        record("answer", video_session=session_id,
                               candidates=sum(line.startswith("a=candidate:")
                                              for line in answer.splitlines()))
                        await peer.setRemoteDescription(RTCSessionDescription(answer, "answer"))
                        for candidate in pending_ice:
                            await peer.addIceCandidate(candidate)
                        pending_ice.clear()
                    elif "ice" in message:
                        payload = message["ice"]
                        candidate = candidate_from_sdp(payload["candidate"].removeprefix("candidate:"))
                        candidate.sdpMid = payload.get("sdpMid")
                        candidate.sdpMLineIndex = payload["sdpMLineIndex"]
                        record("trickle-ice", video_session=session_id, protocol=candidate.protocol)
                        if peer.remoteDescription is None:
                            pending_ice.append(candidate)
                        else:
                            await peer.addIceCandidate(candidate)
        except ConnectionClosed as closed:
            record("websocket-interrupted", video_session=session_id, close_code=closed.code)
        finally:
            drop_task.cancel()
            if stats_task:
                stats_task.cancel()
            if peer:
                await peer.close()
            record("websocket-close", video_session=session_id, close_code=websocket.close_code)


async def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--drop-marker", type=Path, required=True)
    parser.add_argument("--control-port", type=int, default=49582)
    options = parser.parse_args()

    # aioice normally excludes loopback from gathering. The emulator's special
    # 10.0.2.2 host alias maps this deliberately loopback-only UDP endpoint.
    aioice.ice.get_host_addresses = lambda **_families: [LOOPBACK]
    fixture = CameraFixture(options.drop_marker)
    with ThreadingHTTPServer((LOOPBACK, options.control_port), ControlHandler) as control:
        control.scenario = Scenario()
        control.scenario.extension = True
        threading.Thread(target=control.serve_forever, daemon=True).start()
        async with serve(fixture.receive, LOOPBACK, 8443, max_size=262144):
            record("listening", host=LOOPBACK, control_port=options.control_port, signal_port=8443)
            await asyncio.Future()


if __name__ == "__main__":
    asyncio.run(main())
