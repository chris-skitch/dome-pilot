# Unit network protocol — the contract

Authoritative for this repo. The Swift types in `Packages/DomeProtocol` implement the
wire format described here; do not re-implement it.

This describes how the model behaves on the network: what it sends, what it accepts and
how it reacts. It was worked out for interoperability, so that owners can control the
model they own from an app of their choice, and checked against a real model. No code,
artwork, sounds or text from the maker's app are used in this project.

Confidence labels: **[verified]** seen on a real model; **[unverified]** expected from
how the maker's app behaves, never exercised by us; **[reported]** from a third party;
**[assumed]**.

## Sockets

| Purpose | Transport | Port | Notes |
|---|---|---|---|
| Control | WebSocket, text frames | 8887 | JSON object + `\n` per message [verified] |
| Camera | WebSocket, binary frames | 12121 | one JPEG per message, one viewer at a time [verified / reported] |
| Discovery | UDP broadcast from the unit | 8090 | every ~1.5 s to 255.255.255.255, source port 55362 [verified] |

Beacon payload:
`{"cmd":"updBroadcast","uuid":"…","ap_mode":false,"name":"…","ip":"…"}`

## Network modes

- **Direct mode**: the unit is its own hotspot, address `192.168.43.1` [verified]. Yellow light. Hotspot name: seen as `R2D2-Router R2D2-678` on a real unit [verified]; the maker's instructions spell it `R2-D2-Router R2-D2-xxx` and give the password `00000000` [unverified]. The spelling is unresolved: try both prefixes (`ProtocolConstants.directModeSSIDPrefixes`) and fall back to asking the person to join it in Settings. In this mode the unit accepts a new client identity [verified].
- **Local mode**: the unit is a client on home Wi-Fi (2.4 GHz only). Green light. Day-to-day use.
- The mode button (button 5, hold 2 s) toggles the mode. The unit restarts its network when switched.
- **Pair window**: in local mode, pressing the pair button (button 4) makes the blue light flash fast for about 30 s. During that window the unit reads a Wi-Fi QR code with its camera and is expected to accept a new client identity [unverified].

## Getting a unit onto home Wi-Fi: QR provisioning

This is how the maker's app sets up local mode. The `getWifiList` and `connectWifi`
commands also exist but the maker's app doesn't use them, so the firmware may not
implement them; treat them as an optional fallback only.

1. The person enters the home network name and password. The password must be empty or at least 8 characters; the network must be 2.4 GHz.
2. The app shows a QR code of the text `<ssid>/a/<password>/a/<key>`, where `<key>` is a random integer 0–998 as plain decimal (`Provisioning.qrPayload`, `Provisioning.makeKey`).
3. The person presses the pair button and holds the QR code in front of the unit's camera while the blue light flashes.
4. The unit joins the network and its beacon then carries `"key": "<key>"` and `"ap_mode": false`.
5. The app waits for a beacon whose `key` matches, connects to that address and sends `grantAccess`, which succeeds [verified].

Direct-mode pairing (join the hotspot, `grantAccess` at `192.168.43.1`) is the other
route and is the one we verified on hardware. The app offers both.

## Identity and pairing

- The client generates one UUID per install and sends it in `grantAccess` at the start of every control session.
- In direct mode an unknown UUID is accepted and added to the unit's paired list [verified]. In local mode an unknown UUID gets `resultCode: 401` and the socket is closed [verified].
- The unit holds several paired clients at once; two can be connected simultaneously, last motion command wins [verified].
- A successful `grantAccess` reply carries the state object: `{"seq":1,"resultCode":0,"cmd":"grantAccess","robot":{…}}`.

## Commands

All on the control socket. We send an incrementing integer `seq` on every command
except `move` and `head-dir`; replies echo it. (The maker's app sends `seq` only on
the ten commands that are answered, and sends `user_control`, `mode` and `play_sound`
without it. An earlier Python driver sent `seq` on those three and worked [verified], so
either is accepted.) Only these are ever answered: `grantAccess`, `getWifiList`,
`connectWifi`, `mute`, `power`, `face_detection`, `voice_recognition`, `change_name`,
`paired_list`, `unpair`.

`seq` rules for our clients: one counter for the life of the session object, starting
at 1, never reset on reconnect. Match a reply on both `cmd` and `seq`. Pending
requests fail when the socket drops. Default reply timeout 10 s; 30 s for `connectWifi`.

| Command | Fields | Reply | Confidence |
|---|---|---|---|
| `grantAccess` | `uuid`, `device_name` | `resultCode`, `robot` | verified |
| `user_control` | `enable` | none | verified |
| `move` | `power` 0–100, `angle` | none. **No `seq`** | verified |
| `head-dir` | `dir` -1/0/1 | none. **No `seq`** | verified |
| `mode` | `mode` (see ActionMode) | a `gin` frame follows | verified |
| `mode` 0 | `mode: 0` | **stops the action in progress** (patrol, dance, a sequence). The maker's app's stop button sends this | unverified |
| `play_sound` | `sound_id` 0–18, `interrupt` 1 | none | verified |
| `mute`, `face_detection`, `voice_recognition` | `enable` | `resultCode` | unverified |
| `power` | `enable: false` | `resultCode`; unit powers off | unverified |
| `change_name` | `new_name` (1–16 characters) | `resultCode` | unverified |
| `connectWifi` | `ssid`, `wifi_pw` | `resultCode`; long timeout | unverified |
| `paired_list` | — | unauthenticated: a `gin` frame then the unit closes the socket [verified]. Authenticated: `{"cmd":"paired_list","seq":n,"resultCode":0,"clients":[{"uuid":"…","device_name":"…"}]}` [unverified] |
| `unpair` | `uuid` or JSON null | same shape as `paired_list` with the updated list. **`uuid: null` removes every client, including us** | unverified |
| `getWifiList` | — | `{"cmd":"getWifiList","seq":n,"resultCode":0,"currentSSID":"…","wifi_list":[{"ssid":"…","rssi":-55}]}` | unverified; not used by the maker's app |

Never send: `reset_mcu`, `d-head-power`, `d-leg-power`, `move-head`, `head-shift`
(debug commands) or `reset-wdt` (third-party report). See
`ProtocolConstants.forbiddenRawCommands`.

Result codes: 0 OK; 301 no UUID from client; 401 unauthorized; 410 unsupported
network; 411 not authorized, unit must be in connection mode; 412 invalid password;
414 network not found; 421 and 423 camera in use by another viewer.

Projector rule, as the maker's app does it: send a projector mode only when
`robot.projector` is 0. If voice recognition is on, turn it off first and back on 10 s
later.

`robot.mode` in a state frame may not equal the mode id that was commanded (the
maker's app treats `mode == 4` as "patrolling"). Do not use it to decide whether an
action finished; use the duration table.

`move` angle: 0 forward, 90 right, 180 back, -90 left. The Python driver sent
-180…180 and drove correctly [verified]. Whether 0…359 is also accepted is unknown.

The maker's app's own buttons only ever sent angles 0, 90, 180 and -90 at power 100.
Proportional power and in-between angles are from an earlier Python driver [verified].

Typed decoders for the reply shapes are in DomeProtocol: `CommandResponse.pairedClients`,
`.wifiList`, `.currentSSID`. If you learn something new, check it on a real model
and add it here with its confidence label.

## State frames

The unit sends `{"cmd":"gin","robot":{…}}` after many commands and when something
changes. Fields are modelled by `RobotState`. `error` is `"NO ERROR"` when healthy.
`robot.timestamp` increases; drop a state frame whose timestamp is older than the one
already held (the maker's app does). `version` may be absent: unverified.
`charging`: 0 no, 1 charging, 2 full. After power-on the unit sits in mode 2.

## Timing rules (these are safety-relevant)

| Rule | Value | Why |
|---|---|---|
| Re-send `move` while a direction is held | every 300 ms, unconditionally, no de-duplication | the motor board stops on silence; de-duplicating caused a 2 s on / 1 s off stutter [verified] |
| On release | send `move` power 0 once, then stay silent | |
| Re-send `head-dir` while the dome turns | every 200 ms | same reason [verified] |
| On dome release | send `dir: 0` once | otherwise the dome keeps drifting [verified] |
| `user_control: true` | on connect, then every 3 s unconditionally | control lapses ~12 s after the last one [verified 3 s cadence / reported 12 s] |
| WebSocket ping | every 4 s, one at a time; treat 20 s without a pong as dead | the maker's app does this [unverified]; that the unit itself resets silent sockets is [assumed] |
| Unit stops on silence | within roughly 0.6–2 s of the last `move` [assumed] | never rely on it when a stop can be sent |
| After `grantAccess` succeeds | send `user_control: true` and `head-dir` 0 | matches the maker's app [verified] |

## Quirks

- One unauthenticated query per socket, then the unit closes it [verified].
- New connections are rate-limited over Wi-Fi; roughly one in two attempts succeeds at 5 s spacing. Retry with backoff; never hammer [verified].
- Opening a second control socket from the same client can drop the first [verified]. One control socket per app instance.
- Camera frames arrive rotated; rotate 90° clockwise for display [verified].
- Camera socket: the client sends nothing on it, ever. Binary frames are JPEGs. A second viewer is refused with a TEXT frame on the video socket, `{"cmd":"streaming","resultCode":421}` (423 means the same) [unverified]; `InboundMessage.parse` returns `.streamingRefused`. Whether the unit then closes the socket is unknown, so the client closes it and does not auto-reconnect.
- Sequences: a list of steps, each a `mode` or `play_sound` followed by a wait that is never shorter than the action's own duration [unverified]. Durations are in `ActionMode.defaultDuration` and `SoundClip.seconds`; the step type is `SequenceStep`. A sequence may loop. Stopping one sends `mode` 0.
- The unit's address can change (DHCP). When a beacon shows the same uuid at a new address, reconnect there [unverified].
- Another paired client (the maker's app on someone's phone) can still drive the unit. Our stop only ends our own commands.

## Safety rules for every client in this repo

1. Any event that takes control away from the person stops the motors: finger or stick released, touch cancelled by the system, controller disconnected, the app's scene becoming inactive or going to the background (this includes Control Centre, a notification pull-down, an incoming call, iPad Slide Over), control socket lost, camera feed stalled while driving, session ended.
2. "Stops the motors" means, in this order: cancel the send loops and wait for them to finish, so that no in-flight `move` can follow the stop; cancel any running sequence; then, if the socket is up, send `move` power 0, `head-dir` 0 and, when a built-in action or sequence was started in this session and may still be running, `mode` 0. If the socket is down the unit stops by itself [assumed]; never rely on that when a stop could have been sent. The emergency stop always sends all three.
2a. Stick input is latest-value-wins. A "released" value must never be overtaken by an older "held" value: input is written to a `LatestValue` box synchronously and read by the send loop, never queued through `Task { await … }` hops.
2b. On-screen controls and a game controller can both drive. Whichever moved most recently owns the stick; when it releases, the result is "released", not a fall-back to the other.
3. After a reconnect, never resume a held direction. The person must release and press again.
4. No command that makes the unit travel is ever sent automatically (on launch, on reconnect, from a notification) without a deliberate action by the person in that session.
5. A speed limit, when set, is applied in one place (`DriveMath.move`) and cannot be bypassed by a controller. `RobotSession.send` refuses `move` and `head-dir` (including as raw commands) and the never-send list; driving goes through the drive API only.
6. Built-in actions that make the unit travel (`ActionMode.movesUnit`) and sequences containing them run only from a deliberate tap in the current session, and the stop button is on screen for as long as they run.

## The simulated unit must behave like this

Both `sim/fake_r2.py` (network level) and the in-process demo unit follow these
rules, so tests against either are meaningful:

- beacon every 1.5 s (network simulator only)
- pairing list persisted for the life of the process; an unknown UUID is accepted in direct mode or while the pair window is open, otherwise the reply is `{"seq":n,"resultCode":401,"cmd":"grantAccess"}` and the socket is closed
- pair window: opened by an admin call / `DemoFault.openPairWindow`, stays open 30 s
- simulated QR join: an admin call gives the unit a key; its beacon then carries `key` and `ap_mode` false
- unauthenticated `paired_list` → one `gin`, then close
- authenticated `paired_list`, `unpair` and `getWifiList` reply in the shapes given above; `unpair` with null clears the list
- other authenticated commands as in the table; unknown commands ignored
- `mode` 0 clears any action in progress and the motion state
- `robot.timestamp` increases with every `gin`
- motion model: a `move` with power > 0 marks the unit as driving until the silence timeout (default 600 ms, configurable) passes with no `move`, or a power-0 `move` arrives; same for the dome with `head-dir`. A travelling `mode` marks the unit as "in action" for that mode's duration or until `mode` 0
- manual control lapses 12 s after the last `user_control: true`; `move` and `head-dir` are ignored while lapsed
- `mode` changes `robot.mode` and toggles the matching peripheral flag, then emits `gin`
- battery drains slowly; `gin` emitted every 10 s and on change
- camera: 10 frames a second of a generated JPEG test card, pre-rotated the way the real unit sends it (so that rotating 90° clockwise makes it upright); a second viewer gets the text frame `{"cmd":"streaming","resultCode":421}` and is then closed
- switchable faults for tests, with the same names in both simulators: `dropControl`, `stallVideo`, `refuseConnections`, `unauthorized`, `slowReplies`, `videoInUse`, `openPairWindow`
- every received command is appended to an inspectable log with a timestamp

## Measured on a real unit (22 November 2026, firmware version 15)

First contact with real hardware. These override anything above marked unverified.

- **Ping flood.** The unit sends about 11 000 empty WebSocket pings a second on every control connection, before and after `grantAccess`. It closes a connection after about 7.5 s if it has received no pong. One pong a second keeps it open indefinitely. `URLSessionWebSocketTask` cannot cope (it answers every ping and loses replies), so `WebSocketTransport` frames WebSocket itself and pongs at most once a second.
- **State push.** The unit sends `{"robot":{…},"cmd":"gin"}` to every connection, paired or not, once on `grantAccess` and then every 5 s. It does not answer `paired_list` from an unpaired client; the probe works only because it waits for the next push (so its wait must exceed 5 s).
- **`ap_mode` in direct mode.** The unit answered at 192.168.43.1 with `ap_mode` false. Treat that address as direct mode whatever the flag says.
- **QR provisioning works** as described. The unit must be in home Wi-Fi mode (green rear light) with the pair window open. On reading the code it buzzes twice and the front light flashes blue to red twice. Its beacon then carries the key.
- **Wi-Fi.** It joined a combined 2.4/5 GHz network once and then dropped off and could not rejoin (rear light flashing green). On a 2.4 GHz-only network it stayed. Flashing green rear light = trying to join.
- **Pairing.** In the pair window `grantAccess` from a new UUID returns `resultCode` 0 with `robot`. Outside it: `{"seq":1,"resultCode":401,"cmd":"grantAccess"}` then close code 1000, within about 0.15 s.
- **Lights and sounds.** Two round status displays on the dome. Rear: green = home Wi-Fi, yellow = direct, fast-flashing green = home Wi-Fi mode with no network. Front: purple = switched on and ready (not "a client is connected", as first guessed), flashing blue about 30 s = pair mode, red = battery under 20%, slow-flashing red = failed to join Wi-Fi, slow-flashing purple = charging. The unit whistles when a paired client connects. Source for the meanings: the kit's user guide, page 22. The guide's chart says pair mode flashes red; the real unit flashes blue, as the guide's own text says.
- **Buttons.** Six unlabelled buttons in a column on the front of the body, 1 at the top: 1 patrol, 2 arms, 3 prop arm, 4 pair, 5 mode (hold 2 s), 6 power (short press on/off, long press force off). Main power switch underneath, right-hand side.
- **Beacon** as documented: `{"cmd":"updBroadcast","uuid":…,"key":"938","ap_mode":false,"name":"R2D2-678","ip":…}` on UDP 8090.

- **Direct-mode network name:** `R2D2-Router <model name>`, seen as `R2D2-Router R2D2-678` (no hyphen in R2D2, a space before the name). The `R2D2-Router` prefix the app tries first is the right one. Renaming the model may change it.

Still unknown: how long the wheels turn after the link drops, minimum drive power.
