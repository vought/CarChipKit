import SwiftUI
import Charts
import CarChipKit

struct TripDetailView: View {
    let trip: Trip
    let number: Int

    private var bandThresholds: [Int] { trip.configuration?.thresholds.speedBandsMPH ?? [45, 60, 75] }
    private static let bandColors: [Color] = [.green, .blue, .orange, .red]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                tiles
                chartSection("Speed", subtitle: speedSubtitle) { speedChart }
                chartSection("Time in speed bands", subtitle: "Bands from the CarChip's settings for this trip: \(bandThresholds.map(String.init).joined(separator: " / ")) mph") {
                    bandChart
                }
                if !trip.readings(.engineRPM).isEmpty {
                    chartSection("Engine speed", subtitle: "RPM") {
                        pointChart(trip.readings(.engineRPM), unit: "rpm", color: .orange)
                    }
                }
                if !trip.readings(.engineLoad).isEmpty {
                    chartSection("Engine load", subtitle: "%") {
                        pointChart(trip.readings(.engineLoad), unit: "%", color: .purple)
                    }
                }
                if !trip.readings(.coolantTemperature).isEmpty || !trip.readings(.intakeAirTemperature).isEmpty {
                    chartSection("Engine warm-up", subtitle: "Coolant and intake air, °F") { temperatureChart }
                }
                if trip.obdGapSeconds > 1.5 {
                    Text(String(format: "Speed sampling paused about %.1f s for each OBD query on this trip; the gaps are filled by interpolation. Recording fewer parameters, or less often, gives more continuous speed.", trip.obdGapSeconds))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(24)
            .frame(maxWidth: 900, alignment: .leading)
        }
        .navigationTitle(trip.start.map { Format.dayTime($0) } ?? "Trip \(number)")
    }

    private var speedSubtitle: String {
        "mph by minute into the drive; dashed lines are the speed bands"
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(trip.start.map { Format.dayTime($0) } ?? "Trip \(number)").font(.largeTitle)
            Text(trip.vin.map { "VIN \($0)" + (trip.vinIsPartial ? " (partially logged)" : "") } ?? "Vehicle not identified (VIN mode was off)")
                .foregroundStyle(.secondary)
            Text("Times are from the CarChip's own clock.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var tiles: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
            Tile(label: "Distance", value: Format.miles(trip.distanceKm))
            Tile(label: "Top speed", value: Format.mph(Double(trip.maxSpeedKmh ?? trip.speedsKmh.max() ?? 0)))
            Tile(label: "Moving", value: Format.duration(trip.movingSeconds))
            Tile(label: "Duration", value: Format.duration(trip.durationSeconds ?? 0))
            Tile(label: "Events", value: "\(trip.events.count)")
        }
    }

    private func chartSection<C: View>(_ title: String, subtitle: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title2)
            Text(subtitle).font(.callout).foregroundStyle(.secondary)
            content().frame(height: 220)
        }
    }

    private var speedChart: some View {
        Chart {
            ForEach(trip.speeds, id: \.self) { s in
                AreaMark(x: .value("Minute", s.time / 60), y: .value("mph", Double(s.kmh) / 1.609344))
                    .foregroundStyle(.blue.opacity(0.12))
                LineMark(x: .value("Minute", s.time / 60), y: .value("mph", Double(s.kmh) / 1.609344))
                    .foregroundStyle(.blue)
            }
            ForEach(Array(bandThresholds.enumerated()), id: \.offset) { i, mph in
                RuleMark(y: .value("Band", mph))
                    .foregroundStyle(Self.bandColors[min(i + 1, 3)].opacity(0.7))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    .annotation(position: .top, alignment: .trailing) {
                        Text("\(mph) mph").font(.caption2).foregroundStyle(.secondary)
                    }
            }
            ForEach(Array(trip.events.enumerated()), id: \.offset) { _, e in
                RuleMark(x: .value("Minute", e.time / 60))
                    .foregroundStyle(.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    .annotation(position: .top, alignment: .leading) {
                        Text(e.code.description).font(.caption2).foregroundStyle(.secondary)
                    }
            }
        }
        .chartXAxisLabel("Minutes")
    }

    private var bandChart: some View {
        let bands = trip.timeInSpeedBands(bandThresholds)
        let total = max(1, bands.reduce(0) { $0 + $1.seconds })
        return Chart {
            ForEach(Array(bands.enumerated()), id: \.offset) { i, b in
                BarMark(x: .value("Minutes", b.seconds / 60), y: .value("Band", label(b)))
                    .foregroundStyle(Self.bandColors[min(i, 3)])
                    .annotation(position: .trailing) {
                        Text(String(format: "%.0f min · %.0f%%", b.seconds / 60, b.seconds / total * 100))
                            .font(.caption).foregroundStyle(.secondary)
                    }
            }
        }
        .chartXAxisLabel("Minutes")
    }

    private func label(_ b: (lowerMPH: Int?, upperMPH: Int?, seconds: Double)) -> String {
        switch (b.lowerMPH, b.upperMPH) {
        case (nil, let hi?): "Under \(hi) mph"
        case (let lo?, nil): "\(lo) mph and up"
        case (let lo?, let hi?): "\(lo)–\(hi) mph"
        default: "All"
        }
    }

    private func pointChart(_ values: [(time: Double, value: Double)], unit: String, color: Color) -> some View {
        Chart {
            ForEach(Array(values.enumerated()), id: \.offset) { _, v in
                LineMark(x: .value("Minute", v.time / 60), y: .value(unit, v.value)).foregroundStyle(color)
                PointMark(x: .value("Minute", v.time / 60), y: .value(unit, v.value)).foregroundStyle(color).symbolSize(16)
            }
        }
        .chartXAxisLabel("Minutes")
    }

    private var temperatureChart: some View {
        Chart {
            ForEach(Array(trip.readings(.coolantTemperature).enumerated()), id: \.offset) { _, v in
                LineMark(x: .value("Minute", v.time / 60), y: .value("°F", v.value * 9 / 5 + 32), series: .value("Sensor", "Coolant"))
                    .foregroundStyle(by: .value("Sensor", "Coolant"))
            }
            ForEach(Array(trip.readings(.intakeAirTemperature).enumerated()), id: \.offset) { _, v in
                LineMark(x: .value("Minute", v.time / 60), y: .value("°F", v.value * 9 / 5 + 32), series: .value("Sensor", "Intake air"))
                    .foregroundStyle(by: .value("Sensor", "Intake air"))
            }
        }
        .chartXAxisLabel("Minutes")
    }
}

struct Tile: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}
