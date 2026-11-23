"""Tests for sim/fake_r2.py. Launches the simulator as a subprocess on free ports.

Run:  python3 -m unittest sim/test_fake_r2.py   (or: cd sim && python3 -m unittest -v)
Only unittest, websockets and urllib are used.
"""
import json
import os
import signal
import socket
import subprocess
import sys
import time
import unittest
import urllib.error
import urllib.request

from websockets.exceptions import ConnectionClosed
from websockets.sync.client import connect

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "fake_r2.py")
KNOWN = "11111111-1111-4111-8111-111111111111"
STRANGER = "22222222-2222-4222-8222-222222222222"

SILENCE_MS = 300
UC_MS = 800
WINDOW_MS = 800
GIN_MS = 400
SCALE = 0.1   # built-in actions run at a tenth of their real duration


def launch(*extra):
    proc = subprocess.Popen(
        [sys.executable, SCRIPT, "--control-port", "0", "--video-port", "0", "--admin-port", "0",
         "--beacon-addr", "127.0.0.1", "--silence-timeout-ms", str(SILENCE_MS),
         "--user-control-timeout-ms", str(UC_MS), "--pair-window-ms", str(WINDOW_MS),
         "--gin-interval-ms", str(GIN_MS), "--action-time-scale", str(SCALE),
         "--beacon-interval-ms", "100", "--paired", KNOWN] + list(extra),
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    line = proc.stdout.readline()
    if not line.startswith("READY "):
        proc.kill()
        raise RuntimeError("no READY line: %r %s" % (line, proc.stderr.read()))
    return proc, json.loads(line[len("READY "):])


class SimCase(unittest.TestCase):
    extra_args = []

    @classmethod
    def setUpClass(cls):
        cls.udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        cls.udp.bind(("127.0.0.1", 0))
        cls.udp.settimeout(2)
        cls.proc, cls.ports = launch("--beacon-port", str(cls.udp.getsockname()[1]), *cls.extra_args)

    @classmethod
    def tearDownClass(cls):
        cls.proc.send_signal(signal.SIGTERM)
        try:
            cls.proc.wait(5)
        except subprocess.TimeoutExpired:
            cls.proc.kill()
        cls.proc.stdout.close()
        cls.proc.stderr.close()
        cls.udp.close()

    def setUp(self):
        self.socks = []
        self.admin("POST", "/reset")

    def tearDown(self):
        for ws in self.socks:
            try:
                ws.close()
            except Exception:
                pass

    # ---- helpers

    def admin(self, method, path):
        req = urllib.request.Request("http://127.0.0.1:%d%s" % (self.ports["admin"], path),
                                     method=method, data=b"" if method == "POST" else None)
        try:
            with urllib.request.urlopen(req, timeout=5) as r:
                return json.loads(r.read())
        except urllib.error.HTTPError as e:
            return {"_status": e.code, **json.loads(e.read())}

    def state(self):
        return self.admin("GET", "/state")

    def log(self):
        return self.admin("GET", "/log")

    def ctl(self):
        ws = connect("ws://127.0.0.1:%d" % self.ports["control"], compression=None, open_timeout=3)
        self.socks.append(ws)
        return ws

    def video(self):
        ws = connect("ws://127.0.0.1:%d" % self.ports["video"], compression=None, open_timeout=3)
        self.socks.append(ws)
        return ws

    def send(self, ws, obj):
        ws.send(json.dumps(obj) + "\n")

    def recv(self, ws, timeout=2):
        return json.loads(ws.recv(timeout=timeout))

    def recv_cmd(self, ws, cmd, timeout=3):
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            m = self.recv(ws, max(0.05, end - time.monotonic()))
            if m.get("cmd") == cmd:
                return m
        self.fail("no %s frame" % cmd)

    def grant(self, uuid=KNOWN, seq=1):
        ws = self.ctl()
        self.send(ws, {"cmd": "grantAccess", "uuid": uuid, "device_name": "test", "seq": seq})
        r = self.recv(ws)
        self.assertEqual(r["resultCode"], 0, r)
        return ws

    def drive_ready(self):
        ws = self.grant()
        self.send(ws, {"cmd": "user_control", "enable": True})
        time.sleep(0.05)
        return ws

    def assertClosed(self, ws, timeout=2):
        with self.assertRaises(ConnectionClosed):
            ws.recv(timeout=timeout)

    def wait_state(self, pred, timeout=3):
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            s = self.state()
            if pred(s):
                return s
            time.sleep(0.02)
        self.fail("state never matched: %s" % json.dumps(self.state()))


class TestAuth(SimCase):
    def test_unknown_uuid_in_local_mode_gets_401_and_close(self):
        ws = self.ctl()
        self.send(ws, {"cmd": "grantAccess", "uuid": STRANGER, "device_name": "x", "seq": 7})
        self.assertEqual(self.recv(ws), {"seq": 7, "resultCode": 401, "cmd": "grantAccess"})
        self.assertClosed(ws)
        self.assertEqual([p["uuid"] for p in self.state()["paired"]], [KNOWN])

    def test_known_uuid_gets_state_reply(self):
        ws = self.ctl()
        self.send(ws, {"cmd": "grantAccess", "uuid": KNOWN, "device_name": "phone", "seq": 1})
        r = self.recv(ws)
        self.assertEqual((r["seq"], r["resultCode"], r["cmd"]), (1, 0, "grantAccess"))
        robot = r["robot"]
        self.assertEqual(robot["error"], "NO ERROR")
        self.assertEqual(robot["mode"], 2)
        self.assertIn("timestamp", robot)
        self.assertFalse(robot["ap_mode"])

    def test_missing_uuid_gets_301(self):
        ws = self.ctl()
        self.send(ws, {"cmd": "grantAccess", "seq": 1})
        self.assertEqual(self.recv(ws)["resultCode"], 301)
        self.assertClosed(ws)

    def test_direct_mode_accepts_unknown_and_remembers_it(self):
        self.admin("POST", "/direct-mode?on=1")
        ws = self.grant(STRANGER)
        self.assertTrue(any(p["uuid"] == STRANGER for p in self.state()["paired"]))
        self.assertTrue(self.state()["robot"]["ap_mode"])
        ws.close()
        self.admin("POST", "/direct-mode?on=0")
        self.grant(STRANGER)   # now known, accepted in local mode

    def test_unauthenticated_paired_list_gives_one_gin_then_close(self):
        ws = self.ctl()
        self.send(ws, {"cmd": "paired_list", "seq": 1})
        m = self.recv(ws)
        self.assertEqual(m["cmd"], "gin")
        self.assertIn("robot", m)
        self.assertClosed(ws)

    def test_commands_before_auth_are_ignored_but_logged(self):
        ws = self.ctl()
        self.send(ws, {"cmd": "user_control", "enable": True})
        self.send(ws, {"cmd": "move", "power": 100, "angle": 0})
        time.sleep(0.1)
        self.assertFalse(self.state()["user_control"])
        self.assertEqual([e["cmd"] for e in self.log()], ["user_control", "move"])
        self.assertFalse(self.log()[0]["authed"])

    def test_pair_window_accepts_then_expires(self):
        self.admin("POST", "/pair-window")
        self.assertTrue(self.state()["pair_window_open"])
        self.grant(STRANGER)
        self.assertTrue(self.state()["pair_window_open"])
        time.sleep(WINDOW_MS / 1000.0 + 0.2)
        self.assertFalse(self.state()["pair_window_open"])
        ws = self.ctl()
        self.send(ws, {"cmd": "grantAccess", "uuid": "33333333-3333-4333-8333-333333333333", "seq": 1})
        self.assertEqual(self.recv(ws)["resultCode"], 401)

    def test_paired_list_and_unpair_shapes(self):
        ws = self.grant()
        self.admin("POST", "/pair-window")
        self.grant(STRANGER, seq=1)
        self.send(ws, {"cmd": "paired_list", "seq": 5})
        r = self.recv_cmd(ws, "paired_list")
        self.assertEqual((r["seq"], r["resultCode"]), (5, 0))
        self.assertEqual({c["uuid"] for c in r["clients"]}, {KNOWN, STRANGER})
        self.assertTrue(all("device_name" in c for c in r["clients"]))
        self.send(ws, {"cmd": "unpair", "uuid": STRANGER, "seq": 6})
        r = self.recv_cmd(ws, "unpair")
        self.assertEqual([c["uuid"] for c in r["clients"]], [KNOWN])
        self.send(ws, {"cmd": "unpair", "uuid": None, "seq": 7})
        r = self.recv_cmd(ws, "unpair")
        self.assertEqual((r["seq"], r["clients"]), (7, []))
        self.assertEqual(self.state()["paired"], [])

    def test_get_wifi_list_shape(self):
        ws = self.grant()
        self.send(ws, {"cmd": "getWifiList", "seq": 2})
        r = self.recv_cmd(ws, "getWifiList")
        self.assertEqual((r["seq"], r["resultCode"]), (2, 0))
        self.assertIsInstance(r["currentSSID"], str)
        self.assertTrue(all("ssid" in e and "rssi" in e for e in r["wifi_list"]))

    def test_two_clients_connected_at_once(self):
        self.admin("POST", "/direct-mode?on=1")
        a, b = self.grant(), self.grant(STRANGER)   # two different clients (same uuid: see TestFidelity)
        self.assertEqual(len([c for c in self.state()["clients"] if c["authed"]]), 2)
        a.close()
        b.close()

    def test_simple_reply_commands_and_state_change(self):
        ws = self.grant()
        self.send(ws, {"cmd": "mute", "enable": True, "seq": 2})
        self.assertEqual(self.recv_cmd(ws, "mute")["resultCode"], 0)
        self.assertTrue(self.recv_cmd(ws, "gin")["robot"]["mute"])
        self.send(ws, {"cmd": "change_name", "new_name": "Scout", "seq": 3})
        self.assertEqual(self.recv_cmd(ws, "change_name")["resultCode"], 0)
        self.assertEqual(self.recv_cmd(ws, "gin")["robot"]["name"], "Scout")
        self.send(ws, {"cmd": "change_name", "new_name": "x" * 17, "seq": 4})
        self.assertEqual(self.recv_cmd(ws, "change_name")["resultCode"], 400)
        self.send(ws, {"cmd": "face_detection", "enable": True, "seq": 5})
        self.assertEqual(self.recv_cmd(ws, "face_detection")["seq"], 5)
        self.send(ws, {"cmd": "voice_recognition", "enable": True, "seq": 6})
        self.assertEqual(self.recv_cmd(ws, "voice_recognition")["seq"], 6)

    def test_connect_wifi_requires_direct_mode(self):
        ws = self.grant()
        self.send(ws, {"cmd": "connectWifi", "ssid": "SimHomeWifi", "wifi_pw": "password1", "seq": 2})
        self.assertEqual(self.recv_cmd(ws, "connectWifi")["resultCode"], 411)
        self.admin("POST", "/direct-mode?on=1")
        self.send(ws, {"cmd": "connectWifi", "ssid": "SimHomeWifi", "wifi_pw": "short", "seq": 3})
        self.assertEqual(self.recv_cmd(ws, "connectWifi")["resultCode"], 412)
        self.send(ws, {"cmd": "connectWifi", "ssid": "Nowhere", "wifi_pw": "password1", "seq": 4})
        self.assertEqual(self.recv_cmd(ws, "connectWifi")["resultCode"], 414)
        self.send(ws, {"cmd": "connectWifi", "ssid": "SimHomeWifi", "wifi_pw": "password1", "seq": 5})
        self.assertEqual(self.recv_cmd(ws, "connectWifi")["resultCode"], 0)

    def test_power_off_replies_then_refuses_until_reset(self):
        ws = self.grant()
        self.send(ws, {"cmd": "power", "enable": False, "seq": 2})
        try:
            self.assertEqual(self.recv_cmd(ws, "power")["resultCode"], 0)
        except ConnectionClosed:
            pass
        self.assertFalse(self.state()["powered"])
        with self.assertRaises(Exception):
            self.ctl()
        self.admin("POST", "/reset")
        self.grant()

    def test_unknown_and_forbidden_commands_are_ignored_but_logged(self):
        ws = self.drive_ready()
        for c in ("reset_mcu", "d-head-power", "reset-wdt", "no-such-command"):
            self.send(ws, {"cmd": c, "x": 1})
        time.sleep(0.1)
        self.assertEqual([e["cmd"] for e in self.log()][-4:],
                         ["reset_mcu", "d-head-power", "reset-wdt", "no-such-command"])
        self.assertFalse(self.state()["driving"])
        self.send(ws, {"cmd": "paired_list", "seq": 9})   # socket still healthy
        self.recv_cmd(ws, "paired_list")


class TestMotion(SimCase):
    def test_move_marks_driving_until_silence_timeout(self):
        ws = self.drive_ready()
        self.send(ws, {"cmd": "move", "power": 80, "angle": 90})
        s = self.wait_state(lambda s: s["driving"])
        self.assertEqual(s["move"], {"power": 80, "angle": 90})
        time.sleep(SILENCE_MS / 1000.0 * 0.5)
        self.send(ws, {"cmd": "move", "power": 80, "angle": 90})   # keeps it alive
        time.sleep(SILENCE_MS / 1000.0 * 0.6)
        self.assertTrue(self.state()["driving"])
        self.wait_state(lambda s: not s["driving"], timeout=SILENCE_MS / 1000.0 + 1)

    def test_power_zero_stops_at_once(self):
        ws = self.drive_ready()
        self.send(ws, {"cmd": "move", "power": 100, "angle": 0})
        self.wait_state(lambda s: s["driving"])
        self.send(ws, {"cmd": "move", "power": 0, "angle": 0})
        self.wait_state(lambda s: not s["driving"], timeout=0.2 + 0.0)

    def test_dome_follows_head_dir_with_same_rules(self):
        ws = self.drive_ready()
        self.send(ws, {"cmd": "head-dir", "dir": -1})
        s = self.wait_state(lambda s: s["dome_driving"])
        self.assertEqual(s["dome_dir"], -1)
        self.assertFalse(s["driving"])
        self.wait_state(lambda s: not s["dome_driving"], timeout=SILENCE_MS / 1000.0 + 1)
        self.send(ws, {"cmd": "head-dir", "dir": 1})
        self.wait_state(lambda s: s["dome_driving"])
        self.send(ws, {"cmd": "head-dir", "dir": 0})
        self.wait_state(lambda s: not s["dome_driving"], timeout=0.3)

    def test_move_ignored_without_user_control(self):
        ws = self.grant()
        self.send(ws, {"cmd": "move", "power": 100, "angle": 0})
        self.send(ws, {"cmd": "head-dir", "dir": 1})
        time.sleep(0.1)
        s = self.state()
        self.assertFalse(s["driving"] or s["dome_driving"])
        self.assertEqual([e["cmd"] for e in self.log()], ["grantAccess", "move", "head-dir"])   # still logged

    def test_user_control_lapses_after_timeout_and_move_is_then_ignored(self):
        ws = self.drive_ready()
        self.assertTrue(self.state()["user_control"])
        time.sleep(UC_MS / 1000.0 + 0.2)
        self.assertFalse(self.state()["user_control"])
        self.send(ws, {"cmd": "move", "power": 100, "angle": 0})
        time.sleep(0.1)
        self.assertFalse(self.state()["driving"])
        self.send(ws, {"cmd": "user_control", "enable": True})
        self.send(ws, {"cmd": "move", "power": 100, "angle": 0})
        self.wait_state(lambda s: s["driving"])

    def test_user_control_refresh_keeps_control(self):
        ws = self.drive_ready()
        for _ in range(3):
            time.sleep(UC_MS / 1000.0 * 0.6)
            self.send(ws, {"cmd": "user_control", "enable": True})
        self.assertTrue(self.state()["user_control"])

    # Changed on purpose (R2 review): this was test_lapse_stops_a_drive_in_progress and asserted that
    # user_control false cleared the wheels. The contract does not say that; see TestFidelity below.
    def test_user_control_false_releases_control_but_leaves_motion_running(self):
        ws = self.drive_ready()
        self.send(ws, {"cmd": "move", "power": 100, "angle": 0})
        self.send(ws, {"cmd": "head-dir", "dir": 1})
        self.wait_state(lambda s: s["driving"] and s["dome_driving"])
        self.send(ws, {"cmd": "user_control", "enable": False})
        s = self.wait_state(lambda s: not s["user_control"], timeout=0.3)
        self.assertTrue(s["driving"] and s["dome_driving"])

    def test_two_clients_last_motion_wins(self):
        self.admin("POST", "/second-socket-drops-first?on=0")   # same uuid on both sockets
        a, b = self.drive_ready(), self.grant(seq=1)
        self.send(a, {"cmd": "move", "power": 50, "angle": 0})
        self.wait_state(lambda s: s["driving"])
        self.send(b, {"cmd": "move", "power": 70, "angle": 90})
        self.wait_state(lambda s: s["move"] == {"power": 70, "angle": 90})


class TestFidelity(SimCase):
    """The simulator must be no more forgiving than the contract and the real unit."""

    def test_unsafe_client_release_without_stop_is_still_driving_until_silence_timeout(self):
        ws = self.drive_ready()
        self.send(ws, {"cmd": "move", "power": 100, "angle": 0})
        self.send(ws, {"cmd": "head-dir", "dir": 1})
        self.wait_state(lambda s: s["driving"] and s["dome_driving"])
        t0 = time.monotonic()
        self.send(ws, {"cmd": "user_control", "enable": False})
        time.sleep(SILENCE_MS / 1000.0 * 0.4)
        s = self.state()
        self.assertFalse(s["user_control"])
        self.assertTrue(s["driving"] and s["dome_driving"])
        # A power-0 move after the release is ignored (control lapsed), so it cannot save the day.
        self.send(ws, {"cmd": "move", "power": 0, "angle": 0})
        time.sleep(0.05)
        self.assertTrue(self.state()["driving"])
        self.wait_state(lambda s: not s["driving"] and not s["dome_driving"], timeout=SILENCE_MS / 1000.0 + 1)
        self.assertGreaterEqual(time.monotonic() - t0, SILENCE_MS / 1000.0 * 0.9)

    def test_mode_zero_still_ends_motion_after_release(self):
        ws = self.drive_ready()
        self.send(ws, {"cmd": "move", "power": 100, "angle": 0})
        self.wait_state(lambda s: s["driving"])
        self.send(ws, {"cmd": "user_control", "enable": False})
        self.send(ws, {"cmd": "mode", "mode": 0})
        self.wait_state(lambda s: not s["driving"], timeout=0.3)

    def test_rate_limit_connections_refuses_every_other_control_connection(self):
        self.admin("POST", "/fault/rateLimitConnections")
        self.assertIn("rateLimitConnections", self.state()["faults"])
        results = []
        for _ in range(6):
            try:
                ws = self.ctl()
                results.append(True)
                ws.close()
            except Exception:
                results.append(False)
        self.assertEqual(results, [False, True, False, True, False, True])
        self.video().close()   # the camera socket is not rate limited
        self.admin("POST", "/fault/clear")
        self.assertNotIn("rateLimitConnections", self.state()["faults"])
        for _ in range(4):
            self.ctl().close()

    def test_rate_limit_leaves_open_sockets_alone(self):
        ws = self.grant()
        self.admin("POST", "/fault/rateLimitConnections")
        self.send(ws, {"cmd": "paired_list", "seq": 3})
        self.recv_cmd(ws, "paired_list")

    def test_second_authenticated_socket_with_same_uuid_closes_the_first(self):
        a = self.grant()
        b = self.ctl()
        time.sleep(0.1)
        self.assertEqual(len(self.state()["clients"]), 2)
        self.send(b, {"cmd": "grantAccess", "uuid": KNOWN, "seq": 1})
        self.assertEqual(self.recv(b)["resultCode"], 0)
        with self.assertRaises(ConnectionClosed):   # periodic gin frames may arrive first
            for _ in range(20):
                a.recv(timeout=2)
        s = self.wait_state(lambda s: len(s["clients"]) == 1)
        self.assertEqual(s["clients"][0]["authed"], True)
        self.send(b, {"cmd": "paired_list", "seq": 2})
        self.recv_cmd(b, "paired_list")

    def test_unauthenticated_or_different_uuid_socket_does_not_drop_the_first(self):
        a = self.grant()
        b = self.ctl()                       # connected, not authenticated
        time.sleep(0.2)
        self.admin("POST", "/direct-mode?on=1")
        c = self.grant(STRANGER)             # authenticated, different uuid
        time.sleep(0.2)
        self.assertEqual(len(self.state()["clients"]), 3)
        self.send(a, {"cmd": "paired_list", "seq": 5})
        self.recv_cmd(a, "paired_list")

    def test_second_socket_drop_can_be_toggled_and_is_reported(self):
        self.assertTrue(self.state()["second_socket_drops_first"])
        self.assertTrue(self.admin("POST", "/second-socket-drops-first?on=0")["ok"])
        self.assertFalse(self.state()["second_socket_drops_first"])
        a = self.grant()
        self.grant(seq=2)
        time.sleep(0.2)
        self.assertEqual(len(self.state()["clients"]), 2)
        self.send(a, {"cmd": "paired_list", "seq": 5})
        self.recv_cmd(a, "paired_list")
        self.admin("POST", "/second-socket-drops-first?on=1")
        self.grant(seq=3)
        self.wait_state(lambda s: len(s["clients"]) == 1)
        self.admin("POST", "/second-socket-drops-first?on=0")
        self.admin("POST", "/reset")
        self.assertTrue(self.state()["second_socket_drops_first"])   # back to the start-up value

    def test_travelling_in_action_until_mode_zero_or_duration(self):
        ws = self.drive_ready()
        self.assertFalse(self.state()["travelling_in_action"])
        self.send(ws, {"cmd": "mode", "mode": 9})   # patrol: 30 s * 0.1 = 3 s
        s = self.wait_state(lambda s: s["travelling_in_action"])
        self.assertFalse(s["driving"])   # driving is move frames only
        self.send(ws, {"cmd": "mode", "mode": 0})
        self.wait_state(lambda s: not s["travelling_in_action"], timeout=0.3)
        self.send(ws, {"cmd": "mode", "mode": 9})
        self.wait_state(lambda s: s["travelling_in_action"])
        self.wait_state(lambda s: not s["travelling_in_action"], timeout=30 * SCALE + 1.5)

    def test_non_travelling_action_is_not_travelling(self):
        ws = self.drive_ready()
        self.send(ws, {"cmd": "mode", "mode": 16})   # arm: a toggle, not travelling
        time.sleep(0.1)
        self.assertFalse(self.state()["travelling_in_action"])

    def test_travelling_action_survives_release_and_socket_drop(self):
        ws = self.drive_ready()
        self.send(ws, {"cmd": "mode", "mode": 9})
        self.wait_state(lambda s: s["travelling_in_action"])
        self.send(ws, {"cmd": "user_control", "enable": False})
        self.admin("POST", "/fault/dropControl")
        time.sleep(0.1)
        self.assertTrue(self.state()["travelling_in_action"])


class TestNoSecondSocketDropOption(SimCase):
    extra_args = ["--no-second-socket-drop"]

    def test_option_disables_the_drop_and_reset_keeps_it_off(self):
        self.assertFalse(self.state()["second_socket_drops_first"])
        a = self.grant()
        self.grant(seq=2)
        time.sleep(0.2)
        self.assertEqual(len(self.state()["clients"]), 2)
        self.send(a, {"cmd": "paired_list", "seq": 5})
        self.recv_cmd(a, "paired_list")


class TestModes(SimCase):
    def test_mode_changes_robot_mode_and_sends_gin(self):
        ws = self.grant()
        self.send(ws, {"cmd": "mode", "mode": 15})
        g = self.recv_cmd(ws, "gin")
        self.assertEqual(g["robot"]["mode"], 15)
        self.assertFalse(self.state()["in_action"])   # shaking the head does not travel

    def test_peripheral_flags_toggle(self):
        ws = self.grant()
        for mode, key in ((6, "lightsaber"), (16, "arm"), (17, "lcd_s"), (18, "lcd_l")):
            self.send(ws, {"cmd": "mode", "mode": mode})
            self.assertTrue(self.recv_cmd(ws, "gin")["robot"][key], key)
            self.send(ws, {"cmd": "mode", "mode": mode})
            self.assertFalse(self.recv_cmd(ws, "gin")["robot"][key], key)

    def test_projector_set_and_ends(self):
        ws = self.grant()
        self.send(ws, {"cmd": "mode", "mode": 20})
        self.assertEqual(self.recv_cmd(ws, "gin")["robot"]["projector"], 2)
        self.wait_state(lambda s: s["robot"]["projector"] == 0, timeout=2)   # 10 s * scale = 1 s

    def test_travelling_mode_is_in_action_for_its_duration(self):
        ws = self.grant()
        self.send(ws, {"cmd": "mode", "mode": 3})   # turn left, 3 s * scale = 0.3 s
        self.recv_cmd(ws, "gin")
        s = self.state()
        self.assertTrue(s["in_action"])
        self.assertEqual(s["action_mode"], 3)
        self.wait_state(lambda s: not s["in_action"], timeout=1.5)

    def test_mode_zero_clears_action_and_motion(self):
        ws = self.drive_ready()
        self.send(ws, {"cmd": "mode", "mode": 9})   # patrol, 30 s * scale = 3 s
        self.recv_cmd(ws, "gin")
        self.send(ws, {"cmd": "move", "power": 100, "angle": 0})
        self.send(ws, {"cmd": "head-dir", "dir": 1})
        s = self.wait_state(lambda s: s["driving"] and s["dome_driving"])
        self.assertTrue(s["in_action"])
        self.send(ws, {"cmd": "mode", "mode": 0})
        end = time.monotonic() + 2
        while self.recv_cmd(ws, "gin")["robot"]["mode"] != 0:
            self.assertLess(time.monotonic(), end)
        s = self.state()
        self.assertFalse(s["in_action"] or s["driving"] or s["dome_driving"])

    def test_gin_timestamps_increase_and_periodic_gin_arrives(self):
        ws = self.grant()
        stamps = []
        end = time.monotonic() + GIN_MS / 1000.0 * 3 + 0.5
        while time.monotonic() < end and len(stamps) < 3:
            try:
                m = self.recv(ws, 1)
            except TimeoutError:
                continue
            if m.get("cmd") == "gin":
                stamps.append(m["robot"]["timestamp"])
        self.assertGreaterEqual(len(stamps), 3)
        self.assertEqual(stamps, sorted(set(stamps)))

    def test_play_sound_has_no_reply(self):
        ws = self.grant()
        self.send(ws, {"cmd": "play_sound", "sound_id": 3, "interrupt": 1})
        end = time.monotonic() + 0.3
        while time.monotonic() < end:   # periodic gin frames are fine; a reply is not
            try:
                m = self.recv(ws, 0.1)
            except TimeoutError:
                continue
            self.assertEqual(m["cmd"], "gin")
        self.assertEqual(self.log()[-1]["cmd"], "play_sound")


class TestLog(SimCase):
    def test_log_records_every_command_with_monotonic_time_conn_and_socket(self):
        ws = self.grant()
        self.send(ws, {"cmd": "user_control", "enable": True, "seq": 2})
        self.send(ws, {"cmd": "move", "power": 10, "angle": 0})
        time.sleep(0.1)
        log = self.log()
        self.assertEqual([e["cmd"] for e in log], ["grantAccess", "user_control", "move"])
        self.assertEqual({e["socket"] for e in log}, {"control"})
        self.assertEqual(len({e["conn"] for e in log}), 1)
        times = [e["t_ms"] for e in log]
        self.assertEqual(times, sorted(times))
        self.assertLess(abs(times[-1] - self.state()["now_ms"]), 5000)
        self.assertEqual(log[2]["msg"], {"cmd": "move", "power": 10, "angle": 0})
        self.assertEqual(self.admin("GET", "/log?since=%d" % log[1]["n"])[0]["cmd"], "move")

    def test_malformed_line_is_logged_and_ignored(self):
        ws = self.grant()
        ws.send("not json\n")
        time.sleep(0.1)
        e = self.log()[-1]
        self.assertIsNone(e["cmd"])
        self.assertEqual(e["raw"], "not json")
        self.send(ws, {"cmd": "paired_list", "seq": 1})
        self.recv_cmd(ws, "paired_list")

    def test_two_commands_in_one_frame(self):
        ws = self.grant()
        ws.send(json.dumps({"cmd": "user_control", "enable": True}) + "\n"
                + json.dumps({"cmd": "move", "power": 5, "angle": 0}) + "\n")
        self.wait_state(lambda s: s["driving"])


class TestBeacon(SimCase):
    def drain(self):
        self.udp.settimeout(0.01)
        try:
            while True:
                self.udp.recv(2048)
        except (BlockingIOError, socket.timeout):
            pass
        self.udp.settimeout(2)

    def next_beacon(self):
        return json.loads(self.udp.recv(2048))

    def test_beacon_content_and_cadence(self):
        self.admin("POST", "/beacon?on=1")
        self.drain()
        b = self.next_beacon()
        self.assertEqual(b["cmd"], "updBroadcast")
        self.assertEqual(b["ap_mode"], False)
        self.assertEqual(set(["uuid", "name", "ip"]) - set(b), set())
        self.assertNotIn("key", b)
        t0 = time.monotonic()
        self.next_beacon()
        self.next_beacon()
        self.assertLess(time.monotonic() - t0, 1.0)   # 100 ms interval in these tests

    def test_provisioning_key_appears_and_ap_mode_false(self):
        self.admin("POST", "/direct-mode?on=1")
        self.drain()
        time.sleep(0.15)
        self.assertTrue(json.loads(self.udp.recv(2048))["ap_mode"])
        self.assertEqual(self.admin("POST", "/provision?key=417")["key"], "417")
        self.drain()
        time.sleep(0.15)
        b = self.next_beacon()
        self.assertEqual(b["key"], "417")
        self.assertIs(b["ap_mode"], False)

    def test_beacon_can_be_turned_off_and_on(self):
        self.admin("POST", "/beacon?on=0")
        time.sleep(0.15)
        self.drain()
        self.udp.settimeout(0.5)
        with self.assertRaises(socket.timeout):
            self.udp.recv(2048)
        self.udp.settimeout(2)
        self.admin("POST", "/beacon?on=1")
        self.next_beacon()


class TestNoBeaconOption(unittest.TestCase):
    def test_no_beacon_flag_and_port_zero(self):
        udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        udp.bind(("127.0.0.1", 0))
        udp.settimeout(0.6)
        proc, ports = launch("--beacon-port", str(udp.getsockname()[1]), "--no-beacon")
        try:
            with self.assertRaises(socket.timeout):
                udp.recv(2048)
            self.assertTrue(all(isinstance(v, int) and v > 0 for v in ports.values()))
        finally:
            proc.send_signal(signal.SIGTERM)
            proc.wait(5)
            proc.stdout.close()
            proc.stderr.close()
            udp.close()

    def test_beacon_port_zero_reports_a_port(self):
        proc, ports = launch("--beacon-port", "0")
        try:
            self.assertGreater(ports["beacon"], 0)
        finally:
            proc.send_signal(signal.SIGINT)
            self.assertEqual(proc.wait(5), 0)
            proc.stdout.close()
            proc.stderr.close()


class TestVideo(SimCase):
    def test_frames_are_jpegs_at_about_ten_per_second(self):
        v = self.video()
        t0 = time.monotonic()
        frames = [v.recv(timeout=2) for _ in range(6)]
        elapsed = time.monotonic() - t0
        for f in frames:
            self.assertIsInstance(f, bytes)
            self.assertEqual(f[:2], b"\xff\xd8")
            self.assertEqual(f[-2:], b"\xff\xd9")
        self.assertGreater(elapsed, 0.35)
        self.assertLess(elapsed, 1.2)
        self.assertEqual(len(set(frames)), 6)   # the test card changes every frame

    def test_frames_are_pre_rotated(self):
        v = self.video()
        f = v.recv(timeout=2)
        i = f.index(b"\xff\xc0")
        height = int.from_bytes(f[i + 5:i + 7], "big")
        width = int.from_bytes(f[i + 7:i + 9], "big")
        self.assertGreater(height, width)   # upright is landscape, so the sent frame is portrait
        try:
            import io
            from PIL import Image
        except ImportError:
            return
        img = Image.open(io.BytesIO(f)).rotate(-90, expand=True)   # 90 degrees clockwise
        r, g, b = img.getpixel((4, 4))
        self.assertTrue(r > 180 and g < 80 and b < 80)   # red marker is top-left once upright

    def test_second_viewer_is_refused_with_text_frame_then_closed(self):
        first = self.video()
        first.recv(timeout=2)
        second = self.video()
        m = second.recv(timeout=2)
        self.assertIsInstance(m, str)
        self.assertEqual(json.loads(m), {"cmd": "streaming", "resultCode": 421})
        self.assertClosed(second)
        self.assertIsInstance(first.recv(timeout=2), bytes)   # first viewer unaffected
        first.close()
        time.sleep(0.2)
        again = self.video()
        self.assertIsInstance(again.recv(timeout=2), bytes)

    def test_video_client_messages_are_logged(self):
        v = self.video()
        v.recv(timeout=2)
        v.send("hello")
        time.sleep(0.1)
        e = self.log()[-1]
        self.assertEqual((e["socket"], e["raw"]), ("video", "hello"))

    def test_dome_turn_pans_the_test_card(self):
        ws = self.drive_ready()
        v = self.video()
        v.recv(timeout=2)
        self.send(ws, {"cmd": "head-dir", "dir": 1})
        time.sleep(0.2)
        self.send(ws, {"cmd": "head-dir", "dir": 1})
        self.assertGreater(self.wait_state(lambda s: s["dome_heading"] > 0)["dome_heading"], 0)


class TestFaults(SimCase):
    def test_drop_control_closes_connections_but_unit_keeps_serving(self):
        ws = self.grant()
        self.assertEqual(self.admin("POST", "/fault/dropControl")["ok"], True)
        with self.assertRaises(ConnectionClosed):
            for _ in range(20):
                ws.recv(timeout=1)
        self.grant()   # not persistent

    def test_refuse_connections(self):
        self.admin("POST", "/fault/refuseConnections")
        self.assertIn("refuseConnections", self.state()["faults"])
        with self.assertRaises(Exception):
            self.ctl()
        with self.assertRaises(Exception):
            self.video()
        self.admin("POST", "/fault/clear")
        self.grant()

    def test_refuse_connections_keeps_existing_sockets(self):
        ws = self.grant()
        self.admin("POST", "/fault/refuseConnections")
        self.send(ws, {"cmd": "paired_list", "seq": 3})
        self.recv_cmd(ws, "paired_list")

    def test_unauthorized_rejects_even_known_uuid(self):
        self.admin("POST", "/fault/unauthorized")
        ws = self.ctl()
        self.send(ws, {"cmd": "grantAccess", "uuid": KNOWN, "seq": 1})
        self.assertEqual(self.recv(ws)["resultCode"], 401)
        self.assertClosed(ws)
        self.admin("POST", "/direct-mode?on=1")
        ws = self.ctl()
        self.send(ws, {"cmd": "grantAccess", "uuid": STRANGER, "seq": 1})
        self.assertEqual(self.recv(ws)["resultCode"], 401)
        self.admin("POST", "/fault/clear")
        self.grant(STRANGER)

    def test_slow_replies_delay_replies_only(self):
        self.admin("POST", "/fault/slowReplies?ms=600")
        self.assertEqual(self.state()["slow_replies_ms"], 600)
        ws = self.ctl()
        t0 = time.monotonic()
        self.send(ws, {"cmd": "grantAccess", "uuid": KNOWN, "seq": 1})
        r = self.recv_cmd(ws, "grantAccess")
        self.assertEqual(r["resultCode"], 0)
        self.assertGreaterEqual(time.monotonic() - t0, 0.55)
        # commands are still processed at once
        self.send(ws, {"cmd": "user_control", "enable": True})
        self.send(ws, {"cmd": "move", "power": 50, "angle": 0})
        self.wait_state(lambda s: s["driving"], timeout=0.4)
        self.admin("POST", "/fault/clear")
        t0 = time.monotonic()
        self.send(ws, {"cmd": "paired_list", "seq": 2})
        self.recv_cmd(ws, "paired_list")
        self.assertLess(time.monotonic() - t0, 0.5)

    def test_video_in_use_refuses_first_viewer(self):
        self.admin("POST", "/fault/videoInUse")
        v = self.video()
        self.assertEqual(json.loads(v.recv(timeout=2)), {"cmd": "streaming", "resultCode": 421})
        self.assertClosed(v)
        self.admin("POST", "/fault/clear")
        self.assertIsInstance(self.video().recv(timeout=2), bytes)

    def test_stall_video_stops_frames_without_closing(self):
        v = self.video()
        v.recv(timeout=2)
        self.admin("POST", "/fault/stallVideo")
        time.sleep(0.3)
        while True:   # drain what was already in flight
            try:
                v.recv(timeout=0.05)
            except TimeoutError:
                break
        with self.assertRaises(TimeoutError):
            v.recv(timeout=0.7)
        self.admin("POST", "/fault/clear")
        self.assertIsInstance(v.recv(timeout=2), bytes)

    def test_open_pair_window_fault(self):
        self.admin("POST", "/fault/openPairWindow")
        self.assertTrue(self.state()["pair_window_open"])
        self.grant(STRANGER)
        self.admin("POST", "/fault/clear")
        self.assertFalse(self.state()["pair_window_open"])

    def test_unknown_fault_is_404_and_known_names_are_listed(self):
        r = self.admin("POST", "/fault/nope")
        self.assertEqual(r["_status"], 404)
        self.assertEqual(set(r["known"]), {"dropControl", "stallVideo", "refuseConnections", "unauthorized",
                                           "slowReplies", "videoInUse", "openPairWindow",
                                           "rateLimitConnections"})


class TestAdmin(SimCase):
    def test_state_shape(self):
        s = self.state()
        for k in ("robot", "driving", "in_action", "paired", "clients", "direct_mode", "faults"):
            self.assertIn(k, s)
        self.assertEqual(s["paired"], [{"uuid": KNOWN, "device_name": "paired"}])

    def test_reset_restores_everything(self):
        ws = self.drive_ready()
        self.admin("POST", "/direct-mode?on=1")
        self.grant(STRANGER)
        self.admin("POST", "/provision?key=5")
        self.admin("POST", "/fault/stallVideo")
        self.send(ws, {"cmd": "mode", "mode": 6})
        time.sleep(0.1)
        self.admin("POST", "/reset")
        s = self.state()
        self.assertEqual([p["uuid"] for p in s["paired"]], [KNOWN])
        self.assertFalse(s["direct_mode"])
        self.assertIsNone(s["provision_key"])
        self.assertEqual(s["faults"], [])
        self.assertEqual(s["clients"], [])
        self.assertEqual(s["robot"]["mode"], 2)
        self.assertFalse(s["robot"]["lightsaber"])
        self.assertEqual(self.log(), [])

    def test_admin_is_loopback_only_and_methods_checked(self):
        r = self.admin("GET", "/nothing")
        self.assertEqual(r["_status"], 404)
        r = self.admin("POST", "/state")
        self.assertEqual(r.get("_status", 200) in (404, 405), True)


class TestOptions(unittest.TestCase):
    def test_log_file_and_sigterm_exit(self):
        path = os.path.join(HERE, "_test_log.jsonl")
        if os.path.exists(path):
            os.remove(path)
        proc, ports = launch("--no-beacon", "--log", path)
        try:
            ws = connect("ws://127.0.0.1:%d" % ports["control"], compression=None)
            ws.send(json.dumps({"cmd": "grantAccess", "uuid": KNOWN, "seq": 1}) + "\n")
            ws.recv(timeout=2)
            ws.close()
        finally:
            proc.send_signal(signal.SIGTERM)
            self.assertEqual(proc.wait(5), 0)
            proc.stdout.close()
            proc.stderr.close()
        try:
            with open(path) as f:
                rows = [json.loads(line) for line in f]
            self.assertEqual(rows[0]["cmd"], "grantAccess")
        finally:
            os.remove(path)

    def test_starts_in_direct_mode_with_paired_option(self):
        proc, ports = launch("--no-beacon", "--direct-mode")
        try:
            with urllib.request.urlopen("http://127.0.0.1:%d/state" % ports["admin"]) as r:
                s = json.loads(r.read())
            self.assertTrue(s["direct_mode"])
            self.assertTrue(s["robot"]["ap_mode"])
        finally:
            proc.send_signal(signal.SIGINT)
            proc.wait(5)
            proc.stdout.close()
            proc.stderr.close()


if __name__ == "__main__":
    unittest.main()
