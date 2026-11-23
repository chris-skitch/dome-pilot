# First test with the real model

Everything in the app so far has been proven against a simulated model only. This is
the order to check it against the real one. Allow about 30 minutes. Stop at the first
step that fails and note what you saw; later steps depend on earlier ones.

## Before you start

- Put the model on a stand or upturned box so the drive wheels are **off the floor**
  for steps 1 to 6. Keep it away from stairs and table edges for the rest.
- Charge it, or leave it on its charger for the stationary steps.
- Install the app on the iPhone from Xcode (see the morning report for the signing step).
- iPhone on the same Wi-Fi as the model, or be ready to join the model's own network.

## 1. Finding and pairing (wheels off the floor)

| # | Do this | Expect | If not |
|---|---|---|---|
| 1.1 | Open the app, tap **Find my model**, allow the local network prompt | The model appears within about 15 seconds | Note whether "Type its address" works. The quick discovery method needs a permission from Apple (multicast) that has not been requested yet, so on a real iPhone the slower network sweep is the expected path |
| 1.2 | Press the pair button (4) on the model when asked | Blue light flashes; the app says it is connected | Note the exact message. This tells us whether the 30-second pair window accepts a new device as the notes say |
| 1.3 | Close and reopen the app | It reconnects by itself without pairing | |
| 1.4 | Mode button (5) to direct mode (yellow light), then **Connect directly instead** | iOS offers to join the model's network, then the app connects | Write down the exact network name shown in iOS Wi-Fi settings: two spellings exist in the notes ("R2D2-Router …" seen, a hyphenated one in the vendor text) |
| 1.5 | From direct mode, **Put it on my home Wi-Fi**, show the QR code to the camera | The model joins home Wi-Fi and the app finds it again | Note how far from the camera the code had to be and how long it took |

## 2. Stationary functions (wheels off the floor)

| # | Do this | Expect |
|---|---|---|
| 2.1 | Actions tab: play three sounds | Each plays; note any whose name does not suit the sound |
| 2.2 | Front light, Back light, Short display, Long display, Projector 1 and 2, Utility arm, Prop arm, Shake head | Each does what its name says. Note any that are mislabelled or do nothing |
| 2.3 | Settings: Mute on, play a sound, Mute off | Silent, then audible |
| 2.4 | Settings: rename the model, then check the name after reopening the app | Name sticks |
| 2.5 | Settings: Devices | This iPhone is listed. Old phones can be removed |
| 2.6 | Drive tab | Camera picture appears, upright, within a few seconds. Photo and video save to Photos |
| 2.7 | Battery | The badge shows a believable percentage and a charging mark on the charger |

## 3. Stop behaviour (wheels still off the floor)

These are the checks that matter most. Watch the wheels.

| # | Do this | Expect |
|---|---|---|
| 3.1 | Hold the joystick forward, then lift your finger | Wheels stop within about half a second |
| 3.2 | Hold forward, press **Stop** with the other hand | Wheels stop; they do not restart until you lift and press again |
| 3.3 | Hold forward, swipe down Control Centre | Wheels stop |
| 3.4 | Hold forward, press the iPhone side button to lock it | Wheels stop |
| 3.5 | Hold forward, turn the iPhone's Wi-Fi off | **Time how long the wheels keep turning.** The app cannot send a stop once the link is gone, so this measures the model's own cut-off. This number is not known yet and decides how cautious the app has to be |
| 3.6 | Start **Patrol** or **Dance**, press **Stop** | The action ends straight away |
| 3.7 | Start Patrol, turn Wi-Fi off for 5 seconds, turn it back on | When the app reconnects, the action is cancelled before anything else happens |
| 3.8 | Lowest speed setting, push the joystick slightly | Note whether the wheels turn at all at the lowest setting (minimum power is unknown) |

## 4. On the floor

Only if section 3 passed. Clear two metres around the model.

| # | Do this | Expect |
|---|---|---|
| 4.1 | Gentle mode on. Drive forward, back, turn left and right | Directions match the joystick. If left and right or forward and back are swapped, note which |
| 4.2 | Dome left and right | Dome turns the way the arrow points and stops on release |
| 4.3 | Turn around, Turn left, Turn right, Go forward, Circle | Each asks about clear floor first (every time in gentle mode) and does what it says |
| 4.4 | Build and run a three-step sequence | Steps run in order; Stop ends it |
| 4.5 | Pair a game controller with the iPhone. Left stick drives, right stick turns the dome, B stops | As described. Switch the controller off while holding the stick: the model stops |
| 4.6 | Walk the iPhone out of Wi-Fi range while driving slowly toward open floor | Model stops; the app says the connection dropped and reconnects when you return |

## 5. What to send back

- The network name from 1.4.
- The time from 3.5.
- Anything in 2.2 that was mislabelled.
- Settings → Help → Diagnostics → Share, if anything failed. It contains the messages
  exchanged with the model and no personal data beyond the model's name and address.
