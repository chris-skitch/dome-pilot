import SwiftUI
import DomeVideo

/// Why there is no camera picture, in plain words.
enum DriveNoPictureReason: Equatable {
    case cameraOff, notConnected, starting, inUseElsewhere, froze, broken

    static func from(video: VideoState, showCamera: Bool, connected: Bool) -> DriveNoPictureReason {
        guard showCamera else { return .cameraOff }
        guard connected else { return .notConnected }
        switch video {
        case .idle, .connecting, .streaming: return .starting
        case .stalled: return .froze
        case .inUseElsewhere: return .inUseElsewhere
        case .failed: return .broken
        }
    }

    var symbol: String {
        switch self {
        case .cameraOff: "video.slash.fill"
        case .notConnected: "wifi.slash"
        case .starting: "video.fill"
        case .inUseElsewhere: "rectangle.on.rectangle"
        case .froze: "pause.rectangle.fill"
        case .broken: "video.slash.fill"
        }
    }

    var title: String {
        switch self {
        case .cameraOff: String(localized: "Camera is off")
        case .notConnected: String(localized: "No picture right now")
        case .starting: String(localized: "Starting the camera…")
        case .inUseElsewhere: String(localized: "Another phone or tablet is using the camera")
        case .froze: String(localized: "The picture froze")
        case .broken: String(localized: "The camera isn't working right now")
        }
    }

    var message: String {
        switch self {
        case .cameraOff: String(localized: "You can drive by watching your model.")
        case .notConnected: String(localized: "The picture comes back when your model is connected again.")
        case .starting: String(localized: "The picture appears in a moment. You can drive already.")
        case .inUseElsewhere: String(localized: "Your model can show its picture on only one screen. Close the app on the other device, then try again. You can still drive by watching your model.")
        case .froze: String(localized: "Waiting for the picture to come back. You can still drive by watching your model.")
        case .broken: String(localized: "You can still drive by watching your model.")
        }
    }

    /// A shorter line for the compact notice used in landscape.
    var shortMessage: String {
        switch self {
        case .cameraOff: String(localized: "You can drive by watching your model.")
        case .notConnected: String(localized: "The picture comes back when your model reconnects.")
        case .starting: String(localized: "You can drive already.")
        case .inUseElsewhere: String(localized: "Close the app on the other device, then try again.")
        case .froze: String(localized: "Waiting for it to come back. You can still drive by watching your model.")
        case .broken: String(localized: "You can still drive by watching your model.")
        }
    }

    var hasRetry: Bool { self == .inUseElsewhere || self == .broken }
}

/// The model's camera picture, or a calm backdrop that says why there isn't one.
struct DriveCameraView: View {
    let connection: UnitConnection
    let showCamera: Bool
    /// Space at the top and bottom that controls cover, so the backdrop's message sits in the clear.
    var insets = EdgeInsets()
    /// False in landscape, where the reason is shown as a compact notice with the banners.
    var showsMessage = true
    /// Show the whole frame with bars at the sides instead of filling and clipping.
    var fit = false
    /// A gentle lift for the model's dim, flat picture. Display only.
    var boost = false
    let onTurnCameraOn: () -> Void

    var body: some View {
        // Only while the camera says it is streaming (or just froze): a late frame can land
        // after it has reported a problem, and must not hide the explanation.
        if showCamera, let frame = connection.frame,
           connection.video == .streaming || connection.video == .stalled {
            GeometryReader { proxy in
                Image(decorative: frame, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: fit ? .fit : .fill)
                    .brightness(boost ? 0.05 : 0)
                    .contrast(boost ? 1.12 : 1)
                    .saturation(boost ? 1.1 : 1)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
                    .background(Color.black)
            }
            .accessibilityElement()
            .accessibilityLabel(Text("Camera picture from your model"))
            .accessibilityIdentifier("drive.cameraPicture")
        } else {
            DriveBackdrop(reason: DriveNoPictureReason.from(video: connection.video, showCamera: showCamera,
                                                            connected: connection.isConnected),
                          insets: insets,
                          showsMessage: showsMessage,
                          onRetry: { connection.retryCamera() },
                          onTurnCameraOn: onTurnCameraOn)
        }
    }

}

struct DriveBackdrop: View {
    let reason: DriveNoPictureReason
    var insets = EdgeInsets()
    var showsMessage = true
    let onRetry: () -> Void
    let onTurnCameraOn: () -> Void

    var body: some View {
        ZStack {
            LinearGradient(colors: [Theme.navy, Color(red: 0.02, green: 0.06, blue: 0.16)],
                           startPoint: .top, endPoint: .bottom)
            rings
            if showsMessage { message }
        }
        .environment(\.colorScheme, .dark)
    }

    private var message: some View {
            VStack(spacing: 10) {
                if reason == .starting {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                        .frame(height: 40)
                } else {
                    Image(systemName: reason.symbol)
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(height: 40)
                }
                Text(reason.title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                Text(reason.message)
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white.opacity(0.8))
                    .fixedSize(horizontal: false, vertical: true)
                if reason.hasRetry {
                    Button("Try again", action: onRetry)
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.cobalt)
                        .controlSize(.large)
                        .accessibilityIdentifier("drive.cameraRetry")
                } else if reason == .cameraOff {
                    Button("Turn the camera on", action: onTurnCameraOn)
                        .buttonStyle(.bordered)
                        .tint(.white)
                        .controlSize(.large)
                        .accessibilityIdentifier("drive.cameraOn")
                }
            }
            .frame(maxWidth: 380)
            .padding(.horizontal, 24)
            .padding(insets)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("drive.noPicture")
    }

    /// Faint concentric rings: a quiet, designed surface rather than a blank screen.
    private var rings: some View {
        GeometryReader { proxy in
            let side = max(proxy.size.width, proxy.size.height)
            ZStack {
                ForEach(1..<6) { i in
                    Circle()
                        .stroke(.white.opacity(0.05), lineWidth: 1.5)
                        .frame(width: side * CGFloat(i) * 0.22, height: side * CGFloat(i) * 0.22)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .accessibilityHidden(true)
    }
}

/// The camera's state as a compact card that sits with the banners: used in landscape when
/// there is no picture, and in every layout when the picture has frozen.
struct DriveCameraNotice: View {
    let reason: DriveNoPictureReason
    let onRetry: () -> Void
    let onTurnCameraOn: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if reason == .starting {
                ProgressView().frame(width: 28)
            } else {
                Image(systemName: reason.symbol)
                    .font(.title3)
                    .foregroundStyle(Theme.amber)
                    .frame(width: 28)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(reason.title).font(.subheadline.weight(.bold))
                Text(reason.shortMessage).font(.footnote).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if reason.hasRetry {
                Button("Try again", action: onRetry)
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.cobalt)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("drive.cameraRetry")
            } else if reason == .cameraOff {
                Button("Turn on", action: onTurnCameraOn)
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
                    .accessibilityLabel(Text("Turn the camera on"))
                    .accessibilityIdentifier("drive.cameraOn")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(reason == .froze ? "drive.cameraFrozen" : "drive.noPicture")
        .transition(.opacity)
    }
}
