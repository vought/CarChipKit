import SwiftUI
import CarChipKit

/// Edits the CarChip's recording configuration. Nothing is written until the user
/// presses Save and confirms; the device's answer is then read back and checked.
struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var draft: Configuration?
    @State private var confirmSave = false
    @State private var confirmVIN = false

    var body: some View {
        Group {
            if let s = model.snapshot, let draft = Binding($draft) {
                form(snapshot: s, draft: draft)
            } else if model.isBusy {
                ProgressView("Reading the CarChip…")
            } else {
                ContentUnavailableView("Connect the CarChip", systemImage: "cable.connector",
                                       description: Text("Recording settings are read from the device."))
            }
        }
        .navigationTitle("Recording settings")
        .onAppear { resetDraft() }
        .onChange(of: model.snapshot?.configuration) { resetDraft() }
    }

    private func resetDraft() { draft = model.snapshot?.configuration }

    private func form(snapshot s: DeviceSnapshot, draft: Binding<Configuration>) -> some View {
        let changed = draft.wrappedValue != s.configuration
        let problem: String? = {
            do { try draft.wrappedValue.validateChange(from: s.configuration); return nil } catch { return "\(error)" }
        }()

        return Form {
            Section {
                Toggle("Record the vehicle's VIN before each trip", isOn: Binding(
                    get: { s.settings.vinModeEnabled },
                    set: { _ in confirmVIN = true }))
                .disabled(model.isBusy)
                LabeledContent("Status light", value: s.settings.ledEnabled ? "On (shows status)" : "Off")
            } header: { Text("Vehicle") }

            Section {
                ForEach(1..<5) { i in
                    SlotRow(index: i, slot: draft.slots[i], taken: Set(draft.wrappedValue.slots.map(\.pid)))
                }
                LabeledContent("Slot 1", value: "Vehicle speed, every second (always)")
            } header: {
                Text("Parameters recorded while driving")
            } footer: {
                Text("Besides speed, the CarChip records up to four OBD-II parameters. Each reading pauses speed logging while the car answers (about 3–4 s on a 2008 LX570), so frequent parameters leave gaps in speed. For accurate distance and speed bands, keep most parameters at 60 s. Intervals count 5-second rounds of speed samples, so real spacing is longer when readings are slow.")
            }

            Section {
                ForEach(0..<3) { i in
                    Stepper(value: draft.thresholds.speedBandsMPH[i], in: 5...150, step: 5) {
                        LabeledContent("Band \(i + 1)", value: "\(draft.wrappedValue.thresholds.speedBandsMPH[i]) mph")
                    }
                }
            } header: { Text("Speed bands") } footer: {
                Text("Used for the CarChip's speed-band reports.")
            }

            Section {
                thresholdRow("Hard braking", draft.thresholds.hardBraking)
                thresholdRow("Extreme braking", draft.thresholds.extremeBraking)
                thresholdRow("Hard acceleration", draft.thresholds.hardAcceleration)
                thresholdRow("Extreme acceleration", draft.thresholds.extremeAcceleration)
            } header: { Text("Driving events") } footer: {
                Text("The CarChip logs an event when braking or acceleration exceeds these. 1 km/h per second steps.")
            }

            Section {
                if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                HStack {
                    Button("Revert") { resetDraft() }.disabled(!changed || model.isBusy)
                    Spacer()
                    Button("Save to CarChip…") { confirmSave = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(!changed || problem != nil || model.isBusy)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Save these settings to the CarChip?", isPresented: $confirmSave) {
            Button("Save") { Task { await model.writeConfiguration(draft.wrappedValue) } }
        } message: {
            Text("New trips will be recorded with these settings. Logged trips are not erased. The CarChip logs a configuration change, and the settings are read back to check they were stored.")
        }
        .confirmationDialog(s.settings.vinModeEnabled ? "Turn VIN recording off?" : "Turn VIN recording on?",
                            isPresented: $confirmVIN) {
            Button(s.settings.vinModeEnabled ? "Turn off" : "Turn on") {
                Task { await model.setVINMode(!s.settings.vinModeEnabled) }
            }
        } message: {
            Text(WriteCommand.setVINMode(!s.settings.vinModeEnabled).effect)
        }
    }

    private func thresholdRow(_ label: String, _ value: Binding<Double>) -> some View {
        let step = 1000.0 / 3600.0
        return Stepper(value: value, in: 0.5...15, step: step) {
            LabeledContent(label, value: String(format: "%.1f m/s² (%@)", value.wrappedValue, Format.g(value.wrappedValue)))
        }
    }
}

struct SlotRow: View {
    let index: Int
    @Binding var slot: Configuration.Slot
    let taken: Set<UInt8>

    var body: some View {
        HStack {
            Picker("Slot \(index + 1)", selection: $slot.pid) {
                ForEach(Configuration.selectablePIDs, id: \.self) { pid in
                    Text(OBDReading(pid: pid, data: []).name)
                        .tag(pid)
                        .disabled(taken.contains(pid) && pid != slot.pid)
                }
            }
            Picker("Interval", selection: $slot.intervalByte) {
                ForEach(intervalChoices, id: \.self) { b in
                    Text(Format.interval(Configuration.Slot(pid: slot.pid, intervalByte: b).intervalSeconds)).tag(b)
                }
            }
            .labelsHidden()
            .frame(width: 140)
        }
    }

    private var intervalChoices: [UInt8] {
        var c = Configuration.writableIntervalBytes
        if !c.contains(slot.intervalByte) { c.append(slot.intervalByte) }
        return c.sorted()
    }
}
