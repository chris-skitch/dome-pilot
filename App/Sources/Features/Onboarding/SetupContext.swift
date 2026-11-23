import Foundation
import Observation
import SwiftUI
import DomeProtocol
import DomeDiscovery

/// A model seen on the network, reduced to what the setup screens need. Hashable so it
/// can travel in the navigation path.
struct SetupFoundModel: Hashable, Sendable {
    var uuid: String?
    var name: String
    var host: String
    var directMode: Bool
    /// Already saved on this device.
    var alreadySaved: Bool

    init(_ unit: DiscoveredUnit, alreadySaved: Bool) {
        uuid = unit.uuid
        // A probe with no name falls back to the address; never show an address as a name.
        name = (unit.name.isEmpty || unit.name == unit.host) ? String(localized: "Your model") : unit.name
        host = unit.host
        directMode = unit.directMode
        self.alreadySaved = alreadySaved
    }
}

/// A model this device has just paired with, not yet saved.
struct SetupPairedModel: Hashable, Sendable {
    var uuid: String
    var name: String
    var host: String
}

/// Where the Wi-Fi (QR code) setup was started from.
enum SetupWiFiOrigin: Hashable, Sendable {
    /// A model that has never been set up.
    case fresh
    /// Just paired in direct mode; it is still making its own network.
    case fromDirect(SetupPairedModel)
    /// A saved model, from the list of models. Its uuid lets the setup recognise it when it
    /// turns up on the home Wi-Fi without announcing itself.
    case savedModel(name: String, uuid: String)

    /// The model the code is meant for, when it is already known.
    var expectedUUID: String? {
        switch self {
        case .fresh: nil
        case .fromDirect(let paired): paired.uuid
        case .savedModel(_, let uuid): uuid
        }
    }

    var modelMayBeInDirectMode: Bool {
        switch self {
        case .fresh: false
        case .fromDirect, .savedModel: true
        }
    }
}

/// The screens of the setup flow, pushed onto a NavigationStack.
enum SetupStep: Hashable {
    case networkPermission
    case finding
    case pairButton(SetupFoundModel)
    case directFound(SetupFoundModel)
    case manualEntry
    case wifiSetup(SetupWiFiOrigin)
    case directRoute
}

/// Shared state for one run of the setup flow: the navigation path, the pairing
/// coordinator and the scanning bracket. Owned by `OnboardingFlow` or `UnitPickerScreen`.
@MainActor
@Observable
final class SetupContext {
    enum Purpose: Equatable {
        case firstRun
        case addAnother
        case pairAgain(SavedUnit)
    }

    var purpose: Purpose
    var path: [SetupStep] = []

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var cachedCoordinator: PairingCoordinator?
    @ObservationIgnored private var isScanning = false

    init(purpose: Purpose) {
        self.purpose = purpose
    }

    func attach(_ model: AppModel) {
        self.model = model
    }

    /// One coordinator per flow, created on first use.
    var coordinator: PairingCoordinator {
        if let cachedCoordinator { return cachedCoordinator }
        guard let model else { preconditionFailure("SetupContext used before attach(_:)") }
        let made = model.makePairingCoordinator()
        cachedCoordinator = made
        return made
    }

    // MARK: Navigation

    func push(_ step: SetupStep) { path.append(step) }

    func pop() {
        if !path.isEmpty { path.removeLast() }
    }

    func popToRoot() {
        path.removeAll()
        endScanning()
    }

    /// Back to the "Looking for your model" screen, or pushes it if it is not in the path.
    func backToFinding() {
        if let index = path.lastIndex(of: .finding) {
            path.removeSubrange((index + 1)...)
        } else {
            path.append(.finding)
        }
    }

    // MARK: Scanning

    func beginScanning() {
        guard !isScanning, let model else { return }
        isScanning = true
        model.startScanning()
    }

    func endScanning() {
        guard isScanning else { return }
        isScanning = false
        model?.stopScanning()
    }

    /// What the finding screen should list.
    func candidates(in model: AppModel) -> [SetupFoundModel] {
        if model.environment.isSimulated, SetupTestHooks.hideFound { return [] }
        let seen: [DiscoveredUnit]
        switch purpose {
        case .pairAgain(let unit): seen = model.discovered.filter { $0.uuid == unit.uuid }
        case .firstRun, .addAnother: seen = model.discovered
        }
        let pairingAgain: Bool = if case .pairAgain = purpose { true } else { false }
        return seen.map { SetupFoundModel($0, alreadySaved: !pairingAgain && model.isPaired($0)) }
    }

    /// Opens the right next step for a model the person picked.
    func choose(_ found: SetupFoundModel) {
        if found.alreadySaved, let uuid = found.uuid {
            finish(SetupPairedModel(uuid: uuid, name: found.name, host: found.host))
            return
        }
        push(found.directMode ? .directFound(found) : .pairButton(found))
    }

    // MARK: Finishing

    /// Saves the paired model and connects to it. `RootView` then shows the main screens.
    func finish(_ paired: SetupPairedModel) {
        guard let model else { return }
        endScanning()
        SetupPairingNeeds.shared.clear(paired.uuid)
        let saved = model.savePairedUnit(uuid: paired.uuid, name: paired.name, host: paired.host)
        model.connect(to: saved)
    }

    /// The uuid to save after a successful registration: the model's own report first,
    /// then what the network told us.
    func pairedModel(from state: RobotState, found: SetupFoundModel?, host: String) -> SetupPairedModel? {
        let reported = state.uuid.flatMap { $0.isEmpty ? nil : $0 }
        let seen = model?.discovered.first { $0.host == host }?.uuid
        guard let uuid = reported ?? found?.uuid ?? seen else { return nil }
        let reportedName = state.name.flatMap { $0.isEmpty ? nil : $0 }
        let name = reportedName ?? found?.name ?? model?.discovered.first { $0.uuid == uuid }?.name
            ?? String(localized: "My model")
        return SetupPairedModel(uuid: uuid, name: name, host: host)
    }
}

/// Routes a navigation step to its screen.
struct SetupStepView: View {
    let step: SetupStep

    var body: some View {
        switch step {
        case .networkPermission: SetupNetworkPermissionScreen()
        case .finding: SetupFindingScreen()
        case .pairButton(let found): SetupPairButtonScreen(found: found)
        case .directFound(let found): SetupDirectFoundScreen(found: found)
        case .manualEntry: SetupManualEntryScreen()
        case .wifiSetup(let origin): SetupWiFiScreen(origin: origin)
        case .directRoute: SetupDirectRouteScreen()
        }
    }
}

/// Launch arguments that let reviewers and UI tests reach states the simulated model
/// cannot produce by itself. Honoured only with `-simulated`.
enum SetupTestHooks {
    private static let arguments = ProcessInfo.processInfo.arguments
    /// The finding screen ignores what it sees, to show the "nothing found" choices.
    static var hideFound: Bool { arguments.contains("-onboardingHideFound") }
    /// The local network permission reads as turned off.
    static var denyNetwork: Bool { arguments.contains("-onboardingDenyNetwork") }
    /// Every saved model is marked as needing pairing again.
    static var needsPairing: Bool { arguments.contains("-onboardingNeedsPairing") }
    /// The list of models does not connect by itself.
    static var noAutoConnect: Bool { arguments.contains("-onboardingNoAutoConnect") }
}
