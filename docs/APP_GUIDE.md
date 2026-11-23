# App guide for screen builders

The app is SwiftUI, iOS 17+, iPhone and iPad, portrait and landscape, light and dark.
`App/Sources/Core` is written and builds. Three feature folders are built in parallel,
each by one builder who owns that folder and nothing else:

| Folder | Owner | Entry points that `RootView` already uses (keep these names) |
|---|---|---|
| `App/Sources/Features/Drive` | Drive builder | `DriveScreen` |
| `App/Sources/Features/Onboarding` | Onboarding builder | `OnboardingFlow`, `UnitPickerScreen` |
| `App/Sources/Features/Library` | Library builder | `LibraryScreen`, `SettingsScreen` |

Each folder currently holds a placeholder file defining those views. Replace it.

## Who this is for

Someone who built a large model kit over two years and lost the app that drives it.
They are not a developer. A ten-year-old will also be handed the iPad. The original
app was confusing: separate "manual" and "video" control screens, jargon, a pairing
flow that read like a manual. Ours should be obvious on first use.

Principles:

1. **Say what is happening in plain words.** "Looking for your model…", not "Scanning". Never show a UUID, an IP address (except in manual entry and diagnostics), a result code alone, or the words "session", "socket", "grant", "beacon", "endpoint".
2. **One primary action per screen.** Big, labelled, at the bottom within thumb reach.
3. **The stop button is always visible** whenever the app is connected, in the same corner on every screen, using `StopButton` from Core. It calls `connection.emergencyStop()`.
4. **Never make the person guess the model's state.** Connection, battery and "why did it stop" are always on screen (`ConnectionPill`, `BatteryBadge`, `StopReason.explanation`).
5. **Physical steps get a picture and one sentence each.** Which button, which light, what colour. One step per screen, with a "It didn't work" link that offers the next thing to try.
6. **Ask before the model travels by itself.** Any `ActionMode.movesUnit` action or sequence containing one: a confirmation the first time in a session ("Make sure there's clear floor around your model"), and every time in gentle mode.
7. **Call it "your model"** (or its name). Never "R2-D2", "Droid", "robot", "unit", "Star Wars", "lightsaber", "astromech". These words must not appear in any string, identifier, comment, asset or file name. The saber arm is "Prop arm".
8. **Accessible:** every control has an accessibility label; Dynamic Type must not clip (use `ScrollView` and flexible layouts, no fixed heights for text); tap targets at least 44 pt, 56 pt on the driving screen; VoiceOver order makes sense; colour is never the only signal.
9. Every interactive element has an `accessibilityIdentifier` (lowerCamel, dotted by area: `drive.joystick`, `onboarding.findButton`) — UI tests and reviewers drive the app by these.
10. Text uses `String(localized:)` / SwiftUI `Text("…")` literals. English only for now. Australian/British spelling ("colour").

## Core API (read the sources: they are short)

All in `App/Sources/Core`. Get the model with `@Environment(AppModel.self) private var model`.

**`AppModel`** (`@MainActor @Observable`)
- `units: [SavedUnit]`, `lastUsedUnit`, `forget(_:)`, `savePairedUnit(uuid:name:host:)`
- `discovered: [DiscoveredUnit]`, `startScanning()` / `stopScanning()` (balanced; call from `.task`/`.onDisappear`), `beaconAvailable`, `addManualUnit(host:) async -> DiscoveredUnit?`, `isPaired(_:)`
- `makePairingCoordinator() -> PairingCoordinator` (DomeDiscovery; see `docs/INTERFACES.md`)
- `pendingProvisioningKey: String?` — set it while a Wi-Fi QR code is on screen, clear it after
- `connect(to:)`, `connectDemo()`, `disconnect() async`, `active: UnitConnection?`
- `settings: AppSettings` (speed limit, gentle mode, haptics, favourite sounds, …), `sequences: [SavedSequence]`, `upsert(_:)`, `delete(_:)`, `bindings: ControllerBindings`, `controllerName: String?`
- `identity`, `environment` (`environment.isSimulated`)

**`UnitConnection`** (`@MainActor @Observable`) — the only way screens talk to the model
- State: `connection: ConnectionState`, `isConnected`, `robot: RobotState` (battery, charging, mute, face detection, voice recognition, name, error…), `video: VideoState`, `frame: CGImage?` (upright), `lastStop: StopReason?`, `sequenceStep`, `runningSequenceID`, `actionInProgress`, `isBusyMoving`, `lastError: String?` (show as a banner, then set to nil), `isRecording`
- Driving: `drive(x:y:from:)` (x right, y forward, −1…1), `dome(_:from:)` (−1/0/1), `release(_:)`, `emergencyStop() async`, `stop(for:) async`. `InputSource` is `.touch` or `.controller`. Call these synchronously from gesture and controller callbacks; never wrap them in `Task {}`.
- Actions: `run(_ mode: ActionMode) async`, `play(_ clip: SoundClip) async`, `run(_ sequence: SavedSequence) async`, `cancelSequence() async`
- On the model: `setMute`, `setFaceDetection`, `setVoiceRecognition`, `rename(_:) async -> Bool`, `powerOff()`, `pairedClients()`, `unpair(_:)`
- Camera: `setCameraWanted(_:)` (true while a screen showing the picture is visible; the camera allows one viewer), `retryCamera()`, `snapshotData() -> Data?`, `startRecording()`, `stopRecording() async -> URL?`
- `session.log()` / `session.logEntries()` for the diagnostics screen

**Shared UI** (`Theme.swift`): `Theme` colours and metrics, `PrimaryButtonStyle`, `SecondaryButtonStyle`, `StopButton`, `BatteryBadge`, `ConnectionPill`, `StopReason.explanation`, `ActionMode.title` / `.symbol`, `SoundClip.title`, `ControllerButton.title`, `ControllerAction.title`.

**Models** (`Models.swift`): `SavedUnit`, `SavedSequence`, `ControllerAction`, `ControllerButton`, `ControllerBindings`, `AppSettings`.

If Core is missing something you need, do NOT edit Core. Add what you need inside
your own folder (an extension or a small helper) and list it in your report under
"wanted in Core".

## Safety rules the screens must honour (from PROTOCOL.md)

- Finger up, touch cancelled, view disappearing, controller disconnecting: call `release(.touch)` / `release(.controller)` (or `stop(for: .controllerDisconnected)`). A SwiftUI `DragGesture` does not call `onEnded` when the system cancels the touch: use `@GestureState` (its reset closure fires on cancellation) or a UIKit touch view, and also release in `.onDisappear` and when `scenePhase` leaves `.active`.
- After a stop for any reason, a held stick must not resume: the person lets go and presses again. Core and the session enforce it; do not work around it.
- Nothing that moves the model is sent on appear, on reconnect, or from a deep link without a tap in the current session.

## Running it without hardware

Launch arguments (set in the scheme or pass with `xcrun simctl launch`):

- `-simulated` — every connection goes to an in-process simulated model that behaves like the real one, including refusing unpaired devices. A small amber "Pretend model's buttons" panel floats at the bottom and stands in for the physical mode button, pair button and "show it the QR code". This is how the pairing flow is tested and reviewed.
- `-simulated -skipOnboarding` — start already paired and connected.
- `-resetState` — forget everything saved first.
- "Try the demo" in the app itself (`model.connectDemo()`) needs no arguments and is what App Review will use.

Build (from the repo root, after `xcodegen generate` if you added files):

```
xcodebuild -project DomePilot.xcodeproj -scheme DomePilot \
  -destination 'platform=iOS Simulator,name=<your simulator>' \
  -derivedDataPath build/dd-<your-key> build CODE_SIGNING_ALLOWED=NO
```

Each builder uses its own simulator and its own derived-data folder (named in your
brief) so parallel builds do not collide. `xcodegen generate` rewrites the shared
project file: it is safe to run at any time (it only reflects the files on disk), but
another builder's half-written file can break your build. If the build fails in a
file outside your folder, wait a minute and try again; do not edit it.

## Cross-folder entry points

- Drive owns `ControllerInputModifier` (applied to the main tabs by Core, so a controller works on every tab) and `ControllerSettingsView` (Settings, owned by Library, links to it with `NavigationLink { ControllerSettingsView() }`). Placeholders exist in `Features/Drive/ControllerPlaceholders.swift`; the Drive builder replaces that file.
- `AppModel.current` gives App Intents access to the running model.
- The stop button sits at the top trailing corner of every connected screen (in the navigation bar's trailing slot, or overlaid top-right on the driving screen).
- When `connection.connection == .unauthorized`, the screen offers "Pair again", which calls `model.disconnect()`; the picker then offers pairing for that model.

## UI tests and screenshots

Each builder adds ONE UI test file, `App/UITests/<Area>UITests.swift` (Drive, Onboarding, Library), using launch arguments `-simulated -resetState` (plus `-skipOnboarding` where the test starts connected). Tests find controls by accessibility identifier. Save a PNG of every distinct screen state with a helper like:

```swift
func snap(_ name: String) {
    let dir = RepoPaths.build("screens/<area>")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent("\(name).png"))
}
```

Run only your own tests:

```
xcodebuild test -project DomePilot.xcodeproj -scheme DomePilot \
  -destination 'platform=iOS Simulator,name=<your simulator>' \
  -derivedDataPath build/dd-<your-key> -only-testing:DomePilotUITests/<Area>UITests CODE_SIGNING_ALLOWED=NO
```

Then LOOK at your screenshots (open the PNG files) and fix what looks wrong: clipped
text, overlapping controls, poor contrast, anything unclear. Check portrait and
landscape, and one run in dark mode (`xcrun simctl ui <device> appearance dark`).
