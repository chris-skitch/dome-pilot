---
title: Battery widget and Live Activity
---

# <img src="images/icons/battery.svg" width="30" height="30" alt="" style="vertical-align: middle"> Battery widget and Live Activity

*New in Dome Pilot 1.1.*

Dome Pilot can show your model's battery outside the app: in a widget on your Home Screen
or Lock Screen, and in a Live Activity on the Lock Screen and in the Dynamic Island while
you're connected.

## The battery widget

<p>
  <img src="screenshots/1.1/widget-connected.png" width="200" alt="Battery widget: Artoo, 80%, a green light and Connected.">
  <img src="screenshots/1.1/widget-lastseen.png" width="200" alt="Battery widget: Artoo, 80%, a grey light and Last seen 20:57.">
</p>

The widget shows your model's name and its battery from the last time Dome Pilot was
connected to it.

- **Green light, "Connected":** Dome Pilot is in touch with your model right now, so the
  number is current.
- **Grey light, "Last seen 20:57":** the app isn't connected, so this is the last reading
  it had. After a day it says "yesterday", then the day of the week, then the date.

The number turns **red** below 20%.

Dome Pilot can only read the battery while it's open and connected, so the widget can't
update while the app is closed. Your model also leaves the Wi-Fi while it's on its
charger, so the widget can't see it charging: after you unplug it, open Dome Pilot to get
a fresh reading.

### Adding it

1. On your Home Screen, touch and hold an empty space until the apps wiggle.
2. Tap **Edit** at the top, then **Add Widget**.
3. Search for **Dome Pilot**, then tap **Add Widget**.

For the Lock Screen, touch and hold the Lock Screen, tap **Customise**, choose the Lock
Screen, then tap the widget area and pick **Dome Pilot**. There are small round, wide and
one-line versions.

## The Live Activity

<p>
  <img src="screenshots/1.1/live-activity-lock.png" width="440" alt="Live Activity on the Lock Screen: a dome, Artoo, Connected and 80%.">
</p>

While Dome Pilot is connected, a Live Activity shows your model's name, battery and
connection on the Lock Screen.

On iPhones with the Dynamic Island, it also appears there when you leave the app:

<p>
  <img src="screenshots/1.1/island-compact.png" width="240" alt="Dynamic Island: a small dome on the left and 80% on the right.">
</p>
<p>
  <img src="screenshots/1.1/island-expanded.png" width="440" alt="Dynamic Island, expanded: Artoo, Connected, 80%.">
</p>

- The **small dome** stands for your model, so it isn't mistaken for your phone's own
  battery. It's white, and red when the battery is low.
- Touch and hold the island to see more.
- When you disconnect in the app, the Live Activity goes away.
- If iOS pauses Dome Pilot in the background, the connection stops. After a couple of
  minutes the Live Activity says "Not connected" and when your model was last seen,
  instead of showing an old number as if it were current.

The first time, your iPhone asks whether to allow Live Activities from Dome Pilot. You can
change this later in **Settings → Dome Pilot → Live Activities**.

## Nothing leaves your network

The widget and the Live Activity get the battery from Dome Pilot on your device. Nothing
is sent anywhere else.
