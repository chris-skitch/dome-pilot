import SwiftUI
import UIKit

// MARK: - Device wording

enum SetupDevice {
    /// "iPhone" or "iPad", for sentences like "this iPhone".
    @MainActor static var name: String {
        UIDevice.current.userInterfaceIdiom == .pad ? String(localized: "iPad") : String(localized: "iPhone")
    }
}

// MARK: - Page layout

/// The layout every setup screen uses: scrolling content, with the actions pinned at the
/// bottom within thumb reach. In landscape on a phone the actions follow the content
/// instead, so they never squeeze it.
struct SetupScaffold<Content: View, Actions: View>: View {
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    private var compactHeight: Bool { verticalSizeClass == .compact }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                content
                if compactHeight {
                    VStack(spacing: 12) { actions }
                        .padding(.top, 8)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, compactHeight ? 16 : 24)
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Theme.background.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !compactHeight {
                VStack(spacing: 12) { actions }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 8)
                    .frame(maxWidth: 620)
                    .frame(maxWidth: .infinity)
                    .background(Theme.background.ignoresSafeArea())
                    .overlay(alignment: .top) { Divider() }
            }
        }
    }
}

/// A big heading with an optional line under it.
struct SetupHeading: View {
    let title: String
    var detail: String?

    init(_ title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.title.bold())
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("onboarding.heading")
            if let detail {
                Text(detail)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A rounded card on the grouped background.
struct SetupCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
    }
}

/// A numbered instruction line.
struct SetupNumberedStep: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(.subheadline.bold())
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(Theme.cobalt, in: Circle())
                .accessibilityHidden(true)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Step \(number): \(text)"))
    }
}

/// A line with a tick-style bullet, for "things to check" lists.
struct SetupTip: View {
    let text: String
    var symbol = "checkmark.circle"

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(Theme.cobalt)
                .accessibilityHidden(true)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A large tappable row used for choices ("Connect directly instead").
struct SetupChoiceRow: View {
    let title: String
    let detail: String
    let symbol: String
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.title2)
                    .foregroundStyle(Theme.cobalt)
                    .frame(width: 36)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).foregroundStyle(.primary)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
        .accessibilityHint(Text(detail))
    }
}

/// A plain text button for the "It didn't work" style links.
struct SetupLinkButton: View {
    let title: String
    let identifier: String
    let action: () -> Void

    init(_ title: String, identifier: String, action: @escaping () -> Void) {
        self.title = title
        self.identifier = identifier
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.cobalt)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - Back button

extension View {
    /// Replaces the system back button with one that can step back inside a screen
    /// (from an error to the instructions, say) before leaving it.
    func setupBackButton(_ action: @escaping () -> Void) -> some View {
        navigationBarBackButtonHidden(true)
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: action) {
                        Label("Back", systemImage: "chevron.left")
                            .labelStyle(.titleAndIcon)
                    }
                    .accessibilityIdentifier("onboarding.back")
                }
            }
    }
}

// MARK: - "It didn't work" sheet

struct SetupHelpAction: Identifiable {
    let id: String
    let title: String
    let action: () -> Void
}

/// The "It didn't work" link and the sheet it opens: what to check, then what to try next.
struct SetupHelpLink: View {
    var title = String(localized: "It didn't work")
    let heading: String
    let tips: [String]
    let actions: [SetupHelpAction]
    @State private var shown = false

    var body: some View {
        SetupLinkButton(title, identifier: "onboarding.didntWork") { shown = true }
            .sheet(isPresented: $shown) {
                SetupHelpSheet(heading: heading, tips: tips, actions: actions)
                    .presentationDetents([.medium, .large])
            }
    }
}

private struct SetupHelpSheet: View {
    let heading: String
    let tips: [String]
    let actions: [SetupHelpAction]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(heading)
                        .font(.title2.bold())
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(tips, id: \.self) { SetupTip(text: $0) }
                    }
                    if !actions.isEmpty {
                        Text("Or try this")
                            .font(.headline)
                            .padding(.top, 4)
                        ForEach(actions) { item in
                            Button(item.title) {
                                dismiss()
                                item.action()
                            }
                            .buttonStyle(SecondaryButtonStyle())
                            .accessibilityIdentifier("onboarding.help.\(item.id)")
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: 620, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("onboarding.help.done")
                }
            }
        }
        .accessibilityIdentifier("onboarding.helpSheet")
    }
}

// MARK: - Progress panel

/// A spinner with a sentence, a progress bar over the expected time, and Cancel.
struct SetupWaitingPanel: View {
    let title: String
    let detail: String
    let started: Date
    let expected: TimeInterval

    var body: some View {
        SetupCard {
            HStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                Text(title)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("onboarding.waitingTitle")
            }
            ProgressView(timerInterval: started...started.addingTimeInterval(expected), countsDown: false) {
                EmptyView()
            } currentValueLabel: {
                EmptyView()
            }
            .tint(Theme.cobalt)
            .accessibilityHidden(true)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The error block shown when a step fails: what happened and what to do.
struct SetupProblemView: View {
    let problem: SetupProblem

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 44))
                .foregroundStyle(Theme.amber)
                .accessibilityHidden(true)
            Text(problem.title)
                .font(.title.bold())
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("onboarding.problemTitle")
            Text(problem.message)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("onboarding.problemMessage")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 12)
    }
}

/// The success block (green tick, sentence).
struct SetupSuccessMark: View {
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 52))
                .foregroundStyle(Theme.good)
                .accessibilityHidden(true)
            Text(title)
                .font(.title.bold())
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("onboarding.successTitle")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 12)
    }
}
