import SwiftUI
import CarChipKit

/// The app's main window: device and settings at the top, trips below.
public struct RootView: View {
    @Bindable var model: AppModel
    @State private var selection: Selection? = .device

    enum Selection: Hashable {
        case device, settings, trip(String)
    }

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("CarChip") {
                    Label("Device", systemImage: "cpu").tag(Selection.device)
                    Label("Recording settings", systemImage: "slider.horizontal.3").tag(Selection.settings)
                }
                Section("Trips") {
                    if !model.allTrips.isEmpty {
                        ForEach(Array(model.allTrips.enumerated()), id: \.element.id) { index, entry in
                            TripRow(trip: entry.trip, number: model.allTrips.count - index)
                                .tag(Selection.trip(entry.id))
                        }
                    } else {
                        Text("No trips yet. Download the CarChip after a drive.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        } detail: {
            switch selection {
            case .device, nil:
                DeviceView(model: model)
            case .settings:
                SettingsView(model: model)
            case .trip(let id):
                if let index = model.allTrips.firstIndex(where: { $0.id == id }) {
                    TripDetailView(trip: model.allTrips[index].trip, number: model.allTrips.count - index)
                } else {
                    ContentUnavailableView("Trip not found", systemImage: "car")
                }
            }
        }
        .overlay(alignment: .bottom) { StatusBanner(model: model) }
        .task { await model.refreshDevice() }
    }
}

struct TripRow: View {
    let trip: Trip
    let number: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(trip.start.map { Format.dayTime($0) } ?? "Trip \(number)")
            Text("\(Format.miles(trip.distanceKm)) · \(Format.duration(trip.durationSeconds ?? trip.speeds.count))")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Shows what the device is doing, and the last result or error.
struct StatusBanner: View {
    @Bindable var model: AppModel

    var body: some View {
        Group {
            if let activity = model.activity {
                HStack(spacing: 8) {
                    if let p = model.progress { ProgressView(value: p).frame(width: 120) } else { ProgressView().controlSize(.small) }
                    Text(activity)
                }
            } else if let error = model.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    .onTapGesture { model.lastError = nil }
            } else if let message = model.lastMessage {
                Label(message, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    .onTapGesture { model.lastMessage = nil }
            }
        }
        .font(.callout)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .padding(.bottom, 12)
        .opacity(model.activity == nil && model.lastError == nil && model.lastMessage == nil ? 0 : 1)
        .animation(.default, value: model.activity)
    }
}

enum Format {
    static func dayTime(_ t: DeviceTimestamp) -> String {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.timeZone = TimeZone(identifier: "UTC")   // device time is a wall-clock reading; don't shift it
        return f.string(from: t.floatingDate)
    }

    static func miles(_ km: Double) -> String { String(format: "%.2f mi", km / 1.609344) }
    static func mph(_ kmh: Double) -> String { String(format: "%.0f mph", kmh / 1.609344) }

    static func duration(_ seconds: Int) -> String {
        seconds >= 3600 ? String(format: "%d h %02d min", seconds / 3600, seconds % 3600 / 60)
                        : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    static func g(_ mps2: Double) -> String { String(format: "%.2f g", Configuration.Thresholds.g(mps2)) }

    static func interval(_ seconds: Int) -> String { seconds == 1 ? "every second" : "every \(seconds) s" }
}
