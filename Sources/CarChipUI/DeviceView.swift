import SwiftUI
import UniformTypeIdentifiers
import CarChipKit

struct DeviceView: View {
    @Bindable var model: AppModel
    @State private var confirmClock = false
    @State private var importing = false
    @State private var confirmPrepareClear = false

    var body: some View {
        Form {
            Section {
                availabilityRow
            }

            if let s = model.snapshot {
                Section("This CarChip") {
                    LabeledContent("Model", value: "\(s.identity.modelName ?? "Model") \(s.identity.productNumber)")
                    LabeledContent("Serial number", value: s.clock.serialNumber.description)
                    LabeledContent("Firmware", value: s.configuration.firmwareBytes.map { b in
                        b.count == 3 ? "\(b[0]).\(b[1]).\(b[2])" : "—" } ?? "—")
                    LabeledContent("USB ID", value: s.usbID.description)
                }

                Section("Clock") {
                    LabeledContent("Device time", value: s.clock.deviceNow.description)
                    LabeledContent("Difference from this Mac", value: drift(s))
                    Button("Set clock to this Mac's time…") { confirmClock = true }
                        .disabled(model.isBusy)
                }

                Section("Memory") {
                    let fraction = Double(s.memory.usedBytes) / Double(max(1, s.memory.totalBytes))
                    ProgressView(value: fraction) {
                        Text("\(ByteCountFormatter.string(fromByteCount: Int64(s.memory.usedBytes), countStyle: .memory)) of \(ByteCountFormatter.string(fromByteCount: Int64(s.memory.totalBytes), countStyle: .memory)) used")
                    }
                    .tint(s.memory.isNearlyFull ? .orange : .accentColor)
                    if s.memory.isNearlyFull {
                        Label("The CarChip's memory is \(Int(fraction * 100))% full. Download soon: what it does when full (stop recording or overwrite the oldest trips) isn't known yet.",
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    Button {
                        Task { await model.download() }
                    } label: {
                        Label("Download trips", systemImage: "arrow.down.circle")
                    }
                    .disabled(model.isBusy)
                    Text("Saves everything on the CarChip to \(model.archiveFolder.path). Nothing is erased; the CarChip notes the download in its log.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button(role: .destructive) {
                        confirmPrepareClear = true
                    } label: {
                        Label("Erase CarChip memory…", systemImage: "trash")
                    }
                    .disabled(model.isBusy)
                    Text("Downloads and verifies everything first, then asks again before erasing. The accident log is not erased.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("Downloads") {
                Button { importing = true } label: { Label("Import downloads…", systemImage: "square.and.arrow.down") }
                if model.archives.isEmpty {
                    Text("No downloads in this folder yet.").foregroundStyle(.secondary)
                }
                ForEach(model.archives) { a in
                    LabeledContent(a.download.startedAt.formatted(date: .abbreviated, time: .shortened)) {
                        Text("\(a.trips.count) trip\(a.trips.count == 1 ? "" : "s") · \(a.download.logBuffer?.count ?? 0) bytes")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Device")
        .toolbar {
            Button {
                model.refreshAvailability()
                Task { await model.refreshDevice() }
            } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            .disabled(model.isBusy)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.importArchives(urls) }
        }
        .confirmationDialog("Erase the CarChip's memory?", isPresented: $confirmPrepareClear) {
            Button("Download and verify first") { Task { await model.prepareClear() } }
        } message: {
            Text("First the app downloads everything and checks the saved copy. Nothing is erased until you confirm again.")
        }
        .alert("Erase the CarChip now?", isPresented: Binding(
            get: { model.pendingClear != nil },
            set: { if !$0 && model.pendingClear != nil { model.cancelClear() } })
        ) {
            Button("Erase CarChip", role: .destructive) { model.confirmClear() }
            Button("Cancel", role: .cancel) { model.cancelClear() }
        } message: {
            if let v = model.pendingClear {
                Text("Verified download: \(v.tripCount) trip\(v.tripCount == 1 ? "" : "s"), \(v.logBytes) bytes, saved as \(v.url.lastPathComponent).\n\nErasing removes all trips, events and trouble codes from the CarChip. This can't be undone on the device; the trips stay in this app. Confirm within 10 minutes.")
            }
        }
        .confirmationDialog("Set the CarChip's clock?", isPresented: $confirmClock) {
            Button("Set clock") { Task { await model.setClockToNow() } }
        } message: {
            Text("The CarChip's clock will be set to this Mac's local time. It logs a clock change; no data is erased.")
        }
    }

    @ViewBuilder private var availabilityRow: some View {
        switch model.availability {
        case .available(let id):
            Label("Connected (\(id))", systemImage: "cable.connector").foregroundStyle(.green)
        case .inUse(let owner):
            Label("Plugged in, but in use by \(owner). Disconnect it there first.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        case .none:
            Label("No CarChip connected. Plug it in with its USB cable.", systemImage: "cable.connector.slash")
                .foregroundStyle(.secondary)
        case .unsupported:
            Label("This device can't connect to a CarChip. Trips come from downloads made on a Mac.", systemImage: "info.circle")
                .foregroundStyle(.secondary)
        }
    }

    private func drift(_ s: DeviceSnapshot) -> String {
        let d = ClockCorrection(deviceTime: s.clock.deviceNow, realTime: s.clockReadAt).drift()
        let a = abs(d)
        if a < 60 { return "within a minute" }
        let side = d > 0 ? "behind" : "ahead"
        if a < 86_400 { return String(format: "%.0f min %@", a / 60, side) }
        return String(format: "%.0f days %@", a / 86_400, side)
    }
}
