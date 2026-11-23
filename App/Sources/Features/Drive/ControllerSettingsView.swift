import SwiftUI
import DomeProtocol

/// Controller status, a live test area, the fixed stick jobs and the button remap list.
/// Settings links here with `NavigationLink { ControllerSettingsView() }`.
struct ControllerSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: ControllerEditTarget?
    @State private var note: String?
    @State private var confirmReset = false

    private var hub: ControllerHub { ControllerHub.shared }

    var body: some View {
        List {
            statusSection
            // What people come here to change goes first; the live diagram after it.
            buttonsSection(title: Text("Main buttons"), actions: ControllerCatalogue.essentials)
            buttonsSection(title: Text("Model actions"), actions: ControllerCatalogue.actions)
            soundsSection
            testSection
            sticksSection
            Section {
                Button("Reset to standard", role: .destructive) { confirmReset = true }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("controller.reset")
            } footer: {
                Text("Puts every button back the way it came. Stop is on B and Menu.")
            }
        }
        .navigationTitle("Game controller")
        .navigationBarTitleDisplayMode(.inline)
        .stopToolbar()
        .safeAreaInset(edge: .top, spacing: 0) {
            // What the last change did, near the top where it is seen whatever the scroll.
            if let note {
                ControllerNoteBanner(text: note) { withAnimation { self.note = nil } }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.35), value: note)
        .sheet(item: $editing) { target in
            ControllerCaptureSheet(target: target) { result in
                apply(result, for: target.action)
            }
        }
        .alert("Put every button back to standard?", isPresented: $confirmReset) {
            Button("Reset to standard", role: .destructive) {
                model.bindings = .standard
                note = String(localized: "All buttons are back to standard.")
            }
            .accessibilityIdentifier("controller.resetConfirm")
            Button("Keep my buttons", role: .cancel) {}
        }
    }

    // MARK: Sections

    private var statusSection: some View {
        // The name AppModel holds (the hub keeps it up to date): nil means no controller.
        let name = model.controllerName
        return Section {
            HStack(spacing: 14) {
                Image(systemName: name == nil ? "gamecontroller" : "gamecontroller.fill")
                    .font(.title2)
                    .foregroundStyle(name == nil ? Color.secondary : Theme.good)
                    .frame(width: 36)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name ?? String(localized: "No controller connected"))
                        .font(.headline)
                    Text(name == nil
                         ? "Turn your controller on and pair it in the Settings app, under Bluetooth. Xbox, PlayStation, Switch Pro and most other controllers work."
                         : "Connected. Try the sticks and buttons below.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("controller.status")
        }
    }

    private var testSection: some View {
        Section {
            VStack(spacing: 16) {
                HStack(spacing: 24) {
                    ControllerStickDot(value: hub.leftStick, title: Text("Left stick"), caption: Text("Drive"))
                    ControllerStickDot(value: CGPoint(x: hub.rightStick.x, y: 0), title: Text("Right stick"),
                                       caption: Text("Dome"))
                }
                .frame(maxWidth: .infinity)
                ControllerButtonGrid(pressed: hub.pressed, symbol: hub.symbol(for:))
            }
            .padding(.vertical, 8)
            .opacity(hub.controllerName == nil ? 0.5 : 1)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("controller.testArea")
        } header: {
            Text("Try it")
        } footer: {
            Text(hub.controllerName == nil
                 ? "Connect a controller to see its sticks and buttons light up here."
                 : "Sticks and buttons light up as you use them. When your model is connected, they drive it too.")
        }
    }

    private var sticksSection: some View {
        Section {
            LabeledContent {
                Text("Drives your model")
            } label: {
                Label("Left stick", systemImage: "l.joystick.fill")
            }
            LabeledContent {
                Text("Turns the dome")
            } label: {
                Label("Right stick, pushed left or right", systemImage: "r.joystick.fill")
            }
        } header: {
            Text("Sticks")
        } footer: {
            Text("The sticks always do these jobs.")
        }
    }

    private func buttonsSection(title: Text, actions: [ControllerAction]) -> some View {
        Section {
            ForEach(actions, id: \.driveCatalogueKey) { action in
                actionRow(action)
            }
        } header: {
            title
        } footer: {
            if actions == ControllerCatalogue.actions {
                Text("Actions that make your model travel ask on screen before they start.")
            }
        }
    }

    private var soundsSection: some View {
        Section {
            ForEach(ControllerCatalogue.boundSounds(in: model.bindings), id: \.driveCatalogueKey) { action in
                actionRow(action)
            }
            Menu {
                ForEach(SoundClip.all) { clip in
                    Button(clip.title) { editing = ControllerEditTarget(action: .sound(clip.id)) }
                }
            } label: {
                Label("Give a sound its own button", systemImage: "plus.circle.fill")
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier("controller.addSound")
        } header: {
            Text("Sounds")
        }
    }

    private func actionRow(_ action: ControllerAction) -> some View {
        let buttons = ControllerBindingEditor.buttons(for: action, in: model.bindings)
        return Button {
            editing = ControllerEditTarget(action: action)
        } label: {
            HStack {
                Text(action.title)
                    .foregroundStyle(.primary)
                Spacer()
                if buttons.isEmpty {
                    Text("No button").foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 6) {
                        ForEach(buttons) { button in
                            ControllerButtonGlyph(button: button, symbol: hub.symbol(for: button))
                        }
                    }
                }
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .tint(.primary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(action.title))
        .accessibilityValue(buttons.isEmpty ? Text("No button")
                            : Text(buttons.map(\.title).joined(separator: ", ")))
        .accessibilityHint(Text("Choose a different button"))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("controller.row.\(ControllerCatalogue.key(action))")
    }

    // MARK: Changes

    private func apply(_ choice: ControllerCaptureSheet.Choice, for action: ControllerAction) {
        let result: ControllerBindingEditor.Result
        switch choice {
        case .button(let button): result = ControllerBindingEditor.assign(action, to: button, in: model.bindings)
        case .none: result = ControllerBindingEditor.clear(action, in: model.bindings)
        }
        if let refusal = result.refusal {
            switch refusal {
            case .lastStopButton(let button):
                note = String(localized: "\(button.title) is the only button for Stop, so it stays as Stop. Give Stop another button first.")
            }
            return
        }
        model.bindings = result.bindings
        switch choice {
        case .button(let button):
            if let displaced = result.displaced {
                note = String(localized: "\(button.title) now does \(action.title). \(displaced.title) no longer has a button.")
            } else {
                note = String(localized: "\(button.title) now does \(action.title).")
            }
        case .none:
            note = String(localized: "\(action.title) no longer has a button.")
        }
    }
}

struct ControllerEditTarget: Identifiable {
    let action: ControllerAction
    var id: String { ControllerCatalogue.key(action) }
}

/// "Press the button you want": listens to the controller, or offers a list when none is connected.
private struct ControllerCaptureSheet: View {
    enum Choice { case button(ControllerButton), none }

    let target: ControllerEditTarget
    let onChoose: (Choice) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model

    private var hub: ControllerHub { ControllerHub.shared }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("For \(target.action.title)")
                        .font(.title3.bold())
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("controller.pickFor")
                }
                if hub.controllerName != nil {
                    Section {
                        VStack(spacing: 12) {
                            Image(systemName: "gamecontroller.fill")
                                .font(.system(size: 44))
                                .foregroundStyle(Theme.cobalt)
                                .symbolEffect(.pulse)
                                .accessibilityHidden(true)
                            Text("Press a button on your controller")
                                .font(.headline)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .accessibilityElement(children: .combine)
                    }
                }
                Section {
                    ForEach(ControllerButton.allCases.filter(hub.hasButton)) { button in
                        Button {
                            choose(.button(button))
                        } label: {
                            HStack {
                                ControllerButtonGlyph(button: button, symbol: hub.symbol(for: button))
                                Text(button.title).foregroundStyle(.primary)
                                Spacer()
                                if let current = model.bindings[button] {
                                    Text(current.title)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        // Ordinary black rows, so they read as tappable while the sheet
                        // also listens for a press (the tint made them look faded).
                        .tint(.primary)
                        .accessibilityIdentifier("controller.pick.\(button.rawValue)")
                    }
                } header: {
                    Text(hub.controllerName == nil ? "Choose a button" : "Or choose from the list")
                } footer: {
                    Text("Each button does one job. Picking a button that already has a job gives it this one instead.")
                }
                if target.action != .emergencyStop {
                    Section {
                        Button("Don't use a button for this", role: .destructive) { choose(.none) }
                            .accessibilityIdentifier("controller.pick.none")
                    }
                }
            }
            .navigationTitle(Text("Choose a button"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                // The sheet covers the screen's own Stop, so it carries one too, at its
                // natural size (it wrapped when squeezed).
                ToolbarItem(placement: .topBarTrailing) {
                    if let connection = model.active {
                        StopButton(compact: true) {
                            ControllerHub.shared.noteStopped()
                            Task { await connection.emergencyStop() }
                        }
                        .fixedSize()
                    }
                }
                .withoutToolbarGlass()
            }
        }
        .onAppear {
            hub.captureHandler = { button in choose(.button(button)) }
        }
        .onDisappear {
            hub.captureHandler = nil
        }
    }

    private func choose(_ choice: Choice) {
        hub.captureHandler = nil
        onChoose(choice)
        dismiss()
    }
}

/// The controller's own glyph for a button when the framework knows it, else its name.
struct ControllerButtonGlyph: View {
    let button: ControllerButton
    let symbol: String?

    var body: some View {
        Group {
            if let symbol {
                Image(systemName: symbol)
                    .font(.title3)
            } else {
                Text(button.title)
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.secondary.opacity(0.18), in: Capsule())
            }
        }
        .accessibilityLabel(Text(button.title))
    }
}

/// The result of the last remap, as a banner at the top of the screen.
private struct ControllerNoteBanner: View {
    let text: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Theme.cobalt)
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("controller.note")
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.bold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel(Text("Dismiss"))
            .accessibilityIdentifier("controller.noteDismiss")
        }
        .padding(.leading, 14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
    }
}

private struct ControllerStickDot: View {
    let value: CGPoint
    let title: Text
    let caption: Text

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().fill(Color.secondary.opacity(0.15))
                Circle().strokeBorder(Color.secondary.opacity(0.4), lineWidth: 1)
                Circle()
                    .fill(hypot(value.x, value.y) > 0.12 ? Theme.cobalt : Color.secondary)
                    .frame(width: 22, height: 22)
                    .offset(x: value.x * 34, y: -value.y * 34)
            }
            .frame(width: 92, height: 92)
            title.font(.subheadline.weight(.semibold))
            caption.font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ControllerButtonGrid: View {
    let pressed: Set<ControllerButton>
    let symbol: (ControllerButton) -> String?

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 8)], spacing: 8) {
            ForEach(ControllerButton.allCases) { button in
                let on = pressed.contains(button)
                VStack(spacing: 2) {
                    if let name = symbol(button) {
                        Image(systemName: name).font(.title3)
                    }
                    // Words as well as the glyph, for people who don't know controller symbols.
                    Text(button.title).font(.caption2.weight(.bold)).lineLimit(2)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 2)
                .frame(maxWidth: .infinity, minHeight: 56)
                .foregroundStyle(on ? Color.white : Color.primary)
                .background(on ? AnyShapeStyle(Theme.cobalt) : AnyShapeStyle(Color.secondary.opacity(0.12)),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(button.title))
                .accessibilityValue(on ? Text("Pressed") : Text(""))
            }
        }
    }
}
