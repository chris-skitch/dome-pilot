#!/usr/bin/env python3
"""Network-level simulated unit for Dome Pilot.

Implements the behaviour contract in docs/PROTOCOL.md ("The simulated unit must
behave like this") over real sockets:

  * control   WebSocket, text frames, JSON + "\\n"   (default 8887)
  * video     WebSocket, binary JPEG frames           (default 12121)
  * beacon    UDP datagrams sent by the unit          (default 255.255.255.255:8090)
  * admin     plain HTTP on 127.0.0.1 for tests       (default 8899)

Python 3.9, standard library plus the `websockets` package (15.x).
See sim/README.md for the admin API.  The file name is fixed by docs/INTERFACES.md.
"""
import argparse
import asyncio
import json
import os
import signal
import socket
import sys
import time
import urllib.parse
from http import HTTPStatus

from websockets.asyncio.server import serve
from websockets.exceptions import ConnectionClosed

FAULT_NAMES = ["dropControl", "stallVideo", "refuseConnections", "unauthorized",
               "slowReplies", "videoInUse", "openPairWindow", "rateLimitConnections"]

# Durations in seconds, (same as ActionMode.defaultDuration).
ACTION_SECONDS = {2: 4, 3: 3, 4: 3, 5: 4, 6: 2, 9: 30, 10: 23, 12: 11, 13: 1, 14: 1,
                  15: 5, 16: 2, 17: 1, 18: 1, 19: 11, 20: 10}
TRAVELLING_MODES = {2, 3, 4, 5, 9, 10, 12}
TOGGLE_FLAGS = {6: "lightsaber", 16: "arm", 17: "lcd_s", 18: "lcd_l"}  # wire keys of the state object
PROJECTOR_MODES = {19: 1, 20: 2}

# Commands that are answered with a resultCode.
SIMPLE_REPLY_COMMANDS = {"mute", "face_detection", "voice_recognition", "power",
                         "change_name", "connectWifi"}


# --------------------------------------------------------------------------
# Pure-Python baseline JPEG encoder for block-aligned test cards.
#
# Every 8x8 block of the test card is one flat colour, so a block has only a DC
# coefficient and no DCT is needed.  Output is a standard baseline JPEG (4:4:4,
# three components) that any decoder reads.  No imaging library is required.
# --------------------------------------------------------------------------

_DC_BITS = [0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0]
_DC_VALS = list(range(12))
_AC_BITS = [0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]   # two symbols, 2-bit codes
_AC_VALS = [0x00, 0x01]                                        # 0x00 = end of block


def _huff_codes(bits, vals):
    codes, code, k = {}, 0, 0
    for length in range(1, 17):
        for _ in range(bits[length - 1]):
            codes[vals[k]] = (code, length)
            code += 1
            k += 1
        code <<= 1
    return codes


_DC_CODES = _huff_codes(_DC_BITS, _DC_VALS)
_AC_CODES = _huff_codes(_AC_BITS, _AC_VALS)
_QUANT = 8   # DC coefficient of a flat block = 8 * (value - 128); dividing by 8 leaves value - 128


def _segment(marker, payload):
    return bytes([0xFF, marker]) + (len(payload) + 2).to_bytes(2, "big") + payload


def _rgb_to_ycc(rgb):
    r, g, b = rgb

    def clamp(v):
        return max(0, min(255, int(round(v))))
    return (clamp(0.299 * r + 0.587 * g + 0.114 * b),
            clamp(128 - 0.168736 * r - 0.331264 * g + 0.5 * b),
            clamp(128 + 0.5 * r - 0.418688 * g - 0.081312 * b))


def encode_block_jpeg(grid):
    """grid: list of rows, each a list of (r, g, b) tuples, one per 8x8 block."""
    rows, cols = len(grid), len(grid[0])
    out = bytearray(b"\xff\xd8")
    out += _segment(0xE0, b"JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00")
    out += _segment(0xDB, b"\x00" + bytes([_QUANT] * 64))
    out += _segment(0xC0, bytes([8]) + (rows * 8).to_bytes(2, "big") + (cols * 8).to_bytes(2, "big")
                    + bytes([3, 1, 0x11, 0, 2, 0x11, 0, 3, 0x11, 0]))
    out += _segment(0xC4, b"\x00" + bytes(_DC_BITS) + bytes(_DC_VALS))
    out += _segment(0xC4, b"\x10" + bytes(_AC_BITS) + bytes(_AC_VALS))
    out += _segment(0xDA, bytes([3, 1, 0x00, 2, 0x00, 3, 0x00, 0, 63, 0]))

    acc, nbits = 0, 0
    scan = bytearray()

    def put(code, length):
        nonlocal acc, nbits
        acc = (acc << length) | code
        nbits += length
        while nbits >= 8:
            nbits -= 8
            byte = (acc >> nbits) & 0xFF
            scan.append(byte)
            if byte == 0xFF:
                scan.append(0)
        acc &= (1 << nbits) - 1

    prev = [0, 0, 0]
    eob = _AC_CODES[0x00]
    cache = {}
    for row in grid:
        for rgb in row:
            ycc = cache.get(rgb)
            if ycc is None:
                ycc = cache[rgb] = _rgb_to_ycc(rgb)
            for comp in range(3):
                dc = ycc[comp] - 128
                diff = dc - prev[comp]
                prev[comp] = dc
                size = abs(diff).bit_length()
                code, length = _DC_CODES[size]
                put(code, length)
                if size:
                    put(diff if diff >= 0 else diff + (1 << size) - 1, size)
                put(*eob)
    if nbits:
        put((1 << (8 - nbits)) - 1, 8 - nbits)
    out += scan
    out += b"\xff\xd9"
    return bytes(out)


TEST_CARD_W = 24   # blocks, upright orientation (192 x 144 pixels)
TEST_CARD_H = 18
_SKY, _GROUND, _WHITE, _RED, _DARK, _YELLOW = ((58, 110, 165), (76, 140, 74), (255, 255, 255),
                                              (220, 30, 30), (20, 30, 60), (240, 200, 40))


def render_test_card(index, heading):
    """Upright test card as a grid[row][col]: red marker top-left (orientation), horizon with
    heading ticks that pan while the dome turns, and a progress bar that changes every frame."""
    w, h = TEST_CARD_W, TEST_CARD_H
    grid = [[_SKY if r < 9 else _GROUND for _ in range(w)] for r in range(h)]
    for c in range(w):
        grid[9][c] = _WHITE
        if (c + heading) % 4 == 0:
            grid[8][c] = _DARK
    for r in range(2):
        for c in range(2):
            grid[r][c] = _RED
    grid[0][w - 1] = _YELLOW
    for c in range(index % w + 1):
        grid[16][c] = _WHITE
    return grid


def rotate_for_transmission(upright):
    """The unit sends frames rotated so that a client rotating 90 degrees clockwise gets
    the upright picture: transmitted[r][c] = upright[c][W-1-r]."""
    w = len(upright[0])
    h = len(upright)
    return [[upright[c][w - 1 - r] for c in range(h)] for r in range(w)]


def build_frame(index, heading):
    return encode_block_jpeg(rotate_for_transmission(render_test_card(index, heading)))


# --------------------------------------------------------------------------


class Conn:
    def __init__(self, cid, ws, kind):
        self.id = cid
        self.ws = ws
        self.kind = kind
        self.authed = False
        self.uuid = None
        self.remote = ""
        try:
            peer = ws.remote_address
            self.remote = "%s:%s" % (peer[0], peer[1])
        except Exception:
            pass


class Sim:
    def __init__(self, args):
        self.args = args
        self.t0 = time.monotonic()
        self.silence = args.silence_timeout_ms / 1000.0
        self.uc_timeout = args.user_control_timeout_ms / 1000.0
        self.pair_window_len = args.pair_window_ms / 1000.0
        self.gin_interval = args.gin_interval_ms / 1000.0
        self.initial_paired = [u for group in (args.paired or []) for u in group]
        self.advertise_ip = args.advertise_ip or (args.host if args.host not in ("0.0.0.0", "") else _lan_ip())
        self.conns = {}
        self.next_id = 1
        self.log = []
        self.log_base = 0      # entries dropped from the front of self.log
        self.next_n = 1
        self.log_file = open(args.log, "a", buffering=1) if args.log else None
        self.tasks = set()
        self.video_viewer = None
        self.beacon_on = not args.no_beacon
        self.beacon_dest = (args.beacon_addr, args.beacon_port)
        self.beacon_sock = None
        self.stop_event = None
        self.rate_attempts = 0
        self.second_socket_drops_first = not args.no_second_socket_drop
        self.reset_state()

    # ---- unit state ----------------------------------------------------

    def now(self):
        return time.monotonic()

    def reset_state(self):
        a = self.args
        self.paired = {}
        for u in self.initial_paired:
            self.paired[u] = "paired"
        self.direct_mode = a.direct_mode
        self.provision_key = None
        self.powered = True
        self.faults = {"stallVideo": False, "refuseConnections": False, "unauthorized": False,
                       "videoInUse": False, "slowReplies": None, "rateLimitConnections": False}
        self.rate_attempts = 0
        self.second_socket_drops_first = not a.no_second_socket_drop
        self.window_until = 0.0
        self.uc_until = 0.0            # manual control active until this instant
        self.move_until = 0.0
        self.move = {"power": 0, "angle": 0}
        self.dome_until = 0.0
        self.dome_dir = 0
        self.dome_heading = 0
        self.action_until = 0.0
        self.action_mode = None
        self.projector_until = 0.0
        self.t_battery = self.now()
        self.name = a.name
        self.flags = {"arm": False, "lightsaber": False, "lcd_s": False, "lcd_l": False,
                      "mute": False, "face_detection": False, "voice_recognition": False}
        self.mode = 2                  # after power-on the unit sits in mode 2
        self.projector = 0
        self.wifi_ssid = None
        self.last_ts = 0
        self.last_sig = None
        self.last_gin = self.now()

    def tick(self):
        now = self.now()
        if self.action_mode is not None and now >= self.action_until:
            self.action_mode = None
        if self.projector and now >= self.projector_until:
            self.projector = 0

    def control_active(self):
        return self.now() < self.uc_until

    def driving(self):
        """Wheel motion from `move` frames only: power > 0 within the silence timeout. Neither
        user_control false nor a lapse of manual control ends it; a travelling built-in action is
        reported by travelling_in_action(), not here."""
        return self.now() < self.move_until

    def dome_driving(self):
        return self.now() < self.dome_until

    def travelling_in_action(self):
        """A travelling built-in action started by `mode` may still be running: until mode 0 or
        its table duration (patrol: 30 s, times --action-time-scale)."""
        self.tick()
        return self.action_mode is not None

    def pair_window_open(self):
        return self.now() < self.window_until

    def battery(self):
        return max(0, self.args.battery - int((self.now() - self.t_battery) / self.args.battery_drain_s))

    def ssid(self):
        if self.direct_mode:
            return "SimHotspot"
        return self.wifi_ssid or "SimHomeWifi"

    def robot(self, stamp=True):
        self.tick()
        if stamp:
            self.last_ts = max(int(time.time() * 1000), self.last_ts + 1)
        f = self.flags
        return {
            "name": self.name, "uuid": self.args.uuid, "ip": self.advertise_ip, "ssid": self.ssid(),
            "ap_mode": self.direct_mode, "battery": self.battery(), "charging": 0, "version": 1,
            "self_update": 0, "update_dl_progress": 0, "mode": self.mode, "error": "NO ERROR",
            "timestamp": self.last_ts, "arm": f["arm"], "lightsaber": f["lightsaber"],
            "lcd_s": f["lcd_s"], "lcd_l": f["lcd_l"], "projector": self.projector,
            "mute": f["mute"], "face_detection": f["face_detection"],
            "voice_recognition": f["voice_recognition"],
        }

    def signature(self):
        r = self.robot(stamp=False)
        r.pop("timestamp")
        return json.dumps(r, sort_keys=True)

    def state_summary(self):
        self.tick()
        now = self.now()
        active = [k for k, v in self.faults.items() if v]
        return {
            "robot": self.robot(stamp=False),
            "driving": self.driving(),
            "dome_driving": self.dome_driving(),
            "in_action": self.action_mode is not None,
            "travelling_in_action": self.travelling_in_action(),
            "second_socket_drops_first": self.second_socket_drops_first,
            "action_mode": self.action_mode,
            "user_control": self.control_active(),
            "move": dict(self.move),
            "dome_dir": self.dome_dir,
            "dome_heading": self.dome_heading,
            "direct_mode": self.direct_mode,
            "pair_window_open": self.pair_window_open(),
            "pair_window_remaining_ms": max(0, int((self.window_until - now) * 1000)),
            "provision_key": self.provision_key,
            "powered": self.powered,
            "faults": active,
            "slow_replies_ms": self.faults["slowReplies"],
            "paired": [{"uuid": u, "device_name": n} for u, n in self.paired.items()],
            "clients": [{"id": c.id, "socket": c.kind, "uuid": c.uuid, "authed": c.authed, "remote": c.remote}
                        for c in self.conns.values()],
            "video_viewers": 1 if self.video_viewer is not None else 0,
            "beacon": {"on": self.beacon_on, "addr": self.beacon_dest[0], "port": self.beacon_dest[1]},
            "now_ms": round(now * 1000, 3),
        }

    # ---- logging -------------------------------------------------------

    def record(self, conn, raw, msg):
        entry = {"n": self.next_n, "t_ms": round(self.now() * 1000, 3), "conn": conn.id,
                 "socket": conn.kind, "authed": conn.authed,
                 "cmd": msg.get("cmd") if isinstance(msg, dict) else None,
                 "msg": msg if isinstance(msg, dict) else None, "raw": raw}
        self.next_n += 1
        self.log.append(entry)
        if len(self.log) > 100000:
            del self.log[:10000]
            self.log_base += 10000
        if self.log_file:
            self.log_file.write(json.dumps(entry) + "\n")

    # ---- sending -------------------------------------------------------

    def spawn(self, coro):
        task = asyncio.ensure_future(coro)
        self.tasks.add(task)
        task.add_done_callback(self.tasks.discard)
        return task

    async def raw_send(self, conn, text):
        try:
            await conn.ws.send(text)
        except Exception:
            pass

    async def delayed(self, conn, text, delay, close):
        await asyncio.sleep(delay)
        await self.raw_send(conn, text)
        if close:
            await self.safe_close(conn)

    async def safe_close(self, conn):
        try:
            await conn.ws.close()
        except Exception:
            pass

    async def reply(self, conn, obj, close=False):
        """Send a reply to a command; honours the slowReplies fault."""
        text = json.dumps(obj, separators=(",", ":")) + "\n"
        delay = self.faults["slowReplies"]
        if delay:
            self.spawn(self.delayed(conn, text, delay / 1000.0, close))
            return
        await self.raw_send(conn, text)
        if close:
            await self.safe_close(conn)

    def gin_text(self):
        return json.dumps({"cmd": "gin", "robot": self.robot()}, separators=(",", ":")) + "\n"

    async def emit_gin(self):
        text = self.gin_text()
        self.last_sig = self.signature()
        self.last_gin = self.now()
        for c in list(self.conns.values()):
            if c.kind == "control" and c.authed:
                await self.raw_send(c, text)

    # ---- control socket ------------------------------------------------

    def refusing(self):
        return (not self.powered) or self.faults["refuseConnections"]

    async def control_handler(self, ws):
        conn = Conn(self.next_id, ws, "control")
        self.next_id += 1
        self.conns[conn.id] = conn
        try:
            async for message in ws:
                if isinstance(message, bytes):
                    message = message.decode("utf-8", "replace")
                for line in message.splitlines():
                    line = line.strip()
                    if not line:
                        continue
                    try:
                        msg = json.loads(line)
                    except ValueError:
                        msg = None
                    self.record(conn, line, msg)
                    if isinstance(msg, dict):
                        await self.handle(conn, msg)
        except ConnectionClosed:
            pass
        finally:
            self.conns.pop(conn.id, None)

    def result(self, msg, cmd, code=0, **extra):
        d = {}
        if "seq" in msg:
            d["seq"] = msg["seq"]
        d["resultCode"] = code
        d["cmd"] = cmd
        d.update(extra)
        return d

    async def handle(self, conn, msg):
        cmd = msg.get("cmd")
        self.tick()
        if not isinstance(cmd, str):
            return
        if not conn.authed:
            if cmd == "grantAccess":
                await self.grant(conn, msg)
            elif cmd == "paired_list":
                # one unauthenticated query: a state frame, then the unit closes the socket
                await self.reply(conn, {"cmd": "gin", "robot": self.robot()}, close=True)
            return
        if cmd == "grantAccess":
            await self.grant(conn, msg)
        elif cmd == "user_control":
            if msg.get("enable") is True:
                self.uc_until = self.now() + self.uc_timeout
            else:
                # Only manual control is released. The contract does not say this stops motion:
                # wheels and dome run on until power 0 / dir 0, the silence timeout, or mode 0.
                self.uc_until = 0.0
        elif cmd == "move":
            await self.on_move(msg)
        elif cmd == "head-dir":
            self.on_head(msg)
        elif cmd == "mode":
            await self.on_mode(msg)
        elif cmd == "play_sound":
            pass
        elif cmd in ("mute", "face_detection", "voice_recognition"):
            self.flags[cmd] = bool(msg.get("enable"))
            await self.reply(conn, self.result(msg, cmd))
            await self.emit_gin()
        elif cmd == "power":
            await self.reply(conn, self.result(msg, cmd))
            if msg.get("enable") is False:
                await self.power_off()
        elif cmd == "change_name":
            new = msg.get("new_name")
            if isinstance(new, str) and 1 <= len(new) <= 16:
                self.name = new
                await self.reply(conn, self.result(msg, cmd))
                await self.emit_gin()
            else:
                await self.reply(conn, self.result(msg, cmd, 400))
        elif cmd == "paired_list":
            await self.reply(conn, self.result(msg, cmd, clients=self.client_list()))
        elif cmd == "unpair":
            target = msg.get("uuid")
            if target is None:
                self.paired.clear()
            else:
                self.paired.pop(target, None)
            await self.reply(conn, self.result(msg, cmd, clients=self.client_list()))
        elif cmd == "getWifiList":
            await self.reply(conn, self.result(
                msg, cmd, currentSSID=self.ssid(),
                wifi_list=[{"ssid": "SimHomeWifi", "rssi": -48}, {"ssid": "SimNeighbour", "rssi": -71}]))
        elif cmd == "connectWifi":
            await self.on_connect_wifi(conn, msg)
        # anything else (including the debug commands) is ignored; it is still in the log

    def client_list(self):
        return [{"uuid": u, "device_name": n} for u, n in self.paired.items()]

    async def grant(self, conn, msg):
        uuid = msg.get("uuid")
        if not isinstance(uuid, str) or not uuid:
            await self.reply(conn, self.result(msg, "grantAccess", 301), close=True)
            return
        known = uuid in self.paired
        accept = not self.faults["unauthorized"] and (known or self.direct_mode or self.pair_window_open())
        if not accept:
            await self.reply(conn, self.result(msg, "grantAccess", 401), close=True)
            return
        name = msg.get("device_name")
        self.paired[uuid] = name if isinstance(name, str) else self.paired.get(uuid, "")
        if self.second_socket_drops_first:
            for old in list(self.conns.values()):
                if old is not conn and old.kind == "control" and old.authed and old.uuid == uuid:
                    try:
                        old.ws.transport.abort()
                    except Exception:
                        await self.safe_close(old)
        conn.authed = True
        conn.uuid = uuid
        await self.reply(conn, self.result(msg, "grantAccess", robot=self.robot()))

    async def on_move(self, msg):
        if not self.control_active():
            return
        power = msg.get("power")
        angle = msg.get("angle", 0)
        if isinstance(power, bool) or not isinstance(power, (int, float)):
            return
        self.move = {"power": power, "angle": angle if isinstance(angle, (int, float)) else 0}
        self.move_until = self.now() + self.silence if power > 0 else 0.0

    def on_head(self, msg):
        if not self.control_active():
            return
        d = msg.get("dir")
        if isinstance(d, bool) or not isinstance(d, (int, float)):
            return
        self.dome_dir = int(d)
        self.dome_until = self.now() + self.silence if d != 0 else 0.0

    async def on_mode(self, msg):
        m = msg.get("mode")
        if isinstance(m, bool) or not isinstance(m, int):
            return
        now = self.now()
        scale = self.args.action_time_scale
        self.mode = m
        if m == 0:
            self.action_mode = None
            self.action_until = 0.0
            self.move_until = 0.0
            self.dome_until = 0.0
            self.projector = 0
        else:
            if m in TRAVELLING_MODES:
                self.action_mode = m
                self.action_until = now + ACTION_SECONDS[m] * scale
            if m in TOGGLE_FLAGS:
                self.flags[TOGGLE_FLAGS[m]] = not self.flags[TOGGLE_FLAGS[m]]
            if m in PROJECTOR_MODES:
                self.projector = PROJECTOR_MODES[m]
                self.projector_until = now + ACTION_SECONDS[m] * scale
        await self.emit_gin()

    async def on_connect_wifi(self, conn, msg):
        ssid, pw = msg.get("ssid"), msg.get("wifi_pw", "")
        if not self.direct_mode:
            code = 411
        elif not isinstance(ssid, str) or ssid != "SimHomeWifi":
            code = 414
        elif isinstance(pw, str) and 0 < len(pw) < 8:
            code = 412
        else:
            code = 0
            self.wifi_ssid = ssid
        await self.reply(conn, self.result(msg, "connectWifi", code))

    async def power_off(self):
        self.powered = False
        await self.drop_all("control")
        await self.drop_all("video")

    async def drop_all(self, kind=None):
        """Abruptly close sockets, like a network drop."""
        for c in list(self.conns.values()):
            if kind is None or c.kind == kind:
                try:
                    c.ws.transport.abort()
                except Exception:
                    await self.safe_close(c)

    # ---- video socket --------------------------------------------------

    async def video_handler(self, ws):
        conn = Conn(self.next_id, ws, "video")
        self.next_id += 1
        self.conns[conn.id] = conn
        owner = False
        try:
            if self.faults["videoInUse"] or self.video_viewer is not None:
                await self.raw_send(conn, json.dumps({"cmd": "streaming", "resultCode": 421}, separators=(",", ":")))
                await self.safe_close(conn)
                return
            self.video_viewer = conn
            owner = True
            reader = asyncio.ensure_future(self.video_reader(conn))
            try:
                index = 0
                period = 1.0 / self.args.fps
                nxt = time.monotonic()
                while not reader.done():
                    if not self.faults["stallVideo"]:
                        if self.dome_driving():
                            self.dome_heading += self.dome_dir
                        await ws.send(build_frame(index, self.dome_heading))
                        index += 1
                    nxt += period
                    delay = nxt - time.monotonic()
                    if delay > 0:
                        await asyncio.sleep(delay)
                    else:
                        nxt = time.monotonic()
                        await asyncio.sleep(0)
            finally:
                reader.cancel()
        except ConnectionClosed:
            pass
        finally:
            if owner and self.video_viewer is conn:
                self.video_viewer = None
            self.conns.pop(conn.id, None)

    async def video_reader(self, conn):
        # The client never sends on the camera socket; if it does, log it and carry on.
        try:
            async for message in conn.ws:
                if isinstance(message, bytes):
                    message = message.decode("utf-8", "replace")
                self.record(conn, message.strip(), None)
        except ConnectionClosed:
            pass
        finally:
            if self.video_viewer is conn:   # free the camera as soon as the viewer goes
                self.video_viewer = None

    # ---- beacon --------------------------------------------------------

    def beacon_payload(self):
        d = {"cmd": "updBroadcast", "uuid": self.args.uuid, "ap_mode": self.direct_mode and self.provision_key is None,
             "name": self.name, "ip": self.advertise_ip}
        if self.provision_key is not None:
            d["key"] = self.provision_key
            d["ap_mode"] = False
        return json.dumps(d, separators=(",", ":")).encode()

    def open_beacon_socket(self):
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            s.bind(("0.0.0.0", self.args.beacon_source_port))
        except OSError:
            s.bind(("0.0.0.0", 0))
        s.setblocking(False)
        self.beacon_sock = s

    async def beacon_loop(self):
        interval = self.args.beacon_interval_ms / 1000.0
        while True:
            if self.beacon_on and self.powered and self.beacon_sock is not None:
                try:
                    self.beacon_sock.sendto(self.beacon_payload(), self.beacon_dest)
                except OSError:
                    pass
            await asyncio.sleep(interval)

    # ---- housekeeping --------------------------------------------------

    async def housekeeping(self):
        while True:
            await asyncio.sleep(0.05)
            self.tick()
            if (self.powered and (self.signature() != self.last_sig
                                  or self.now() - self.last_gin >= self.gin_interval)):
                await self.emit_gin()

    # ---- admin ---------------------------------------------------------

    async def admin_conn(self, reader, writer):
        try:
            head = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), 5)
            lines = head.decode("latin-1").split("\r\n")
            method, target, _ = lines[0].split(" ", 2)
            length = 0
            for h in lines[1:]:
                if h.lower().startswith("content-length:"):
                    length = int(h.split(":", 1)[1].strip() or 0)
            if length:
                await asyncio.wait_for(reader.readexactly(length), 5)
            status, body = await self.admin_route(method, target)
        except Exception as e:  # malformed request
            status, body = 400, {"error": str(e)}
        data = json.dumps(body).encode()
        phrase = HTTPStatus(status).phrase
        writer.write(("HTTP/1.1 %d %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\n"
                      "Connection: close\r\n\r\n" % (status, phrase, len(data))).encode() + data)
        try:
            await writer.drain()
        except Exception:
            pass
        writer.close()

    async def admin_route(self, method, target):
        url = urllib.parse.urlsplit(target)
        q = dict(urllib.parse.parse_qsl(url.query))
        path = url.path.rstrip("/") or "/"
        if method == "GET":
            if path == "/state":
                return 200, self.state_summary()
            if path == "/log":
                since = int(q.get("since", 0))
                entries = [e for e in self.log if e["n"] > since]
                if "socket" in q:
                    entries = [e for e in entries if e["socket"] == q["socket"]]
                return 200, entries
            return 404, {"error": "not found"}
        if method != "POST":
            return 405, {"error": "method not allowed"}
        if path == "/fault/clear":
            for k in self.faults:
                self.faults[k] = None if k == "slowReplies" else False
            self.window_until = 0.0
            self.rate_attempts = 0
            return 200, {"ok": True, "faults": []}
        if path.startswith("/fault/"):
            name = path[len("/fault/"):]
            if name not in FAULT_NAMES:
                return 404, {"error": "unknown fault", "known": FAULT_NAMES}
            if name == "dropControl":
                await self.drop_all("control")
            elif name == "openPairWindow":
                self.window_until = self.now() + self.pair_window_len
            elif name == "slowReplies":
                self.faults[name] = int(q.get("ms", 2000))
            elif name == "rateLimitConnections":
                self.faults[name] = True
                self.rate_attempts = 0
            else:
                self.faults[name] = True
            return 200, {"ok": True, "faults": self.state_summary()["faults"]}
        if path == "/pair-window":
            self.window_until = self.now() + self.pair_window_len
            return 200, {"ok": True, "open_ms": int(self.pair_window_len * 1000)}
        if path == "/provision":
            if "key" not in q:
                return 400, {"error": "key required"}
            self.provision_key = str(int(q["key"]))
            self.direct_mode = False
            return 200, {"ok": True, "key": self.provision_key}
        if path == "/direct-mode":
            self.direct_mode = q.get("on", "1") not in ("0", "false")
            if self.direct_mode:
                self.provision_key = None
            return 200, {"ok": True, "direct_mode": self.direct_mode}
        if path == "/second-socket-drops-first":
            self.second_socket_drops_first = q.get("on", "1") not in ("0", "false")
            return 200, {"ok": True, "second_socket_drops_first": self.second_socket_drops_first}
        if path == "/beacon":
            self.beacon_on = q.get("on", "1") not in ("0", "false")
            return 200, {"ok": True, "on": self.beacon_on}
        if path == "/log/clear":
            self.log.clear()
            return 200, {"ok": True}
        if path == "/reset":
            await self.drop_all()
            self.reset_state()
            self.log.clear()
            return 200, {"ok": True}
        return 404, {"error": "not found"}

    # ---- lifecycle -----------------------------------------------------

    async def run(self):
        a = self.args
        loop = asyncio.get_running_loop()
        self.stop_event = asyncio.Event()
        for sig in (signal.SIGINT, signal.SIGTERM):
            try:
                loop.add_signal_handler(sig, self.stop_event.set)
            except NotImplementedError:
                pass

        def gate(_connection, _request):
            if self.refusing():
                return _connection.respond(HTTPStatus.SERVICE_UNAVAILABLE, "unavailable\n")
            return None

        def control_gate(_connection, _request):
            refused = gate(_connection, _request)
            if refused is not None:
                return refused
            if self.faults["rateLimitConnections"]:
                # Roughly 1 in 2 new connections get through on the real unit; here the 1st, 3rd,
                # 5th ... attempt since the fault was switched on is refused, the others accepted.
                self.rate_attempts += 1
                if self.rate_attempts % 2 == 1:
                    return _connection.respond(HTTPStatus.TOO_MANY_REQUESTS, "rate limited\n")
            return None

        kw = dict(ping_interval=None, compression=None, max_size=1 << 20)
        control = await serve(self.control_handler, a.host, a.control_port, process_request=control_gate, **kw)
        video = await serve(self.video_handler, a.host, a.video_port, process_request=gate, **kw)
        admin = await asyncio.start_server(self.admin_conn, "127.0.0.1", a.admin_port)
        if a.beacon_port == 0:
            probe = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            probe.bind(("127.0.0.1", 0))
            a.beacon_port = probe.getsockname()[1]
            probe.close()
            self.beacon_dest = (a.beacon_addr, a.beacon_port)
        self.open_beacon_socket()

        def port_of(server):
            return server.sockets[0].getsockname()[1]
        ports = {"control": port_of(control), "video": port_of(video),
                 "beacon": a.beacon_port, "admin": port_of(admin)}
        bg = [asyncio.ensure_future(self.housekeeping()), asyncio.ensure_future(self.beacon_loop())]
        print("READY " + json.dumps(ports, separators=(",", ":")), flush=True)

        await self.stop_event.wait()

        for t in bg:
            t.cancel()
        for t in list(self.tasks):
            t.cancel()
        admin.close()
        control.close()
        video.close()
        try:
            await asyncio.wait_for(asyncio.gather(control.wait_closed(), video.wait_closed(),
                                                  admin.wait_closed()), 3)
        except Exception:
            pass
        if self.beacon_sock:
            self.beacon_sock.close()
        if self.log_file:
            self.log_file.close()


def _lan_ip():
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("10.255.255.255", 1))
        ip = s.getsockname()[0]
        s.close()
        return ip
    except OSError:
        return "127.0.0.1"


def parse_args(argv=None):
    p = argparse.ArgumentParser(description="Network-level simulated unit for Dome Pilot.")
    p.add_argument("--host", default="127.0.0.1", help="bind address for control and video (default 127.0.0.1)")
    p.add_argument("--control-port", type=int, default=8887)
    p.add_argument("--video-port", type=int, default=12121)
    p.add_argument("--beacon-port", type=int, default=8090,
                   help="UDP destination port of the beacon; 0 picks a free port number (reported in READY)")
    p.add_argument("--beacon-addr", default="255.255.255.255", help="UDP destination address of the beacon")
    p.add_argument("--beacon-source-port", type=int, default=55362)
    p.add_argument("--beacon-interval-ms", type=int, default=1500)
    p.add_argument("--no-beacon", action="store_true", help="start with the beacon off")
    p.add_argument("--admin-port", type=int, default=8899, help="HTTP admin port, bound to 127.0.0.1 only")
    p.add_argument("--no-second-socket-drop", action="store_true",
                   help="allow a second control socket with the same uuid without closing the first "
                        "(default: the older socket is closed, as on the real unit)")
    p.add_argument("--direct-mode", action="store_true", help="start in direct (hotspot) mode")
    p.add_argument("--paired", action="append", nargs="+", metavar="UUID", help="UUIDs already on the paired list")
    p.add_argument("--log", metavar="FILE", help="also append every received command to FILE as JSON lines")
    p.add_argument("--silence-timeout-ms", type=int, default=600)
    p.add_argument("--user-control-timeout-ms", type=int, default=12000)
    p.add_argument("--pair-window-ms", type=int, default=30000)
    p.add_argument("--gin-interval-ms", type=int, default=10000)
    p.add_argument("--action-time-scale", type=float, default=1.0, help="multiplier for built-in action durations")
    p.add_argument("--battery", type=int, default=90, help="starting battery percent")
    p.add_argument("--battery-drain-s", type=float, default=60.0, help="seconds per 1 percent")
    p.add_argument("--fps", type=float, default=10.0)
    p.add_argument("--name", default="Sim unit")
    p.add_argument("--uuid", default="5e1a0000-0000-4000-8000-000000000001", help="the unit's own uuid")
    p.add_argument("--advertise-ip", default=None, help="ip carried in beacons and state frames")
    return p.parse_args(argv)


def main(argv=None):
    args = parse_args(argv)
    sim = Sim(args)
    try:
        asyncio.run(sim.run())
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
