import Foundation
import Photos
import SwiftUI
import UIKit

/// Takes photos and records videos from the model's camera and saves them to the photo
/// library with add-only access. Shared by the driving screen and the controller.
@MainActor
@Observable
final class DriveCaptureCenter {
    static let shared = DriveCaptureCenter()

    /// Set when the person has said no to saving in Photos; the modifier shows the help alert.
    var showPermissionHelp = false
    /// When the current recording started, for the elapsed-time indicator.
    private(set) var recordingStarted: Date?
    private(set) var isBusy = false

    // MARK: Photos

    func takePhoto(from connection: UnitConnection) async {
        guard !isBusy else { return }
        guard let data = connection.snapshotData() else {
            DriveToaster.shared.show(String(localized: "There's no camera picture to save yet."),
                                     symbol: "camera", problem: true)
            return
        }
        isBusy = true
        defer { isBusy = false }
        guard await hasAccess() else {
            showPermissionHelp = true
            return
        }
        do {
            try await DrivePhotoLibrary.savePhoto(data)
            DriveToaster.shared.show(String(localized: "Saved to Photos"), symbol: "checkmark.circle.fill")
        } catch {
            DriveToaster.shared.show(String(localized: "The photo couldn't be saved. Try again."),
                                     symbol: "exclamationmark.triangle.fill", problem: true)
        }
    }

    // MARK: Video

    func toggleRecording(on connection: UnitConnection) async {
        if connection.isRecording {
            await stopRecording(on: connection)
        } else {
            await startRecording(on: connection)
        }
    }

    func startRecording(on connection: UnitConnection) async {
        guard !connection.isRecording, !isBusy else { return }
        guard connection.frame != nil else {
            DriveToaster.shared.show(String(localized: "There's no camera picture to record yet."),
                                     symbol: "video", problem: true)
            return
        }
        // Ask first, so nobody records a minute of video and then learns it can't be kept.
        isBusy = true
        let allowed = await hasAccess()
        isBusy = false
        guard allowed else {
            showPermissionHelp = true
            return
        }
        connection.startRecording()
        // If the connection is shut down before the recording is stopped here, it is still kept.
        connection.recordingSaver = { url in await DriveCaptureCenter.shared.saveVideo(at: url) }
        recordingStarted = Date()
    }

    /// Ends a recording. `save: false` throws it away (used when leaving the screen without saving
    /// is not wanted; by default leaving the screen saves what was recorded).
    func stopRecording(on connection: UnitConnection, save: Bool = true) async {
        guard connection.isRecording else {
            recordingStarted = nil
            return
        }
        recordingStarted = nil
        isBusy = true
        defer { isBusy = false }
        guard let url = await connection.stopRecording(save: save) else {
            if save {
                DriveToaster.shared.show(String(localized: "Nothing was recorded. The camera had no picture."),
                                         symbol: "video.slash", problem: true)
            }
            return
        }
        await saveVideo(at: url)
    }

    /// Saves a finished movie to Photos, says how it went and deletes the temporary file.
    func saveVideo(at url: URL) async {
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            try await DrivePhotoLibrary.saveVideo(at: url)
            DriveToaster.shared.show(String(localized: "Video saved to Photos"), symbol: "checkmark.circle.fill")
        } catch {
            DriveToaster.shared.show(String(localized: "The video couldn't be saved. Try again."),
                                     symbol: "exclamationmark.triangle.fill", problem: true)
        }
    }

    /// Clears the indicator if the recording ended some other way (the connection closed).
    func recordingEndedElsewhere() {
        recordingStarted = nil
    }

    // MARK: Permission

    private func hasAccess() async -> Bool {
        switch PHPhotoLibrary.authorizationStatus(for: .addOnly) {
        case .authorized, .limited:
            return true
        case .notDetermined:
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            return status == .authorized || status == .limited
        default:
            return false
        }
    }

    static func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

/// The photo library calls. Not on the main actor: Photos runs the change block on its own
/// queue, and a block that inherited main-actor isolation would trap there.
enum DrivePhotoLibrary {
    nonisolated static func savePhoto(_ data: Data) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
        }
    }

    nonisolated static func saveVideo(at url: URL) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: nil)
        }
    }
}
