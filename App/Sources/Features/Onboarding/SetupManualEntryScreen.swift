import SwiftUI
import DomeDiscovery

/// "Type its address", for people who know their model's address on the network.
struct SetupManualEntryScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(SetupContext.self) private var context

    @State private var text = ""
    @State private var checking = false
    @State private var error: String?
    @State private var work: Task<Void, Never>?
    @FocusState private var focused: Bool

    var body: some View {
        SetupScaffold {
            SetupHeading(String(localized: "Type your model's address"),
                         detail: String(localized: "It's four numbers with dots between them, like 192.168.1.50. Your Wi-Fi router's app or web page lists it among the connected devices."))
            SetupCard {
                Text("Address").font(.subheadline.weight(.semibold))
                TextField("192.168.1.50", text: $text)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($focused)
                    .onSubmit { check() }
                    .disabled(checking)
                    .padding(12)
                    .background(Theme.background, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityIdentifier("onboarding.addressField")
            }
            if checking {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Checking for your model at that address…")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("onboarding.addressChecking")
            }
            if let error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(Theme.stopRed)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("onboarding.addressError")
            }
        } actions: {
            if checking {
                Button("Cancel") {
                    work?.cancel()
                    checking = false
                }
                .buttonStyle(SecondaryButtonStyle())
                .accessibilityIdentifier("onboarding.addressCancel")
            } else {
                Button("Connect") { check() }
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier("onboarding.addressConnect")
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .setupBackButton {
            work?.cancel()
            context.pop()
        }
        .onAppear { focused = true }
        .onDisappear { work?.cancel() }
    }

    private func check() {
        guard let host = ManualEntry.normalizedHost(text) else {
            error = text.trimmingCharacters(in: .whitespaces).isEmpty
                ? String(localized: "Type the address first.")
                : String(localized: "That doesn't look like an address. It should be four numbers with dots between them, like 192.168.1.50.")
            return
        }
        error = nil
        checking = true
        focused = false
        context.beginScanning()
        work = Task {
            let found = await model.addManualUnit(host: host)
            guard !Task.isCancelled else { return }
            checking = false
            guard let found else {
                error = String(localized: "Nothing answered at \(host). Check the address, that your model is switched on, and that this \(SetupDevice.name) is on the same Wi-Fi.")
                return
            }
            let pairingAgain: Bool = if case .pairAgain = context.purpose { true } else { false }
            context.choose(SetupFoundModel(found, alreadySaved: !pairingAgain && model.isPaired(found)))
        }
    }
}
