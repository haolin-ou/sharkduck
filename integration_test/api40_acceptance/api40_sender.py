"""Loopback-only fixture for the API 40 LAN camera and telemetry protocol."""

import argparse
import asyncio
import itertools
import json
import sys
from pathlib import Path

import aioice.ice
from aiortc import RTCConfiguration, RTCPeerConnection, RTCRtpSender, RTCSessionDescription
from aiortc.sdp import candidate_from_sdp
from websockets.asyncio.server import serve
from websockets.exceptions import ConnectionClosed

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "video_acceptance"))
from synthetic_sender import TestPattern, record

LOOPBACK = "127.0.0.1"
PRODUCER = "fixture-api40"
VIDEO = {"width": 640, "height": 360, "rotate": 0}
READ_ONLY = {"hello", "robot.subscribe", "robot.health", "robot.policies",
             "robot.mode", "media.video", "system.info"}


class Fixture:
    def __init__(self, options):
        self.options = options
        self.numbers = itertools.count(1)

    async def serve_peer(self, ws):
        sid = f"api40-{next(self.numbers)}"
        peer = None
        pending_ice = []
        sent_ids = set()
        tasks = set()
        kind = None
        heartbeat = 100.0
        subscribed = False

        async def send(kind, **payload):
            await ws.send(json.dumps({"type": kind, **payload}))

        def spawn(coro):
            task = asyncio.create_task(coro)
            tasks.add(task)
            return task

        async def offer():
            await asyncio.sleep(self.options.offer_delay)
            await peer.setLocalDescription(await peer.createOffer())
            sdp = peer.localDescription.sdp.replace(LOOPBACK, self.options.advertised_host)
            if self.options.trickle_first:
                candidate_line = next(line for line in sdp.splitlines()
                                      if line.startswith("a=candidate:"))
                ice = {"candidate": candidate_line[2:], "sdpMLineIndex": 0}
                if not self.options.no_trickle_mid:
                    ice["sdpMid"] = "0"
                await send("peer", sessionId=sid, ice=ice)
            await send("peer", sessionId=sid, sdp={"type": "offer", "sdp": sdp})
            record("api40-offer", session=sid)

        def emit(value):
            if dc.readyState == "open":
                dc.send(json.dumps({"jsonrpc": "2.0", **value}))

        async def state_stream(hz):
            nonlocal heartbeat
            case = self.options.first_state
            count = 0
            while dc.readyState == "open":
                # The official console renders these state fields from robot.state.
                # t is supplied by the deterministic simulator clock.
                value = {"t": heartbeat, "policy": "fixture_policy",
                         "loop": {"hz": 50.0, "missed": 0},
                         "safety": {"fallen": False, "limp": False},
                         "joints": [0.0] * 15, "unknown_future": {"extra": True}}
                if count == 0 and case == "malformed":
                    value["safety"] = {}
                elif count == 1 and case == "backward":
                    value["t"] -= 60
                if case != "silent":
                    emit({"method": "robot.state", "params": value})
                    record("api40-state", session=sid, sample=count, t=value["t"])
                count += 1
                heartbeat += 1 / hz
                await asyncio.sleep(1 / hz)

        def receive_rpc(raw):
            nonlocal subscribed
            try:
                assert isinstance(raw, str)
                message = json.loads(raw)
                mid = message["id"]
                method = message["method"]
                params = message["params"]
                assert message["jsonrpc"] == "2.0" and type(mid) is int
                assert isinstance(params, dict) and mid not in sent_ids
            except (AssertionError, KeyError, TypeError, ValueError):
                record("api40-invalid-request", session=sid)
                return
            sent_ids.add(mid)
            # This mock has no write path.
            if method not in READ_ONLY:
                record("api40-unexpected-method", session=sid, method=method)
                emit({"id": mid, "error": {"code": -32601, "message": "Method not found"}})
                return
            record("api40-rpc", session=sid, peer=kind, method=method, params=params)
            if method == "hello" and params != {"api_version": 40}:
                emit({"id": mid, "error": {"code": -32602, "message": "Invalid params"}})
                return
            if method == "hello" and self.options.hello_updater_unavailable:
                emit({"id": mid, "error": {"code": -32603,
                                          "message": "Updater is not answering: fixture"}})
                return
            results = {
                "hello": {"api_version": self.options.hello_version, "daemon_version": "fixture"},
                "robot.health": {"healthy": True, "battery": {"volts": 12.2, "percent": 76}},
                "robot.policies": {"skills": ["fixture_skill"]},
                "robot.mode": {"mode": "walk"},
                "media.video": VIDEO,
                "system.info": {"name": PRODUCER},
            }
            if method == "robot.subscribe":
                hz = params.get("hz")
                if type(hz) not in (int, float) or not 1 <= hz <= 50:
                    emit({"id": mid, "error": {"code": -32602, "message": "Invalid params"}})
                    return
                if not subscribed:
                    subscribed = True
                    spawn(state_stream(hz))
                emit({"id": mid, "result": {"accepted": True}})
                return
            emit({"id": mid, "result": results[method]})

        async def watch_drops():
            while True:
                marker = self.options.markers / f"drop-{kind}"
                if kind and marker.is_file():
                    marker.unlink()
                    record("api40-peer-drop", session=sid, peer=kind)
                    await ws.close(1012, f"fixture {kind} interrupted")
                    return
                await asyncio.sleep(0.1)

        try:
            spawn(watch_drops())
            await send("welcome", peerId=f"fixture-viewer-{sid}")
            async for raw in ws:
                message = json.loads(raw)
                method = message.get("type")
                if method == "list":
                    producers = [] if self.options.producer_version == 0 else [
                        {"id": PRODUCER, "meta": {"api_version": self.options.producer_version,
                                                  "name": PRODUCER}}]
                    await send("list", producers=producers)
                    record("api40-list", session=sid, producers=len(producers))
                elif method == "startSession" and message.get("peerId") == PRODUCER and not peer:
                    peer = RTCPeerConnection(RTCConfiguration(iceServers=[]))
                    peer.addTrack(TestPattern(sid))
                    codecs = [codec for codec in RTCRtpSender.getCapabilities("video").codecs
                            if codec.mimeType in ("video/H264", "video/VP8")]
                    peer.getTransceivers()[0].setCodecPreferences(codecs)
                    dc = peer.createDataChannel("control")
                    dc.on("message", receive_rpc)
                    dc.on("open", lambda: record("api40-channel-open", session=sid, peer=kind))
                    await send("sessionStarted", sessionId=sid, peerId=PRODUCER)
                    spawn(offer())
                elif method == "endSession" and message.get("sessionId") == sid:
                    record("api40-end-session", session=sid, peer=kind)
                    break
                elif method == "peer" and peer and message.get("sessionId") == sid:
                    if message.get("sdp", {}).get("type") == "answer":
                        sdp = message["sdp"]["sdp"]
                        video = sdp.split("m=video", 1)[-1].split("\r\nm=", 1)[0]
                        kind = "telemetry" if "a=inactive" in video else "video"
                        record("api40-answer-received", session=sid, peer=kind,
                               media=[line for line in video.splitlines()
                                      if line.startswith((" ", "a=rtpmap:", "a=fmtp:"))])
                        await peer.setRemoteDescription(RTCSessionDescription(sdp, "answer"))
                        for candidate in pending_ice:
                            await peer.addIceCandidate(candidate)
                        pending_ice.clear()
                        record("api40-answer", session=sid, peer=kind)
                    elif "ice" in message:
                        payload = message["ice"]
                        candidate = candidate_from_sdp(payload["candidate"].removeprefix("candidate:"))
                        candidate.sdpMid = payload.get("sdpMid")
                        candidate.sdpMLineIndex = payload["sdpMLineIndex"]
                        if peer.remoteDescription:
                            await peer.addIceCandidate(candidate)
                        else:
                            pending_ice.append(candidate)
        except ConnectionClosed:
            pass
        finally:
            for task in tasks:
                if not task.done():
                    task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)
            if peer:
                await peer.close()
            record("api40-peer-close", session=sid, peer=kind)


async def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--markers", type=Path, required=True)
    parser.add_argument("--port", type=int, default=8443)
    parser.add_argument("--advertised-host", choices=[LOOPBACK, "10.0.2.2"], default="10.0.2.2")
    parser.add_argument("--producer-version", type=int, default=40)
    parser.add_argument("--hello-version", type=int, default=40)
    parser.add_argument("--hello-updater-unavailable", action="store_true",
                        help="Match stock mediad without optional updaterd.")
    parser.add_argument("--offer-delay", type=float, default=0.15)
    parser.add_argument("--trickle-first", action="store_true")
    parser.add_argument("--no-trickle-mid", action="store_true",
                        help="Match the stock producer's index-only trickle ICE packet.")
    parser.add_argument("--first-state", choices=["valid", "malformed", "backward", "silent"],
                        default="valid")
    options = parser.parse_args()
    if options.hello_updater_unavailable and options.hello_version != 40:
        parser.error("Use either a hello version mismatch or updater failure.")

    # aioice normally excludes loopback from host gathering.
    aioice.ice.get_host_addresses = lambda **_families: [LOOPBACK]
    async with serve(Fixture(options).serve_peer, LOOPBACK, options.port, max_size=262144):
        record("api40-listening", host=LOOPBACK, port=options.port)
        await asyncio.Future()


if __name__ == "__main__":
    asyncio.run(main())
