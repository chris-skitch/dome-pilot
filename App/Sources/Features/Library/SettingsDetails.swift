import SwiftUI
import UIKit
import DomeProtocol
import DomeSession

// MARK: - Rename

struct RenameView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let connection: UnitConnection

    @State private var name = ""
    @State private var working = false
    @State private var message: String?

    private static let limit = 16
    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isValid: Bool { (1...Self.limit).contains(trimmed.count) }

    var body: some View {
        Form {
            Section {
                LimitedTextField(placeholder: String(localized: "Name"), text: $name, limit: Self.limit,
                                 isEnabled: !working,
                                 onSubmit: { if isValid { save() } })
                    .frame(minHeight: 28)
                    .onChange(of: name) { message = nil }
                    .accessibilityIdentifier("rename.field")
            } header: {
                Text("Your model's name")
            } footer: {
                if name.count >= Self.limit {
                    Text("\(name.count) of \(Self.limit) letters. That's the longest a name can be.")
                        .accessibilityIdentifier("rename.limitNote")
                } else {
                    Text("\(name.count) of \(Self.limit) letters. This is the name you'll see in the list of models.")
                }
            }
            if let message {
                Section {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.stopRed)
                        .accessibilityIdentifier("rename.error")
                }
            }
            Section {
                Button(action: save) {
                    HStack(spacing: 8) {
                        if working { ProgressView().tint(.white) }
                        Text(working ? "Saving…" : "Save name")
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!isValid || working || !connection.isConnected)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("rename.save")
            } footer: {
                if !connection.isConnected { Text("Connect to your model to change its name.") }
            }
        }
        .navigationTitle("Name")
        .navigationBarTitleDisplayMode(.inline)
        .stopToolbar()
        .onAppear {
            if name.isEmpty { name = connection.robot.name ?? connection.unit.name }
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }

    private func save() {
        guard isValid, !working else { return }
        working = true
        message = nil
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        let newName = trimmed
        Task {
            let ok = await connection.rename(newName)
            working = false
            if ok {
                model.renamed(connection.unit, to: newName)
                dismiss()
            } else {
                message = String(localized: "Your model didn't change its name. Check it's still connected and try again.")
                // The banner on the tab would repeat this; the message here is enough.
                connection.lastError = nil
            }
        }
    }
}

// MARK: - Devices that can control this model

struct DevicesView: View {
    @Environment(AppModel.self) private var model
    let connection: UnitConnection

    private enum Phase {
        case loading
        case loaded([PairedClient])
        case failed
    }

    @State private var phase: Phase = .loading
    @State private var removing: PairedClient?
    @State private var removeFailed = false
    @State private var working = false

    private var thisDevice: String {
        UIDevice.current.userInterfaceIdiom == .pad ? String(localized: "This iPad") : String(localized: "This iPhone")
    }

    var body: some View {
        List {
            Section {
                Text("These phones and tablets are allowed to drive your model. Take off any you no longer use.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            switch phase {
            case .loading:
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Asking your model…")
                    }
                    .accessibilityIdentifier("devices.loading")
                }
            case .failed:
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Couldn't get the list from your model.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.amber)
                        Button("Try again") { Task { await load() } }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("devices.retry")
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("devices.error")
                }
            case .loaded(let clients):
                if clients.isEmpty {
                    Section {
                        Text("No devices are listed.").foregroundStyle(.secondary)
                            .accessibilityIdentifier("devices.empty")
                    }
                } else {
                    Section {
                        ForEach(clients) { client in row(client) }
                    } footer: {
                        Text("Taking a device off only stops that device. It can be added again by pairing it with your model.")
                    }
                }
            }
        }
        .tabBarScrollClearance()
        .navigationTitle("Devices")
        .navigationBarTitleDisplayMode(.inline)
        .stopToolbar()
        .task { await load() }
        .alert(
            removing.map { isThisDevice($0) ? String(localized: "Remove \(thisDevice)?") : String(localized: "Remove “\(displayName($0))”?") } ?? "",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing
        ) { client in
            Button(isThisDevice(client) ? "Remove this device" : "Remove", role: .destructive) {
                remove(client)
            }
            .accessibilityIdentifier("devices.confirmRemove")
            Button("Keep it", role: .cancel) {}
        } message: { client in
            if isThisDevice(client) {
                Text("You'll need to pair again. Dome Pilot will disconnect now, and this device won't be able to control your model until you pair it again.")
            } else {
                Text("That device won't be able to control your model any more.")
            }
        }
        .alert("Couldn't remove it", isPresented: $removeFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your model didn't answer. Try again.")
        }
    }

    private func row(_ client: PairedClient) -> some View {
        let mine = isThisDevice(client)
        return HStack(spacing: 12) {
            Image(systemName: mine ? "iphone" : "person.crop.rectangle")
                .foregroundStyle(Theme.cobalt).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(displayName(client)).font(.headline)
                if mine {
                    Text(thisDevice).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.cobalt)
                }
            }
            Spacer(minLength: 8)
            Button("Remove", role: .destructive) { removing = client }
                .buttonStyle(.bordered)
                .disabled(working)
                .accessibilityLabel("Remove \(displayName(client))")
                .accessibilityIdentifier("devices.remove.\(mine ? "this" : client.uuid)")
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(mine ? "devices.row.this" : "devices.row")
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Remove", role: .destructive) { removing = client }
        }
    }

    private func displayName(_ client: PairedClient) -> String {
        client.deviceName.isEmpty ? String(localized: "Unnamed device") : client.deviceName
    }

    private func isThisDevice(_ client: PairedClient) -> Bool {
        client.uuid == model.identity.uuid
    }

    private func load() async {
        phase = .loading
        let clients = await connection.pairedClients()
        if connection.lastError != nil {
            connection.lastError = nil
            phase = .failed
        } else {
            phase = .loaded(clients)
        }
    }

    private func remove(_ client: PairedClient) {
        working = true
        let mine = isThisDevice(client)
        Task {
            let remaining = await connection.unpair(client)
            working = false
            if connection.lastError != nil {
                connection.lastError = nil
                removeFailed = true
                return
            }
            phase = .loaded(remaining)
            if mine { await model.disconnect() }
        }
    }
}

// MARK: - Help

struct HelpView: View {
    var body: some View {
        List {
            Section("What the lights mean") {
                Text("Your model has two round lights on its dome: one on the front, one on the back.")
                    .font(.subheadline)
                SetupDomePair(light: .off)
                    .padding(.vertical, 4)
            }
            Section("Back light: Wi-Fi") {
                light(colour: SetupLight.green.colour, name: "Green",
                      text: "On your home Wi-Fi. This is the normal way to use it.")
                light(colour: SetupLight.green.colour, name: "Green, flashing quickly",
                      text: "Set to home Wi-Fi but not connected to a network. If it keeps flashing, put it on your Wi-Fi again and check the network is 2.4 GHz.")
                light(colour: SetupLight.yellow.colour, name: "Yellow",
                      text: "Direct mode: your model is making its own Wi-Fi network. Use Connect directly.")
                light(colour: SetupLight.yellow.colour, name: "Yellow, flashing quickly",
                      text: "Switching to direct mode. Wait for it to stay on.")
                light(colour: SetupLight.green.colour, name: "Green or yellow, flashing slowly",
                      text: "Asleep. If it flashes yellow and green in turn, it is listening for a voice command.")
            }
            Section("Front light: what it's doing") {
                light(colour: SetupLight.purple.colour, name: "Purple",
                      text: "Switched on and ready.")
                light(colour: SetupLight.blue.colour, name: "Blue, flashing slowly for about 30 seconds",
                      text: "Pair mode, after you press button 4. Ready to be paired with a new phone or tablet, or to read a Wi-Fi code.")
                light(colour: SetupLight.blue.colour, name: "Quick flashes with two buzzes",
                      text: "It has read the Wi-Fi code and is joining your Wi-Fi.")
                light(colour: Theme.stopRed, name: "Red, flashing slowly",
                      text: "It couldn't join your Wi-Fi. Check the password and that the network is 2.4 GHz, then press button 4 and show the code again.")
                light(colour: Theme.stopRed, name: "Red",
                      text: "Battery below 20%. It is also red for a moment while starting up.")
                light(colour: SetupLight.purple.colour, name: "Purple, flashing slowly",
                      text: "Charging. It turns blue when fully charged.")
            }
            Section("The buttons") {
                Text("The six buttons on the front of the body have no labels. Button 1 is at the top.")
                    .font(.subheadline)
                SetupButtonColumn(highlight: nil)
                tip("1.circle.fill", "Patrol on or off. Your model drives around by itself, so clear the floor first.")
                tip("2.circle.fill", "Utility arms in or out.")
                tip("3.circle.fill", "Prop arm up or down.")
                tip("4.circle.fill", "Pair. Press once: the front light flashes blue for about 30 seconds.")
                tip("5.circle.fill", "Mode. Hold for two seconds to switch between your home Wi-Fi (back light green) and direct mode (back light yellow).")
                tip("6.circle.fill", "Power. Press briefly to switch on or off; hold to force it off. The main power switch is underneath, on the right-hand side as it faces you.")
            }
            Section("If it won't connect") {
                tip("1.circle.fill", "Check your model is switched on: the main power switch underneath, then button 6 if both dome lights are off. Check its battery isn't flat.")
                tip("2.circle.fill", "Check this phone or tablet is on the same Wi-Fi as your model.")
                tip("3.circle.fill", "Your model can only join the older, longer-range kind of Wi-Fi, called 2.4 GHz. If your router makes two networks, use that one.")
                tip("4.circle.fill", "Wait a few seconds and try again. Your model can be slow to answer.")
                tip("5.circle.fill", "Still stuck? Go to Settings, tap Switch model, then choose your model again. You can pair it again from there.")
            }
            Section("Good to know") {
                tip("video.fill", "Only one phone or tablet can use the camera at a time. If the picture won't show, close the app on any other phone or tablet.")
                tip("octagon.fill", "The red Stop button is on every screen. It stops your model straight away.")
                tip("figure.walk", "Anything that makes your model move by itself asks you first to check the floor is clear.")
            }
        }
        .tabBarScrollClearance()
        .accessibilityIdentifier("help.list")
        .navigationTitle("Help")
        .navigationBarTitleDisplayMode(.inline)
        .stopToolbar()
    }

    private func light(colour: Color, name: LocalizedStringKey, text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Circle().fill(colour).frame(width: 18, height: 18).padding(.top, 3)
                .overlay(Circle().strokeBorder(.primary.opacity(0.25), lineWidth: 1).padding(.top, 3))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func tip(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        Label {
            Text(text).font(.subheadline)
        } icon: {
            Image(systemName: symbol).foregroundStyle(Theme.cobalt)
        }
    }
}

// MARK: - About

struct AboutView: View {
    static var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 6) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 40)).foregroundStyle(Theme.cobalt)
                        .accessibilityHidden(true)
                    Text("Dome Pilot").font(.title.bold())
                    Text("Version \(Self.versionText)").font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
            }
            Section {
                Text("Dome Pilot is an independent app. It is not affiliated with, endorsed by or sponsored by the maker of the model kit or the owner of any related brand.")
                    .accessibilityIdentifier("about.independent")
                Text("Dome Pilot collects no data. It talks only to your model, over your own Wi-Fi.")
                    .accessibilityIdentifier("about.privacy")
            }
            Section {
                WebLinkRow(title: "Privacy policy", symbol: "hand.raised", url: AppLinks.privacy,
                           identifier: "about.privacyPolicy")
                WebLinkRow(title: "Guides and help", symbol: "book", url: AppLinks.guides,
                           identifier: "about.guides")
                WebLinkRow(title: "Report a problem or suggest an idea", symbol: "exclamationmark.bubble",
                           url: AppLinks.reportProblem, identifier: "about.reportProblem")
                WebLinkRow(title: "Source code on GitHub", symbol: "chevron.left.forwardslash.chevron.right",
                           url: AppLinks.sourceCode, identifier: "about.sourceCode")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("These open in your browser. Reporting a problem needs a free GitHub account.")
                    Text("Dome Pilot is open source under the MIT licence. The name and icon are not covered.")
                        .accessibilityIdentifier("about.licence")
                }
            }
        }
        .tabBarScrollClearance()
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
        .stopToolbar()
    }
}
