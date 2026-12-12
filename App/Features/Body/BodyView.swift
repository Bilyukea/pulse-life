import SwiftUI
import SwiftData

/// Весы по Bluetooth, история взвешиваний и обхваты тела.
struct BodyView: View {
    @Environment(\.modelContext) private var context
    @ObservedObject private var scale = ScaleService.shared
    @Query(sort: \ScaleReading.date, order: .reverse) private var readings: [ScaleReading]
    @Query(sort: \BodyMeasurement.date, order: .reverse) private var measurements: [BodyMeasurement]
    @State private var showMeasurement = false

    var body: some View {
        List {
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(scale.status).font(.subheadline)
                        if let live = scale.liveWeight, scale.isScanning {
                            Text(live.bodyMassText)
                                .font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                        }
                    }
                    Spacer()
                    if scale.isScanning { ProgressView() }
                }
                Button(scale.isScanning ? "Остановить" : "Взвеситься") {
                    scale.isScanning ? scale.stop() : scale.start()
                }
                Button {
                    scale.requestHistory()
                } label: {
                    HStack {
                        Label("Прочитать память весов", systemImage: "clock.arrow.circlepath")
                        if scale.isReadingHistory { Spacer(); ProgressView() }
                    }
                }
                .disabled(scale.isReadingHistory)
                if let history = scale.historyStatus {
                    Text(history).font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("Весы Mi Body Composition Scale 2")
            } footer: {
                Text("Нажмите «Взвеситься» и встаньте на весы босиком. Телефон должен быть рядом и разблокирован. После каждого взвешивания приложение само забирает из памяти весов измерения, сделанные без телефона; то же делает кнопка «Прочитать память весов». Состав тела — оценка по импедансу, росту и полу из настроек; цифры могут отличаться от Zepp Life. Если Zepp Life тоже пишет вес в «Здоровье», отключите там запись, чтобы не было дублей.")
            }

            if let last = readings.first {
                Section("Последнее взвешивание") {
                    LabeledContent("Дата", value: last.date.formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("Вес", value: last.weight.bodyMassText)
                    if let fat = last.fatPercent {
                        LabeledContent("Жир", value: "\(fat.formatted(.number.precision(.fractionLength(1)))) %")
                    }
                    if let lean = last.leanKg {
                        LabeledContent("Сухая масса", value: lean.bodyMassText)
                    }
                    if let water = last.waterPercent {
                        LabeledContent("Вода", value: "\(water.formatted(.number.precision(.fractionLength(1)))) %")
                    }
                    if let bmi = last.bmi {
                        LabeledContent("ИМТ", value: bmi.formatted(.number.precision(.fractionLength(1))))
                    }
                    if let impedance = last.impedance {
                        LabeledContent("Импеданс", value: "\(Int(impedance)) Ом")
                    }
                }
            }

            Section {
                Button {
                    showMeasurement = true
                } label: {
                    Label("Записать замеры", systemImage: "ruler")
                }
                ForEach(measurements) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.date.formatted(date: .abbreviated, time: .omitted))
                        Text(summary(item)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .onDelete { offsets in
                    let doomed = offsets.map { measurements[$0] }
                    for item in doomed { context.delete(item) }
                    try? context.save()
                }
            } header: {
                Text("Замеры тела")
            }

            if !readings.isEmpty {
                Section {
                    ForEach(readings) { reading in
                        HStack {
                            Text(reading.date.formatted(date: .abbreviated, time: .shortened))
                            Spacer()
                            Text(reading.weight.bodyMassText)
                            if let fat = reading.fatPercent {
                                Text("· \(Int(fat.rounded())) %").foregroundStyle(.secondary)
                            }
                        }
                        .font(.subheadline)
                    }
                    .onDelete { offsets in
                        // Сначала собираем удаляемые записи, потом удаляем: индексы относятся к списку до удаления.
                        let doomed = offsets.map { readings[$0] }
                        for reading in doomed {
                            HealthKitService.shared.deleteScaleReading(date: reading.date)
                            context.delete(reading)
                        }
                        try? context.save()
                    }
                } header: {
                    Text("История взвешиваний")
                } footer: {
                    Text("Смахните влево, чтобы удалить взвешивание — оно удалится и из «Здоровья».")
                }
            }
        }
        .navigationTitle("Тело и весы")
        .sheet(isPresented: $showMeasurement) { MeasurementEditor() }
        .onDisappear { scale.stop() }
    }

    private func summary(_ item: BodyMeasurement) -> String {
        var parts: [String] = []
        if let v = item.waist { parts.append("талия \(v.formatted())") }
        if let v = item.hips { parts.append("бёдра \(v.formatted())") }
        if let v = item.chest { parts.append("грудь \(v.formatted())") }
        if let v = item.arm { parts.append("рука \(v.formatted())") }
        if let v = item.thigh { parts.append("бедро \(v.formatted())") }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ") + " см"
    }
}

private struct MeasurementEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var date = Date()
    @State private var waist: Double?
    @State private var hips: Double?
    @State private var chest: Double?
    @State private var arm: Double?
    @State private var thigh: Double?

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("Дата", selection: $date, displayedComponents: .date)
                Section("Обхваты, см") {
                    row("Талия (на уровне пупка)", $waist)
                    row("Бёдра", $hips)
                    row("Грудь", $chest)
                    row("Рука (бицепс)", $arm)
                    row("Бедро", $thigh)
                }
            }
            .navigationTitle("Замеры")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить", action: save)
                        .disabled([waist, hips, chest, arm, thigh].allSatisfy { $0 == nil })
                }
            }
        }
    }

    private func row(_ title: String, _ value: Binding<Double?>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("—", value: value, format: .number)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 80)
        }
    }

    private func save() {
        let item = BodyMeasurement(date: date)
        item.waist = waist
        item.hips = hips
        item.chest = chest
        item.arm = arm
        item.thigh = thigh
        context.insert(item)
        try? context.save()
        dismiss()
    }
}
