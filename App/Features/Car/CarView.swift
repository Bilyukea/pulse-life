import SwiftUI
import CoreLocation

/// Экран «Машина»: адаптер OBD2, живые показания, настройки журнала поездок.
struct CarView: View {
    @ObservedObject private var link = OBDLink.shared
    @ObservedObject private var recorder = TripRecorder.shared
    @AppStorage(Prefs.carEndMinutes) private var endMinutes = Prefs.defaultCarEndMinutes
    @AppStorage(Prefs.carMinDistance) private var minDistance = Prefs.defaultCarMinDistance
    @AppStorage(Prefs.carRawDays) private var rawDays = Prefs.defaultCarRawDays
    @AppStorage(Prefs.carDisabledPids) private var disabledPids = ""
    @State private var showForget = false

    private var hasAdapter: Bool { OBDLink.hasSavedAdapter }

    var body: some View {
        Form {
            adapterSection
            if hasAdapter {
                liveSection
                accessSection
                tripSection
                parametersSection
                Section {
                    NavigationLink {
                        CarConsoleView()
                    } label: {
                        Label("Консоль команд", systemImage: "terminal")
                    }
                } footer: {
                    Text("Ручные команды адаптеру: проверка, что отдаёт машина (например, запрос одометра Toyota). Пока консоль открыта, запись поездки приостановлена.")
                }
            }
        }
        .navigationTitle("Машина")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { link.stopDiscovery() }
        .confirmationDialog("Забыть адаптер?", isPresented: $showForget, titleVisibility: .visible) {
            Button("Забыть", role: .destructive) {
                recorder.stopNow()
                link.forget()
            }
        }
    }

    // MARK: Адаптер

    @ViewBuilder private var adapterSection: some View {
        Section {
            if hasAdapter {
                LabeledContent("Адаптер", value: OBDLink.savedName.isEmpty ? "OBD2" : OBDLink.savedName)
                LabeledContent("Связь", value: link.statusText)
                if !link.adapterInfo.isEmpty { LabeledContent("Прошивка", value: link.adapterInfo) }
                if !link.problem.isEmpty {
                    Text(link.problem).font(.footnote).foregroundStyle(.orange)
                }
                Button("Забыть адаптер", role: .destructive) { showForget = true }
            } else {
                if link.isDiscovering {
                    HStack {
                        ProgressView()
                        Text("Ищу устройства рядом…").foregroundStyle(.secondary)
                    }
                    ForEach(link.found.sorted { $0.rssi > $1.rssi }) { item in
                        Button {
                            link.pair(item)
                            recorder.start()
                            Task { _ = await NotificationService.requestAuthorization() }
                        } label: {
                            HStack {
                                Text(item.name)
                                Spacer()
                                Text("\(item.rssi) дБм").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                } else {
                    Button("Найти адаптер") { link.startDiscovery() }
                }
                if !link.problem.isEmpty {
                    Text(link.problem).font(.footnote).foregroundStyle(.orange)
                }
            }
        } header: {
            Text("Адаптер OBD2")
        } footer: {
            Text(hasAdapter
                 ? "Адаптер держит одно соединение: пока к нему подключён Infocar, Pulse Life подключиться не сможет, и наоборот."
                 : "Включите зажигание, закройте Infocar и нажмите «Найти адаптер». В списке — все устройства Bluetooth рядом, от ближних к дальним; выберите свой адаптер.")
        }
    }

    // MARK: Сейчас

    @ViewBuilder private var liveSection: some View {
        Section {
            LabeledContent("Состояние", value: recorder.phase.rawValue)
            if let start = recorder.tripStart {
                LabeledContent("В пути") { Text(start, style: .timer).monospacedDigit() }
                LabeledContent("Пробег по адаптеру", value: "\((recorder.obdMeters / 1000).short) км")
                LabeledContent("Пробег по GPS", value: "\((recorder.gpsMeters / 1000).short) км")
                if recorder.fuelLiters > 0 {
                    LabeledContent("Топливо (оценка)", value: String(format: "%.2f л", recorder.fuelLiters))
                }
            }
            ForEach(OBDPid.allCases) { pid in
                if let value = recorder.live[pid] {
                    LabeledContent(pid.title, value: "\(value.short) \(pid.unit)")
                }
            }
            if recorder.phase == .parked {
                Button("Начать поездку") { recorder.arm(manual: true) }
            } else {
                Button(recorder.phase == .recording ? "Завершить поездку" : "Отменить ожидание") {
                    recorder.stopNow()
                }
            }
        } header: {
            Text("Сейчас")
        } footer: {
            Text("Поездка начинается сама, когда адаптер на связи и двигатель заведён. «Начать поездку» ждёт запуска двигателя 10 минут.")
        }
    }

    // MARK: Доступ и фон

    private var locationText: String {
        switch recorder.locationAccess {
        case .authorizedAlways: return "Всегда"
        case .authorizedWhenInUse: return "При использовании"
        case .denied, .restricted: return "Запрещена"
        default: return "Не запрошена"
        }
    }

    @ViewBuilder private var accessSection: some View {
        Section {
            LabeledContent("Геопозиция", value: locationText)
            if recorder.locationAccess != .authorizedAlways {
                if recorder.locationAccess == .denied || recorder.locationAccess == .restricted {
                    Button("Открыть настройки доступа") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                } else {
                    Button("Разрешить геопозицию «Всегда»") { recorder.requestLocationAccess() }
                }
            }
        } header: {
            Text("Работа в фоне")
        } footer: {
            Text("Для записи с телефоном в кармане нужна геопозиция «Всегда»: GPS даёт маршрут и не даёт приложению уснуть в дороге. Если система оставила «При использовании», смените на «Всегда» в Настройки → Pulse Life → Геопозиция.\n\nЕсли смахнуть Pulse Life из списка запущенных приложений, автозапуск перестаёт работать до следующего открытия приложения.\n\nЗапасной запуск: в «Командах» создайте автоматизацию «Bluetooth → подключение к машине» с действием «Начать поездку» (Pulse Life).")
        }
    }

    // MARK: Настройки поездки

    @ViewBuilder private var tripSection: some View {
        Section {
            Stepper(value: $endMinutes, in: 1...15) {
                LabeledContent("Конец поездки через", value: "\(endMinutes) мин")
            }
            Stepper(value: $minDistance, in: 0...2000, step: 50) {
                LabeledContent("Не записывать короче", value: "\(minDistance) м")
            }
            Stepper(value: $rawDays, in: 7...365, step: 7) {
                LabeledContent("Посекундные данные", value: "\(rawDays) дн.")
            }
        } header: {
            Text("Поездка")
        } footer: {
            Text("Поездка заканчивается, когда двигатель заглушён или связи с адаптером нет дольше заданного времени; короткие остановки и обрывы связи поездку не разрывают. Посекундные данные (график скорости) удаляются через указанный срок, итоги и маршруты хранятся без срока.")
        }
    }

    @ViewBuilder private var parametersSection: some View {
        Section {
            ForEach(OBDPid.allCases) { pid in
                let known = recorder.supported?.contains(pid.number)
                Toggle(isOn: Binding(
                    get: { pid.isRequired || !disabledPids.split(separator: ",").contains(Substring(pid.rawValue)) },
                    set: { on in
                        TripRecorder.setEnabled(pid, on)
                        disabledPids = UserDefaults.standard.string(forKey: Prefs.carDisabledPids) ?? ""
                    })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pid.title)
                        if known == false {
                            Text("Машина не отдаёт").font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
                .disabled(pid.isRequired || known == false)
            }
        } header: {
            Text("Что считываем")
        } footer: {
            Text(recorder.supported == nil
                 ? "Что поддерживает машина, станет известно после первого соединения при включённом зажигании."
                 : "Скорость и обороты нужны для самой записи. По расходу воздуха оценивается расход топлива.")
        }
    }
}

/// Консоль команд ELM327: ручная проверка, что отвечает адаптер и машина.
struct CarConsoleView: View {
    @ObservedObject private var link = OBDLink.shared
    @State private var command = ""
    @State private var log: [Entry] = []
    @State private var busy = false

    struct Entry: Identifiable {
        let id = UUID()
        let command: String
        let reply: String
    }

    private static let quick = ["ATI", "ATRV", "ATDP", "0100", "010C", "010D", "0110", "012F", "01A6",
                                "ATH1", "ATSH7C0", "220103", "ATD"]

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                List {
                    if log.isEmpty {
                        Text("Команды уходят адаптеру как есть. ATRV — напряжение сети, 0100 — список параметров, 010C — обороты, 01A6 — одометр (новые машины). Запросы блокам Toyota: сначала заголовок (например, ATSH7C0 — приборная панель), затем запрос (220103); ATD возвращает настройки.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(log) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("> " + entry.command).font(.system(.footnote, design: .monospaced)).bold()
                            Text(entry.reply).font(.system(.footnote, design: .monospaced))
                                .textSelection(.enabled)
                        }
                        .id(entry.id)
                    }
                }
                .onChange(of: log.count) { _, _ in
                    if let last = log.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(Self.quick, id: \.self) { item in
                        Button(item) { run(item) }.buttonStyle(.bordered).font(.footnote.monospaced())
                    }
                }
                .padding(.horizontal)
            }
            .padding(.vertical, 6)
            HStack {
                TextField("Команда", text: $command)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.system(.body, design: .monospaced))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { run(command) }
                Button("Отправить") { run(command) }
                    .disabled(busy || command.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding([.horizontal, .bottom])
        }
        .navigationTitle(link.isReady ? "Консоль" : "Консоль — нет связи")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !log.isEmpty {
                ShareLink(item: log.map { "> \($0.command)\n\($0.reply)" }.joined(separator: "\n\n"))
            }
        }
        .onAppear { TripRecorder.shared.consoleActive = true }
        .onDisappear { TripRecorder.shared.consoleClosed() }
    }

    private func run(_ text: String) {
        let line = text.trimmingCharacters(in: .whitespaces).uppercased()
        guard !line.isEmpty, !busy else { return }
        busy = true
        command = ""
        Task {
            let reply: String
            do {
                let raw = try await link.send(line.replacingOccurrences(of: " ", with: ""), timeout: 8)
                let lines = raw.replacingOccurrences(of: ">", with: "")
                    .components(separatedBy: CharacterSet(charactersIn: "\r\n"))
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                reply = lines.isEmpty ? "(пустой ответ)" : lines.joined(separator: "\n")
            } catch {
                reply = error.localizedDescription
            }
            log.append(Entry(command: line, reply: reply))
            busy = false
        }
    }
}
