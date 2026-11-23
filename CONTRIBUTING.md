# Contributing

Thanks for helping. A few things keep this project healthy:

- **Safety first.** Anything that touches driving, the dome or built-in actions must keep
  the rules in [docs/PROTOCOL.md](docs/PROTOCOL.md#safety-rules-for-every-client-in-this-repo):
  stop whenever control could be lost, never drive without a deliberate action, never
  send the debug commands in `ProtocolConstants.forbiddenRawCommands`.
- **Clean code only.** Don't contribute code, artwork, sounds or text taken from the
  maker's app or from anyone else's copyrighted work. Protocol knowledge should come
  from observing the model and testing it.
- **Tests.** Add or update tests in the package you change, and run `swift test` there.
  The pretend model (`Packages/DomeDemo`) and the network simulator (`sim/`) should keep
  behaving like the real model as described in the protocol document.
- **In-app wording.** The app itself refers to "your model" and never uses film or
  franchise names, so it stays clear of App Store trademark rules. Please keep it that way.
- **Licence.** By contributing you agree that your contribution is released under the
  project's MIT licence.

Bug reports are most useful with the app version (shown in Settings), the iOS version,
and what the model's lights were doing.
