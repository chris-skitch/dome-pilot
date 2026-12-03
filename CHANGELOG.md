# Changelog

What changed in each version of Dome Pilot. Dates are when the version reached the App
Store.

## 1.1.0 (not released yet)

### New

- **Battery widget** for the Home Screen and Lock Screen. It shows your model's battery
  from the last time Dome Pilot was connected, with a status light: green "Connected"
  while the app is in touch, grey "Last seen 15:19" after that.
- **Live Activity** while you're connected: your model's name, battery and connection on
  the Lock Screen and in the Dynamic Island, with a small dome so it isn't mistaken for
  the phone's own battery.
- **Faster finding:** the app listens for your model's own announcement on the network,
  so it usually appears straight away. Searching the network and typing an address still
  work as before.
- **More ways to ask Siri:** "Tell Dome Pilot to play Giggle", "Use Dome Pilot to…",
  "Check Artoo's battery in Dome Pilot", and everyday words for sounds and actions, such
  as "laugh" for Giggle or "light show" for the long display.
- **Siri uses your model's name** in its answers: "Artoo's battery is at 92 percent."
- **Open source:** Settings → About links to the code on GitHub and says it's under the
  MIT licence.

### For developers

- Faster finding uses Apple's multicast networking entitlement. A build without it falls
  back to searching the network (see the README).

## 1.0.0 (25 November 2026)

The first release.

- Finds your model on your home Wi-Fi or joins its own network, and pairs with it.
- Drive with an on-screen stick or a game controller, with a speed limit and a Stop
  button that always works.
- Turn the dome, watch the live camera, and save photos and videos.
- All 19 built-in sounds and the built-in actions: arms, lights, displays, projectors,
  patrol and dance.
- Build, loop and share sequences of sounds and actions.
- Siri and Shortcuts: play a sound, run an action or sequence, stop, and check the
  battery.
- A pretend model, so you can try everything without one.
- No account, no ads, no tracking.
