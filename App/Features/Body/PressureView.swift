import SwiftUI
import SwiftData
import Charts

/// Давление: серия из трёх замеров на тонометре Omron, среднее и история.
/// Замеры приходят из «Здоровья» (через OMRON connect) или напрямую по Bluetooth.
struct PressureView: View {
    @Environment(\.modelContext) private var context
    @ObservedObject private var monitor = PressureMonitorService.shared
    @Query(sort: \PressureReading.date, order: .reverse) private var readings: [PressureReading]
    @AppStorage(PressureSource.key) private var sourceRaw = PressureSource.health.rawValue
    @State private var showManual = false

    @State private var showForget = false

    private var viaHealth: Bool { sourceRaw == PressureSource.health.rawValue }
    private var isDirect: Bool { sourceRaw == PressureSource.direct.rawValue }

    private var footer: String {
        if viaHealth {
            return "Замеры идут через OMRON connect. Один раз включите в OMRON connect передачу данных в «Здоровье» и разрешите Pulse Life читать давление и пульс. Дальше: «Измерить давление», три замера кнопкой START с паузой в минуту, затем откройте OMRON connect, дождитесь синхронизации и вернитесь сюда. Приложение возьмёт новые замеры за последние 15 минут и сохранит среднее."
        }
        if isDirect {
            return monitor.isDirectPaired
                ? "Тонометр сопряжён с Pulse Life. Нажмите «Измерить давление» и сделайте три замера кнопкой START с паузой в минуту — после замера тонометр выходит на связь, и приложение забирает результат из его памяти. Если замер не пришёл, коротко нажмите на тонометре кнопку Bluetooth. Запустить замер с телефона нельзя: накачка начинается только кнопкой на тонометре. Время замеров — по часам тонометра, они выставляются при сопряжении."
                : "Экспериментально, только для M2+ Connect и X2+ Connect (HEM-7188T1). Удерживайте кнопку Bluetooth на тонометре, пока не замигает «P», и нажмите «Сопрячь тонометр»; на запрос iPhone о создании пары ответьте согласием. При сопряжении приложение записывает в память тонометра свою регистрацию и текущее время. После этого OMRON connect, скорее всего, перестанет получать замеры, пока тонометр не сопрягут с ним заново."
        }
        return "Для моделей Omron со стандартным профилем Bluetooth. Нажмите «Измерить давление» и сделайте три замера кнопкой START с паузой в минуту — после каждого тонометр сам передаёт результат, приложение сохранит среднее. Первый раз: удерживайте на тонометре кнопку Bluetooth, пока не замигает «P», и подтвердите создание пары. Если открыт OMRON connect, закройте его — иначе замеры заберёт он."
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(monitor.status).font(.subheadline)
                        Spacer()
                        if monitor.isListening { ProgressView() }
                    }
                    if monitor.isSeriesActive, let next = monitor.nextMeasurementAt {
                        TimelineView(.periodic(from: .now, by: 1)) { timeline in
                            let left = Int(next.timeIntervalSince(timeline.date).rounded(.up))
                            Text(left > 0 ? "Следующий замер через \(left / 60):\(String(format: "%02d", left % 60))"
                                          : "Можно делать следующий замер")
                                .font(.title3.bold().monospacedDigit())
                                .foregroundStyle(left > 0 ? Color.secondary : Color.green)
                        }
                    }
                    if let average = monitor.lastAverage, !monitor.isSeriesActive {
                        Text(average.text)
                            .font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                    }
                }

                if monitor.isSeriesActive {
                    ForEach(Array(monitor.series.enumerated()), id: \.element.id) { index, sample in
                        HStack {
                            Text("Замер \(index + 1)")
                            Spacer()
                            if sample.bodyMovement {
                                Image(systemName: "figure.walk.motion").foregroundStyle(.orange)
                            }
                            Text(sample.text).monospacedDigit()
                        }
                        .swipeActions {
                            Button("Убрать", role: .destructive) { monitor.removeFromSeries(sample.id) }
                        }
                    }
                    Button {
                        showManual = true
                    } label: {
                        Label("Ввести замер вручную", systemImage: "square.and.pencil")
                    }
                    if !monitor.series.isEmpty {
                        Button("Завершить и усреднить (\(monitor.series.count))") { monitor.finishSeries() }
                    }
                    Button("Отменить серию", role: .destructive) { monitor.cancelSeries() }
                } else {
                    Picker("Источник замеров", selection: $sourceRaw) {
                        Text("OMRON connect").tag(PressureSource.health.rawValue)
                        Text("Напрямую (M2+ Connect)").tag(PressureSource.direct.rawValue)
                        Text("Bluetooth, стандартный профиль").tag(PressureSource.bluetooth.rawValue)
                    }
                    .disabled(monitor.isPairing)
                    if isDirect, !monitor.isDirectPaired {
                        Button {
                            monitor.isPairing ? monitor.stop() : monitor.pairDirect()
                        } label: {
                            Label(monitor.isPairing ? "Отменить сопряжение" : "Сопрячь тонометр",
                                  systemImage: "link")
                        }
                    } else {
                        Button {
                            monitor.startSeries(after: readings.first?.date)
                        } label: {
                            Label("Измерить давление (\(PressureMonitorService.seriesSize) замера)", systemImage: "heart.text.square")
                        }
                        if !viaHealth {
                            Button {
                                monitor.isListening ? monitor.stop() : monitor.readMemory()
                            } label: {
                                Label(monitor.isListening ? "Остановить" : "Прочитать память тонометра",
                                      systemImage: "clock.arrow.circlepath")
                            }
                        }
                        if isDirect {
                            Button("Забыть сопряжение", role: .destructive) { showForget = true }
                        }
                    }
                }
            } header: {
                Text("Тонометр Omron")
            } footer: {
                Text(footer)
            }

            if let last = readings.first {
                Section("Последнее измерение") {
                    LabeledContent("Дата", value: last.date.formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("Давление", value: "\(last.pressureText) мм рт. ст.")
                    if let pulse = last.pulse {
                        LabeledContent("Пульс", value: "\(Int(pulse.rounded())) уд/мин")
                    }
                    if last.samples > 1 {
                        LabeledContent("Замеры", value: last.details.replacingOccurrences(of: ";", with: " · "))
                    }
                    if last.irregularPulse {
                        Label("Тонометр отметил нерегулярный пульс", systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                }
            }

            if readings.count > 1 {
                Section("Динамика") {
                    Chart(Array(readings.prefix(60).reversed())) { reading in
                        LineMark(x: .value("Дата", reading.date), y: .value("мм рт. ст.", reading.systolic),
                                 series: .value("Показатель", "Верхнее"))
                            .foregroundStyle(.red)
                        PointMark(x: .value("Дата", reading.date), y: .value("мм рт. ст.", reading.systolic))
                            .foregroundStyle(.red)
                        LineMark(x: .value("Дата", reading.date), y: .value("мм рт. ст.", reading.diastolic),
                                 series: .value("Показатель", "Нижнее"))
                            .foregroundStyle(.blue)
                        PointMark(x: .value("Дата", reading.date), y: .value("мм рт. ст.", reading.diastolic))
                            .foregroundStyle(.blue)
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .frame(height: 160)
                }
            }

            if !readings.isEmpty {
                Section {
                    ForEach(readings) { reading in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(reading.date.formatted(date: .abbreviated, time: .shortened))
                                Text(reading.samples > 1 ? "среднее по \(reading.samples) замерам" : "один замер")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(reading.pressureText).monospacedDigit()
                            if let pulse = reading.pulse {
                                Text("· \(Int(pulse.rounded()))").foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                        .font(.subheadline)
                    }
                    .onDelete { offsets in
                        // Сначала собираем удаляемые записи, потом удаляем: индексы относятся к списку до удаления.
                        let doomed = offsets.map { readings[$0] }
                        for reading in doomed {
                            HealthKitService.shared.deleteBloodPressure(uid: reading.uid)
                            context.delete(reading)
                        }
                        try? context.save()
                    }
                } header: {
                    Text("История")
                } footer: {
                    Text("Смахните влево, чтобы удалить измерение — оно удалится и из «Здоровья».")
                }
            }
        }
        .navigationTitle("Давление")
        .sheet(isPresented: $showManual) {
            ManualPressureEditor { systolic, diastolic, pulse in
                monitor.addManual(systolic: systolic, diastolic: diastolic, pulse: pulse)
            }
        }
        .confirmationDialog("Забыть сопряжение с тонометром?", isPresented: $showForget, titleVisibility: .visible) {
            Button("Забыть", role: .destructive) { monitor.forgetDirect() }
        } message: {
            Text("Ключ удалится из iPhone. Чтобы снова читать замеры напрямую, тонометр придётся сопрячь заново.")
        }
        .sensoryFeedback(.success, trigger: monitor.series.count)
        .onChange(of: monitor.isSeriesActive, initial: true) { _, active in
            // Во время серии экран не гаснет: приложение ждёт тонометр, пока открыто.
            UIApplication.shared.isIdleTimerDisabled = active
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            // Начатая серия и сопряжение переживают уход с экрана; простое ожидание тонометра — нет.
            if !monitor.isSeriesActive, !monitor.isPairing { monitor.stop() }
        }
    }
}

/// Ручной ввод одного замера серии.
private struct ManualPressureEditor: View {
    let onSave: (Double, Double, Double?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var systolic: Double?
    @State private var diastolic: Double?
    @State private var pulse: Double?

    private var isValid: Bool {
        guard let systolic, let diastolic else { return false }
        return systolic > 40 && systolic < 300 && diastolic > 20 && diastolic < 200 && systolic > diastolic
    }

    var body: some View {
        NavigationStack {
            Form {
                row("Верхнее", $systolic)
                row("Нижнее", $diastolic)
                row("Пульс (необязательно)", $pulse)
            }
            .navigationTitle("Замер")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Добавить") {
                        if let systolic, let diastolic { onSave(systolic, diastolic, pulse) }
                        dismiss()
                    }
                    .disabled(!isValid)
                }
            }
        }
    }

    private func row(_ title: String, _ value: Binding<Double?>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("—", value: value, format: .number)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 80)
        }
    }
}
