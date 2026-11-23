import SwiftUI
import DomeProtocol

struct SoundsSection: View {
    @Environment(AppModel.self) private var model
    let connection: UnitConnection
    @State private var query = ""
    @State private var playing: Int?
    @State private var playStarted = Date()
    @State private var playTask: Task<Void, Never>?
    @FocusState private var searchFocused: Bool


    private var matching: [SoundClip] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return SoundClip.all }
        return SoundClip.all.filter { $0.title.localizedCaseInsensitiveContains(text) }
    }

    private var favourites: [SoundClip] {
        let ids = model.settings.favouriteSounds
        return ids.compactMap { id in matching.first { $0.id == id } }
    }

    private var others: [SoundClip] {
        let ids = Set(model.settings.favouriteSounds)
        return matching.filter { !ids.contains($0.id) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if connection.robot.mute == true { mutedNotice }
                searchField
                if matching.isEmpty {
                    ContentUnavailableView("No sounds found", systemImage: "magnifyingglass",
                                           description: Text("Try a different word."))
                        .accessibilityIdentifier("sounds.empty")
                } else {
                    if !favourites.isEmpty {
                        grid(title: "Favourites", clips: favourites)
                    }
                    if !others.isEmpty {
                        grid(title: favourites.isEmpty ? "All sounds" : "Other sounds", clips: others)
                    }
                    if favourites.isEmpty && query.isEmpty {
                        Text("Tap the star on a sound to keep it at the top of this list.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(Theme.spacing)
        }
        .scrollDismissesKeyboard(.interactively)
        .tabBarScrollClearance()
        .accessibilityIdentifier("sounds.list")
    }

    private var mutedNotice: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.slash.fill").foregroundStyle(Theme.amber)
            Text("Your model is muted, so you won't hear these.")
                .font(.subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Unmute") { Task { await connection.setMute(false) } }
                .buttonStyle(.borderedProminent)
                .disabled(!connection.isConnected)
                .accessibilityIdentifier("sounds.unmute")
        }
        .padding(12)
        .background(Theme.amber.opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sounds.mutedNotice")
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search sounds", text: $query)
                .focused($searchFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("sounds.search")
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Clear search")
                .accessibilityIdentifier("sounds.clearSearch")
            }
        }
        .padding(.leading, 12)
        .frame(minHeight: 44)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func grid(title: LocalizedStringKey, clips: [SoundClip]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            TileGrid {
                ForEach(clips) { clip in
                    SoundTile(clip: clip,
                              isPlaying: playing == clip.id,
                              started: playStarted,
                              isFavourite: model.settings.favouriteSounds.contains(clip.id),
                              enabled: connection.isConnected,
                              play: { play(clip) },
                              toggleFavourite: { toggleFavourite(clip) })
                }
            }
        }
    }

    private func play(_ clip: SoundClip) {
        LibraryHaptics.tap(model.settings.haptics)
        searchFocused = false
        Task { await connection.play(clip) }
        playStarted = Date()
        withAnimation(.easeOut(duration: 0.15)) { playing = clip.id }
        playTask?.cancel()
        playTask = Task {
            try? await Task.sleep(for: .seconds(clip.seconds))
            if !Task.isCancelled { withAnimation { playing = nil } }
        }
    }

    private func toggleFavourite(_ clip: SoundClip) {
        if let index = model.settings.favouriteSounds.firstIndex(of: clip.id) {
            model.settings.favouriteSounds.remove(at: index)
        } else {
            model.settings.favouriteSounds.append(clip.id)
        }
    }
}

private struct SoundTile: View {
    let clip: SoundClip
    let isPlaying: Bool
    /// When the playing clip started, for the progress bar.
    let started: Date
    let isFavourite: Bool
    let enabled: Bool
    let play: () -> Void
    let toggleFavourite: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: play) {
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: isPlaying ? "speaker.wave.3.fill" : "speaker.wave.2")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(Theme.cobalt)
                        .frame(height: 30, alignment: .leading)
                        .contentTransition(.symbolEffect(.replace))
                    Text(clip.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if isPlaying {
                        // The whole tile lights up for as long as the clip lasts, with a bar
                        // that fills over that time, so the reaction is visible even with the
                        // sound off or across the room on an iPad.
                        Text("Playing…")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Theme.cobalt)
                        ProgressView(timerInterval: started...started.addingTimeInterval(Double(max(clip.seconds, 1))),
                                     countsDown: false) {
                            EmptyView()
                        } currentValueLabel: {
                            EmptyView()
                        }
                        .tint(Theme.cobalt)
                        .accessibilityHidden(true)
                    } else {
                        Text("\(clip.seconds) sec")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 96, alignment: .leading)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                        .fill(isPlaying ? Theme.cobalt.opacity(0.28) : Theme.card)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                        .strokeBorder(Theme.cobalt, lineWidth: isPlaying ? 3 : 0)
                )
                .scaleEffect(isPlaying ? 1.03 : 1)
                .contentShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            }
            .buttonStyle(.plain)
            .opacity(enabled ? 1 : 0.4)
            .disabled(!enabled)
            .accessibilityLabel(clip.title)
            .accessibilityValue(isPlaying ? Text("Playing") : Text(""))
            .accessibilityHint("Plays this sound on your model")
            .accessibilityIdentifier("sound.play.\(clip.id)")

            Button(action: toggleFavourite) {
                Image(systemName: isFavourite ? "star.fill" : "star")
                    .font(.title3)
                    .foregroundStyle(isFavourite ? Theme.amber : .secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isFavourite ? Text("Remove \(clip.title) from favourites") : Text("Add \(clip.title) to favourites"))
            .accessibilityIdentifier("sound.favourite.\(clip.id)")
        }
    }
}
