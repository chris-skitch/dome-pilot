import SwiftUI
import WidgetKit

/// Colours from the app's Theme, repeated here so the extension stands alone.
enum WidgetPalette {
    static let navy = Color(red: 0.043, green: 0.122, blue: 0.294)
    static let deepNavy = Color(red: 0.02, green: 0.07, blue: 0.18)
    static let cobalt = Color(red: 0.118, green: 0.435, blue: 0.851)
    static let amber = Color(red: 1.0, green: 0.69, blue: 0.125)
    static let low = Color(red: 0.95, green: 0.3, blue: 0.3)
    static let good = Color(red: 0.2, green: 0.72, blue: 0.4)

    static func levelColor(isLow: Bool, onCharge: Bool) -> Color {
        if isLow { return low }
        return onCharge ? good : .white
    }
}

// MARK: - Timeline

struct BatteryEntry: TimelineEntry {
    let date: Date
    let snapshot: BatterySnapshot?
}

struct BatteryProvider: TimelineProvider {
    func placeholder(in context: Context) -> BatteryEntry {
        BatteryEntry(date: .now, snapshot: .preview)
    }

    func getSnapshot(in context: Context, completion: @escaping (BatteryEntry) -> Void) {
        let saved = SharedStore.loadSnapshot()
        completion(BatteryEntry(date: .now, snapshot: saved ?? (context.isPreview ? .preview : nil)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BatteryEntry>) -> Void) {
        // The reading only changes when the app is connected, and the app asks WidgetKit
        // to reload then. The extra entries cost no reloads: one where the status light
        // goes grey if the app stops reporting, and one each midnight for a week so "Last
        // seen 15:19" becomes "yesterday", then a weekday, then a date.
        let snapshot = SharedStore.loadSnapshot()
        let now = Date.now
        var dates: [Date] = [now]
        if let snapshot, snapshot.isLive(at: now) { dates.append(snapshot.liveUntil) }
        var midnight = Calendar.current.startOfDay(for: now)
        for _ in 0..<8 {
            midnight = Calendar.current.date(byAdding: .day, value: 1, to: midnight) ?? midnight
            dates.append(midnight)
        }
        let entries = dates.sorted().map { BatteryEntry(date: $0, snapshot: snapshot) }
        completion(Timeline(entries: entries, policy: .never))
    }
}

extension BatterySnapshot {
    static let preview = BatterySnapshot(modelName: "My model", level: 76, charge: .notCharging,
                                         takenAt: .now.addingTimeInterval(-25 * 60))
    static let previewLive = BatterySnapshot(modelName: "Artoo", level: 80, charge: .notCharging,
                                             takenAt: .now, connected: true)
}

// MARK: - Widget

struct BatteryWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: SharedStore.widgetKind, provider: BatteryProvider()) { entry in
            BatteryWidgetView(entry: entry)
        }
        .configurationDisplayName("Model battery")
        .description("Your model's battery, as of the last time Dome Pilot was connected.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct BatteryWidgetView: View {
    let entry: BatteryEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular: circular
            case .accessoryRectangular: rectangular
            case .accessoryInline: inline
            default: small
            }
        }
        .containerBackground(for: .widget) {
            if family == .systemSmall {
                LinearGradient(colors: [WidgetPalette.navy, WidgetPalette.deepNavy],
                               startPoint: .top, endPoint: .bottom)
            } else {
                Color.clear
            }
        }
    }

    // MARK: Home Screen

    @ViewBuilder private var small: some View {
        if let s = entry.snapshot {
            VStack(alignment: .leading, spacing: 4) {
                Text(s.modelName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                Spacer(minLength: 0)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: s.symbolName)
                        .font(.title3)
                        .foregroundStyle(WidgetPalette.levelColor(isLow: s.isLow, onCharge: s.isOnCharge))
                    Text("\(s.level)%")
                        .font(.system(size: 40, weight: .bold, design: .rounded))
                        .foregroundStyle(WidgetPalette.levelColor(isLow: s.isLow, onCharge: s.isOnCharge))
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                StatusLine(snapshot: s, now: entry.date)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "battery.100")
                    .font(.title2)
                    .foregroundStyle(WidgetPalette.amber)
                Spacer(minLength: 0)
                Text("Connect in Dome Pilot to see your model's battery here.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.85))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }


    // MARK: Lock Screen

    @ViewBuilder private var circular: some View {
        if let s = entry.snapshot {
            Gauge(value: Double(s.level), in: 0...100) {
                Image(systemName: s.isOnCharge ? "bolt.fill" : "battery.100")
            } currentValueLabel: {
                Text("\(s.level)")
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .accessibilityLabel(Text("\(s.modelName) battery \(s.level) percent"))
        } else {
            Image(systemName: "battery.100").font(.title2)
        }
    }

    @ViewBuilder private var rectangular: some View {
        if let s = entry.snapshot {
            VStack(alignment: .leading, spacing: 1) {
                Text(s.modelName).font(.headline).lineLimit(1)
                Label("\(s.level)%", systemImage: s.symbolName)
                    .font(.body.weight(.semibold))
                StatusLine(snapshot: s, now: entry.date).font(.caption).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        } else {
            Text("Connect in Dome Pilot to see your model's battery.")
                .font(.caption)
        }
    }

    @ViewBuilder private var inline: some View {
        if let s = entry.snapshot {
            Label("\(s.modelName) \(s.level)%", systemImage: s.symbolName)
        } else {
            Label("Dome Pilot", systemImage: "battery.100")
        }
    }
}

/// A status light and either "Connected" or when the model was last seen.
struct StatusLine: View {
    let snapshot: BatterySnapshot
    let now: Date
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let live = snapshot.isLive(at: now)
        HStack(spacing: 5) {
            // Filled or hollow as well as green or grey, so it still reads when the Lock
            // Screen tints everything one colour.
            Image(systemName: live ? "circle.fill" : "circle")
                .font(.system(size: 7, weight: .bold))
                .foregroundStyle(renderingMode == .fullColor
                                 ? (live ? WidgetPalette.good : Color.white.opacity(0.55))
                                 : Color.primary)
                .accessibilityHidden(true)
            label(live: live)
        }
    }

    private func label(live: Bool) -> Text {
        if live {
            switch snapshot.charge {
            case .charging: return Text("Connected · charging")
            case .full: return Text("Connected · charged")
            case .notCharging: return Text("Connected")
            }
        }
        return Text("Last seen \(Self.lastSeen(snapshot.takenAt, now: now))")
    }

    /// "15:19" today, "yesterday", a weekday within the week, otherwise "2 Dec".
    static func lastSeen(_ date: Date, now: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                           to: calendar.startOfDay(for: now)).day ?? 0
        if days == 1 { return String(localized: "yesterday") }
        if days < 7 { return date.formatted(.dateTime.weekday(.wide)) }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }
}

#Preview(as: .systemSmall) {
    BatteryWidget()
} timeline: {
    BatteryEntry(date: .now, snapshot: .previewLive)
    BatteryEntry(date: .now, snapshot: .preview)
    BatteryEntry(date: .now, snapshot: BatterySnapshot(modelName: "Artoo", level: 14, charge: .notCharging, takenAt: .now))
    BatteryEntry(date: .now, snapshot: nil)
}
