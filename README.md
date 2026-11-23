# Dome Pilot

An iPhone and iPad app for driving and playing with the **De Agostini R2-D2 build-up
model** over your own Wi-Fi. Drive it, turn the dome, watch its camera, play its sounds,
run its built-in actions and string them together into sequences.

[Download on the App Store](https://apps.apple.com/app/dome-pilot/id6838233662) ·
[Support and privacy](https://chris-skitch.github.io/dome-pilot/) ·
[Report a problem](https://github.com/chris-skitch/dome-pilot/issues)

<p>
  <img src="docs/appstore/iphone/01-drive.png" width="200" alt="Driving screen">
  <img src="docs/appstore/iphone/02-actions.png" width="200" alt="Actions">
  <img src="docs/appstore/iphone/04-sequences.png" width="200" alt="Sequences">
</p>

## What it does

- Finds the model on your network, or joins its own hotspot, and pairs with it.
- Drives with an on-screen stick or a game controller, with a speed limit and a stop
  button that always works.
- Shows the live camera, and saves photos and videos to your library.
- Plays the model's 19 built-in sounds and runs its actions (arms, lights, displays,
  projectors, patrol, dance).
- Builds and loops sequences of sounds and actions.
- Siri and Shortcuts: "Play Giggle with Dome Pilot", "Check the battery on Artoo in Dome Pilot".
- Battery widget for the Home Screen and Lock Screen, and a Live Activity while connected
  (1.1).
- A pretend model, so the whole app can be tried without one.

Everything stays on your network. There is no account, no server and no tracking.

## Building

You need a Mac with Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
xcodegen generate
open DomePilot.xcodeproj
```

The Xcode project is generated from `project.yml` and isn't checked in. To run on your
own device, change `DEVELOPMENT_TEAM` and the bundle IDs (`me.skitch.domepilot…`) in
`project.yml` to your own, then generate again. The widget needs an App Group, and
faster discovery needs Apple's multicast networking entitlement; without it the app
falls back to sweeping the subnet.

To try it without a model, run the app with the launch arguments `-simulated
-skipOnboarding`, or tap **Try the demo** on the first screen.

## Layout

| Folder | What's in it |
|---|---|
| `App/` | The SwiftUI app: screens, connection handling, Siri intents, UI tests |
| `Widget/` | Battery widget and the connection Live Activity |
| `Packages/DomeProtocol` | The wire format: commands, replies, state frames, catalogue of sounds and actions |
| `Packages/DomeSession` | One control session: pairing, send loops, the stop path, reconnects |
| `Packages/DomeDiscovery` | Finding models: beacon listener, subnet sweep, manual address |
| `Packages/DomeVideo` | The camera stream |
| `Packages/DomeDemo` | The in-process pretend model |
| `Packages/DomeIntegrationTests` | Tests that run the packages together against the pretend model |
| `sim/` | `fake_r2.py`, a pretend model on real sockets, for testing without hardware |
| `docs/` | The protocol, the package interfaces, an app guide and a checklist for testing with a real model |

## Tests

```bash
(cd Packages/DomeSession && swift test)     # each package has its own tests
python3 -m unittest sim/test_fake_r2.py      # the network simulator (needs websockets)
```

The UI tests run from Xcode against the pretend model.

## The protocol

[`docs/PROTOCOL.md`](docs/PROTOCOL.md) describes how the model behaves on the network:
discovery, pairing, commands, state frames and timing. It was worked out for
interoperability and checked against a real model. Each fact is labelled with how sure
we are of it.

**Safety.** The model is a heavy machine on wheels. The app stops the motors whenever
control could be lost (finger lifted, app in the background, connection dropped), never
starts driving on its own, and refuses a short list of debug commands that bypass the
drive path. Please keep those rules if you build on this code; they are listed in the
protocol document.

## Contributing

Issues and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md).

## Licence and trademarks

The code is under the [MIT licence](LICENSE). The Dome Pilot name and app icon are not
covered by it: please don't publish your own build under that name or icon.

R2-D2 and Star Wars are trademarks of Lucasfilm Ltd. De Agostini is a trademark of De
Agostini S.p.A. Dome Pilot is an independent project. It is not affiliated with,
endorsed by or sponsored by Lucasfilm, Disney or De Agostini.
