# Network-level simulated unit (`fake_r2.py`)

A stand-in for the unit on real sockets, for developing and testing the app and the Swift
packages without hardware. Python 3.9, standard library plus `websockets` (15.x). Nothing to install
beyond that. It follows "The simulated unit must behave like this" in `docs/PROTOCOL.md`.
(The file name is fixed by `docs/INTERFACES.md`.)

## Run

    python3 sim/fake_r2.py [--host 127.0.0.1] [--control-port 8887] [--video-port 12121]
                           [--beacon-port 8090] [--beacon-addr 255.255.255.255] [--no-beacon]
                           [--admin-port 8899] [--direct-mode] [--paired UUID ...] [--log FILE]
                           [--silence-timeout-ms 600] [--user-control-timeout-ms 12000]
                           [--pair-window-ms 30000] [--gin-interval-ms 10000]
                           [--beacon-interval-ms 1500] [--action-time-scale 1.0]
                           [--battery 90] [--battery-drain-s 60] [--fps 10]
                           [--advertise-ip IP] [--name NAME] [--uuid UUID]
                           [--no-second-socket-drop]

On start-up, once every port is bound, it prints one line and flushes:

    READY {"control":8887,"video":12121,"beacon":8090,"admin":8899}

Any port may be `0` (a free port is chosen; the READY line reports it). For `--beacon-port 0` the
simulator picks a free UDP port number to send to; a harness that wants to receive beacons should
instead choose a port itself and pass it. SIGINT/SIGTERM shut it down cleanly (exit code 0).

Typical harness use (all on loopback, nothing broadcast):

    python3 sim/fake_r2.py --control-port 0 --video-port 0 --admin-port 0 \
        --beacon-addr 127.0.0.1 --beacon-port <free UDP port you listen on> --silence-timeout-ms 300

## Ports

| Socket | Default | Notes |
|---|---|---|
| control | 8887 | WebSocket, text frames, JSON + `\n`. Bound to `--host` (default 127.0.0.1) |
| video | 12121 | WebSocket, binary JPEG frames, one viewer at a time. Bound to `--host` |
| beacon | 8090 | UDP, sent BY the unit to `--beacon-addr:--beacon-port` every 1.5 s, from source port 55362 (falls back to any free port) |
| admin | 8899 | HTTP, always 127.0.0.1 |

## Behaviour summary

- Unknown uuid in `grantAccess`: accepted and remembered in direct mode (`--direct-mode` or `POST /direct-mode?on=1`)
  or while the pair window is open; otherwise `{"seq":n,"resultCode":401,"cmd":"grantAccess"}` and the socket is closed.
  No uuid: 301 and close. Known uuids (`--paired`, or accepted earlier) always get in.
- Before authentication only `grantAccess` and `paired_list` are answered; `paired_list` gives one `gin` and a close. Everything else is ignored (but logged).
- `user_control` true opens manual control for `--user-control-timeout-ms`; `move` / `head-dir` are ignored while it is lapsed. `user_control` false only releases manual control: it does NOT stop the wheels or the dome (the contract does not say it does, and a simulator that did would hide clients that skip their stop frames). Motion ends only by a power-0 `move` / dir-0 `head-dir` (accepted only while control is on), the silence timeout, or `mode 0`. Likewise a lapse of manual control does not end motion already under way.
- `move` power > 0 means "driving" until `--silence-timeout-ms` pass with no `move`, or a power-0 `move` arrives. Same for the dome with `head-dir`. `driving` in `GET /state` reflects `move` frames only; a travelling built-in action is reported separately as `travelling_in_action`.
- Connection limits that match the real unit: with the `rateLimitConnections` fault on, every other new control connection is refused at once (HTTP 429 on the upgrade; the 1st, 3rd, 5th ... attempt since the fault was switched on, the 2nd, 4th ... accepted; the video socket is not limited). By default a control socket that authenticates with a uuid that already has a live authenticated control socket makes the simulator close the older one ("second socket drops the first"); `--no-second-socket-drop` or `POST /second-socket-drops-first?on=0` turns that off. Unauthenticated sockets and different uuids never drop anything.
- `mode N` sets `robot.mode` and emits a `gin`. Travelling modes (2, 3, 4, 5, 9, 10, 12) mark the unit "in action" (and `travelling_in_action`) until `mode 0` or the mode's duration times `--action-time-scale` (patrol: 30 s). Modes 6, 16, 17, 18 toggle `lightsaber`, `arm`, `lcd_s`, `lcd_l`; 19 / 20 set `projector` 1 / 2 for their duration. `mode 0` sets `robot.mode` 0 and clears action, projector and motion (the only command besides power-0 / dir-0 moves that does).
- `gin` is also sent to every authenticated control socket on any change and every `--gin-interval-ms`. `robot.timestamp` increases with every `gin`.
- Camera: `--fps` frames a second of a generated JPEG test card (192x144 upright, sent as 144x192 pre-rotated so a 90 degree clockwise rotation makes it upright: red marker top-left). A progress bar changes every frame and the horizon ticks pan while the dome turns. Frames are encoded in pure Python; no imaging library is needed. A second viewer gets the text frame `{"cmd":"streaming","resultCode":421}` and is closed.
- Beacon: `{"cmd":"updBroadcast","uuid","ap_mode","name","ip"}`; after `POST /provision` it carries `"key":"N"` and `ap_mode` false.

## Admin API (HTTP, JSON replies)

| Request | Effect |
|---|---|
| `GET /state` | `robot` (state object), `driving`, `dome_driving`, `in_action`, `travelling_in_action`, `second_socket_drops_first`, `action_mode`, `user_control`, `move`, `dome_dir`, `dome_heading`, `direct_mode`, `pair_window_open`, `pair_window_remaining_ms`, `provision_key`, `powered`, `faults` (active names), `slow_replies_ms`, `paired` (`[{uuid, device_name}]`), `clients` (`[{id, socket, uuid, authed, remote}]`), `video_viewers`, `beacon`, `now_ms` |
| `GET /log[?since=N][&socket=control\|video]` | JSON array of every received line: `{n, t_ms, conn, socket, authed, cmd, msg, raw}`. `t_ms` is the simulator's monotonic clock in ms (compare with `now_ms` from `/state`). Malformed lines have `cmd: null`. `--log FILE` also appends the same entries as JSON lines |
| `POST /fault/<name>` | `dropControl` (one-shot: aborts all control sockets), `stallVideo` (stop sending frames, socket stays open), `refuseConnections` (new control and video connections are refused with HTTP 503; existing ones stay), `unauthorized` (every `grantAccess` gets 401), `slowReplies` (`?ms=N`, default 2000; delays command replies, not `gin` frames), `videoInUse` (every video viewer gets the 421 frame), `openPairWindow` (same as `/pair-window`), `rateLimitConnections` (persistent: every other new control connection is refused with HTTP 429; cleared by `/fault/clear`) |
| `POST /fault/clear` | Clears all persistent faults and closes the pair window |
| `POST /pair-window` | Opens the pair window for `--pair-window-ms` (30 s) |
| `POST /provision?key=N` | Simulated QR join: the beacon now carries `key` and `ap_mode` false; leaves direct mode |
| `POST /direct-mode?on=0\|1` | Switches direct mode (`ap_mode` true in state and beacon) |
| `POST /second-socket-drops-first?on=0\|1` | Behaviour switch (default on, `--no-second-socket-drop` starts it off; `/reset` returns to the start-up value; not a fault, so `/fault/clear` leaves it alone) |
| `POST /beacon?on=0\|1` | Beacon off / on |
| `POST /log/clear` | Empties the log |
| `POST /reset` | Closes every socket and returns to the start-up state (paired list from `--paired`, faults, flags, mode 2, empty log, direct mode as started) |

## Tests

    python3 -m unittest sim/test_fake_r2.py     # or, from sim/: python3 -m unittest -v test_fake_r2

About 15 seconds; launches the simulator on free ports with shortened timeouts.

## Fidelity check against the verified Python driver

    python3 sim/fake_r2.py --direct-mode --no-beacon &
    cd <repo root of the Python driver> && python3 r2.py --ip 127.0.0.1 status   # also grant, shake, beep

The driver works unchanged (`status`, `grant`, `shake`, `beep`, and `r2_lib.proto.R2Session`).

## Matching in-process simulator

`Packages/DomeDemo` (`DemoUnit`) behaves identically on these points: `user_control` false leaves motion running; `DemoFault.rateLimitConnections` and `setSecondSocketDropsFirst(_:)` (default on); `isDriving()` is wheel motion from `move` frames only and `isTravellingInAction()` covers built-in travelling actions (until `mode 0` or 30 s for patrol). Both have tests that fail an "unsafe client" that sends `move` 100 and then only `user_control` false.
