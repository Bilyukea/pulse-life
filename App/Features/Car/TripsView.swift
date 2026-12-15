import SwiftUI
import SwiftData
import Charts
import MapKit

/// Журнал поездок: итоги за неделю и месяц, список по дням.
struct TripsView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Trip.start, order: .reverse) private var trips: [Trip]
    @ObservedObject private var recorder = TripRecorder.shared

    private struct DayGroup: Identifiable {
        let id: Date
        var trips: [Trip]
    }

    private var days: [DayGroup] {
        var groups: [DayGroup] = []
        for trip in trips {
            let day = Day.start(of: trip.start)
            if let last = groups.indices.last, groups[last].id == day {
                groups[last].trips.append(trip)
            } else {
                groups.append(DayGroup(id: day, trips: [trip]))
            }
        }
        return groups
    }

    var body: some View {
        List {
            if recorder.phase == .recording, let start = recorder.tripStart {
                Section {
                    LabeledContent("Идёт запись") { Text(start, style: .timer).monospacedDigit() }
                    LabeledContent("Пробег",
                                   value: "\((max(recorder.obdMeters, recorder.gpsMeters) / 1000).short) км")
                }
            }
            if trips.isEmpty {
                Section {
                    Text(OBDLink.hasSavedAdapter
                         ? "Поездок пока нет. Запись начнётся сама, когда адаптер на связи и двигатель заведён."
                         : "Сначала выберите адаптер OBD2: Настройки → Машина.")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section("Итоги") {
                    totalsRow("Эта неделя", since: Calendar.current.dateInterval(of: .weekOfYear, for: Date())?.start)
                    totalsRow("Этот месяц", since: Calendar.current.dateInterval(of: .month, for: Date())?.start)
                    totalsRow("Всего", since: nil)
                }
                ForEach(days) { day in
                    Section {
                        ForEach(day.trips) { trip in
                            NavigationLink {
                                TripDetailView(trip: trip)
                            } label: {
                                TripRow(trip: trip)
                            }
                        }
                        .onDelete { offsets in
                            for index in offsets { context.delete(day.trips[index]) }
                            try? context.save()
                        }
                    } header: {
                        HStack {
                            Text(day.id.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                            Spacer()
                            Text("\((day.trips.reduce(0) { $0 + $1.distance } / 1000).short) км")
                        }
                    }
                }
            }
        }
        .navigationTitle("Поездки")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func totalsRow(_ title: String, since: Date?) -> some View {
        let slice = trips.filter { since == nil || $0.start >= since! }
        let km = slice.reduce(0) { $0 + $1.distance } / 1000
        let time = slice.reduce(0) { $0 + $1.duration }
        let liters = slice.reduce(0) { $0 + ($1.fuelLiters ?? 0) }
        var parts = ["\(km.short) км", TripFormat.duration(time)]
        if liters > 0 { parts.append("≈\(liters.short) л") }
        return LabeledContent(title, value: parts.joined(separator: " · "))
    }
}

private struct TripRow: View {
    let trip: Trip

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(trip.start.formatted(date: .omitted, time: .shortened)) – \(trip.end.formatted(date: .omitted, time: .shortened))")
                    .font(.subheadline).foregroundStyle(.secondary)
                if trip.distanceMismatch && trip.distanceManual == nil {
                    Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                }
                Spacer()
                Text("\(trip.distanceKm.short) км").font(.headline).monospacedDigit()
            }
            Text(trip.routeText).lineLimit(2)
            HStack(spacing: 12) {
                Text(TripFormat.duration(trip.duration))
                if let per100 = trip.litersPer100 { Text("≈\(per100.short) л/100 км") }
                if !trip.note.isEmpty { Text(trip.note).lineLimit(1) }
            }
            .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

/// Карточка поездки: маршрут, график скорости, цифры, заметка и правка пробега.
struct TripDetailView: View {
    @Bindable var trip: Trip
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var showDelete = false
    @State private var manualKm: Double?

    private struct SpeedPoint: Identifiable {
        let id: Int
        let minute: Double
        let speed: Double
    }

    private var coordinates: [CLLocationCoordinate2D] {
        trip.track.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
    }

    /// Скорость для графика, прорежённая до ~300 точек.
    private var speedPoints: [SpeedPoint] {
        let all = trip.samples.compactMap { sample in sample.speed.map { (sample.t, $0) } }
        let step = max(1, all.count / 300)
        return stride(from: 0, to: all.count, by: step).map {
            SpeedPoint(id: $0, minute: all[$0].0 / 60, speed: all[$0].1)
        }
    }

    var body: some View {
        let route = coordinates
        let speeds = speedPoints
        Form {
            if route.count > 1 {
                Section {
                    Map {
                        MapPolyline(coordinates: route).stroke(.red, lineWidth: 4)
                        Marker("Старт", systemImage: "flag", coordinate: route[0]).tint(.green)
                        Marker("Финиш", systemImage: "flag.checkered", coordinate: route[route.count - 1]).tint(.red)
                    }
                    .frame(height: 260)
                    .listRowInsets(EdgeInsets())
                }
            }

            Section {
                LabeledContent("Начало", value: trip.start.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("Конец", value: trip.end.formatted(date: .abbreviated, time: .shortened))
                if !trip.startPlace.isEmpty { LabeledContent("Откуда", value: trip.startPlace) }
                if !trip.endPlace.isEmpty { LabeledContent("Куда", value: trip.endPlace) }
                LabeledContent("Время в пути", value: TripFormat.duration(trip.duration))
            }

            Section {
                LabeledContent("Пробег", value: "\(trip.distanceKm.short) км")
                if let obd = trip.distanceOBD {
                    LabeledContent("По адаптеру", value: String(format: "%.2f км", obd / 1000))
                }
                if let gps = trip.distanceGPS {
                    LabeledContent("По GPS", value: String(format: "%.2f км", gps / 1000))
                }
                if let a = trip.odometerStart, let b = trip.odometerEnd {
                    LabeledContent("Одометр", value: "\(Int(a)) → \(Int(b)) км")
                }
                LabeledContent("Исправить пробег, км") {
                    TextField("нет", value: $manualKm, format: .number)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 100)
                }
            } header: {
                Text("Пробег")
            } footer: {
                if trip.distanceMismatch {
                    Text("Пробег по адаптеру и по GPS расходится больше чем на 5 %. Проверьте поездку; при необходимости впишите пробег вручную.")
                        .foregroundStyle(.orange)
                }
            }

            Section {
                LabeledContent("Средняя скорость", value: "\(trip.avgSpeed.short) км/ч")
                if trip.maxSpeed > 0 {
                    LabeledContent("Максимальная скорость", value: "\(trip.maxSpeed.short) км/ч")
                }
                if speeds.count > 1 {
                    Chart(speeds) { point in
                        LineMark(x: .value("Минута", point.minute), y: .value("км/ч", point.speed))
                            .foregroundStyle(.red)
                    }
                    .chartXAxisLabel("мин")
                    .chartYAxisLabel("км/ч")
                    .frame(height: 160)
                    .padding(.vertical, 4)
                }
            } header: {
                Text("Скорость")
            }

            if let liters = trip.fuelLiters {
                Section {
                    LabeledContent("За поездку", value: String(format: "≈%.2f л", liters))
                    if let per100 = trip.litersPer100 {
                        LabeledContent("На 100 км", value: "≈\(per100.short) л")
                    }
                } header: {
                    Text("Топливо")
                } footer: {
                    Text("Оценка по массовому расходу воздуха (воздух к топливу 14,7; плотность бензина 745 г/л), а не измерение.")
                }
            }

            Section("Заметка") {
                TextField("Куда и зачем", text: $trip.note, axis: .vertical)
            }

            Section {
                Button("Удалить поездку", role: .destructive) { showDelete = true }
            }
        }
        .navigationTitle("Поездка")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { manualKm = trip.distanceManual.map { $0 / 1000 } }
        .onChange(of: manualKm) { _, value in
            trip.distanceManual = value.flatMap { $0 > 0 ? $0 * 1000 : nil }
        }
        .task {
            if trip.startPlace.isEmpty || trip.endPlace.isEmpty { await TripRecorder.resolvePlaces(trip) }
        }
        .confirmationDialog("Удалить поездку?", isPresented: $showDelete, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) {
                context.delete(trip)
                try? context.save()
                dismiss()
            }
        }
    }
}
