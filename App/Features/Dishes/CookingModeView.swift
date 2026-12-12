import SwiftUI
import SwiftData
import UserNotifications

/// Шаг приготовления с отметкой времени.
struct CookStep: Codable, Hashable, Identifiable {
    enum Kind: String, Codable {
        case method, ingredient, note, timer
    }

    var id = UUID()
    var date: Date
    var kind: Kind
    var text: String

    var symbol: String {
        switch kind {
        case .method: return "flame"
        case .ingredient: return "plus.circle"
        case .note: return "text.bubble"
        case .timer: return "timer"
        }
    }
}

/// Идущая готовка. Сохраняется в настройках приложения, поэтому переживает закрытие экрана и приложения.
struct CookingSession: Codable, Equatable {
    var name = ""
    var startedAt = Date()
    var ingredients: [DishIngredient] = []
    var steps: [CookStep] = []
    var usedMethods: [CookMethod] = []
    var currentMethod: CookMethod?
    var methodStartedAt: Date?
    var methodStepID: UUID?
    var timerEndsAt: Date?

    private static let key = "cooking.session"

    static var saved: CookingSession? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(CookingSession.self, from: data)
    }

    static var hasSaved: Bool { UserDefaults.standard.data(forKey: key) != nil }

    func persist() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }

    /// Заготовка блюда из хода готовки: ингредиенты, способы, время и описание по шагам.
    func draft(finishedAt: Date = Date()) -> DishDraft {
        var lines: [String] = []
        for (index, step) in steps.enumerated() {
            let minute = Int(step.date.timeIntervalSince(startedAt) / 60)
            lines.append("\(index + 1). [\(minute) мин] \(step.text)")
        }
        return DishDraft(name: name.trimmingCharacters(in: .whitespaces),
                         ingredients: ingredients,
                         methods: usedMethods,
                         recipe: lines.joined(separator: "\n"),
                         cookMinutes: finishedAt.timeIntervalSince(startedAt) / 60)
    }
}

/// Режим готовки: выбираете способ приготовления, добавляете ингредиенты, диктуете или пишете шаги —
/// всё записывается с временем. В конце получается блюдо с описанием приготовления.
struct CookingModeView: View {
    let onFinished: (Product?) -> Void

    @StateObject private var dictation = SpeechDictation()
    @State private var session: CookingSession
    @State private var note = ""
    @State private var showPicker = false
    @State private var showEditor = false
    @State private var confirmDiscard = false
    @State private var dictationStartedAt = Date()

    private static let timerID = "cooking.timer"
    private static let timerMinutes = [1, 3, 5, 10, 15, 20]

    init(onFinished: @escaping (Product?) -> Void) {
        self.onFinished = onFinished
        _session = State(initialValue: CookingSession.saved ?? CookingSession())
    }

    private var totalGrams: Double {
        var sum = 0.0
        for item in session.ingredients { sum += item.grams }
        return sum
    }

    private var totalKcal: Double {
        var sum = 0.0
        for item in session.ingredients { sum += item.kcal }
        return sum
    }

    var body: some View {
        NavigationStack {
            List {
                clockSection
                methodsSection
                timerSection
                ingredientsSection
                stepsSection
                Section {
                    Button("Отменить готовку", role: .destructive) { confirmDiscard = true }
                }
            }
            .navigationTitle("Готовка")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Свернуть") {
                        dictation.stop()
                        session.persist()
                        onFinished(nil)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { finish() }
                        .disabled(session.ingredients.isEmpty)
                }
            }
            .navigationDestination(isPresented: $showEditor) {
                DishEditorView(existing: nil, draft: session.draft()) { dish in
                    cancelTimerNotification()
                    CookingSession.clear()
                    onFinished(dish.product)
                }
            }
            .sheet(isPresented: $showPicker) {
                IngredientPickerView { ingredient in
                    session.ingredients.append(ingredient)
                    addStep(.ingredient, "Добавлено: \(ingredient.name) — \(Int(ingredient.grams.rounded())) г")
                }
            }
            .confirmationDialog("Отменить готовку? Записанные шаги и ингредиенты будут удалены.",
                                isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Отменить готовку", role: .destructive) {
                    dictation.stop()
                    cancelTimerNotification()
                    CookingSession.clear()
                    onFinished(nil)
                }
                Button("Продолжить готовить", role: .cancel) {}
            }
        }
        .onChange(of: session) { _, value in
            if !showEditor { value.persist() }
        }
        .onAppear {
            session.persist()
            UIApplication.shared.isIdleTimerDisabled = true   // экран не гаснет, пока готовим
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            dictation.stop()
        }
    }

    // MARK: - Секции

    private var clockSection: some View {
        Section {
            TextField("Что готовим", text: $session.name)
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                VStack(spacing: 10) {
                    LabeledContent("Идёт", value: Self.clock(timeline.date.timeIntervalSince(session.startedAt)))
                    if let method = session.currentMethod, let since = session.methodStartedAt {
                        LabeledContent(method.title, value: Self.clock(timeline.date.timeIntervalSince(since)))
                            .foregroundStyle(.orange)
                    }
                    if let end = session.timerEndsAt {
                        LabeledContent("Таймер", value: Self.timerText(end: end, now: timeline.date))
                            .foregroundStyle(end > timeline.date ? Color.primary : Color.red)
                    }
                }
                .monospacedDigit()
            }
        } footer: {
            Text("Экран не гаснет, пока открыт режим готовки. «Свернуть» — готовка сохранится, к ней можно вернуться.")
        }
    }

    private var methodsSection: some View {
        Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
                ForEach(CookMethod.allCases) { method in
                    Button {
                        if session.currentMethod == method {
                            stopMethod()
                        } else {
                            startMethod(method)
                        }
                    } label: {
                        Label(method.title, systemImage: method.symbol)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(session.currentMethod == method ? .orange : .gray)
                }
            }
        } header: {
            Text("Режим приготовления")
        } footer: {
            Text("Нажмите, когда начинаете варить, жарить или тушить, — время этапа запишется. Нажмите ещё раз, чтобы закончить этап, или выберите следующий.")
        }
    }

    private var timerSection: some View {
        Section("Таймер") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 70), spacing: 8)], spacing: 8) {
                ForEach(Self.timerMinutes, id: \.self) { minutes in
                    Button("\(minutes) мин") { startTimer(minutes: minutes) }
                        .buttonStyle(.bordered)
                }
            }
            if session.timerEndsAt != nil {
                Button("Сбросить таймер", role: .destructive) {
                    session.timerEndsAt = nil
                    cancelTimerNotification()
                }
            }
        }
    }

    private var ingredientsSection: some View {
        Section {
            ForEach(session.ingredients) { item in
                HStack {
                    Text(item.name).lineLimit(2)
                    Spacer()
                    Text("\(Int(item.grams.rounded())) г · \(Int(item.kcal.rounded())) ккал")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .font(.subheadline)
            }
            .onDelete { offsets in
                session.ingredients.remove(atOffsets: offsets)
            }
            Button {
                showPicker = true
            } label: {
                Label("Добавить ингредиент", systemImage: "plus")
            }
        } header: {
            Text("Ингредиенты")
        } footer: {
            if !session.ingredients.isEmpty {
                Text("Всего \(Int(totalGrams.rounded())) г, \(Int(totalKcal.rounded())) ккал.")
            }
        }
    }

    private var stepsSection: some View {
        Section {
            ForEach(session.steps) { step in
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: step.symbol)
                        .foregroundStyle(.secondary)
                        .frame(width: 22)
                    Text(step.text)
                    Spacer()
                    Text("\(Int(step.date.timeIntervalSince(session.startedAt) / 60)) мин")
                        .font(.caption).foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .font(.subheadline)
            }
            .onDelete { offsets in
                session.steps.remove(atOffsets: offsets)
            }
            Button {
                toggleDictation()
            } label: {
                Label(dictation.isRecording ? "Записать сказанное" : "Надиктовать шаг",
                      systemImage: dictation.isRecording ? "stop.circle.fill" : "mic")
            }
            .tint(dictation.isRecording ? .red : .accentColor)
            if dictation.isRecording {
                Text(dictation.text.isEmpty ? "Говорите…" : dictation.text)
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let error = dictation.errorMessage {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
            HStack {
                TextField("Или напишите шаг", text: $note, axis: .vertical)
                Button("Записать") {
                    addStep(.note, note.trimmingCharacters(in: .whitespacesAndNewlines))
                    note = ""
                }
                .buttonStyle(.bordered)
                .disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        } header: {
            Text("Ход приготовления")
        } footer: {
            Text("Каждый шаг записывается с минутой от начала готовки. Лишний шаг можно смахнуть влево.")
        }
    }

    // MARK: - Действия

    private static func clock(_ interval: TimeInterval) -> String {
        let total = max(Int(interval.rounded()), 0)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }

    private static func timerText(end: Date, now: Date) -> String {
        let left = end.timeIntervalSince(now)
        return left > 0 ? clock(left) : "Время вышло!"
    }

    private func addStep(_ kind: CookStep.Kind, _ text: String, at date: Date = Date()) {
        guard !text.isEmpty else { return }
        session.steps.append(CookStep(date: date, kind: kind, text: text))
    }

    private func startMethod(_ method: CookMethod) {
        stopMethod()
        let step = CookStep(date: Date(), kind: .method, text: method.title)
        session.steps.append(step)
        session.methodStepID = step.id
        session.currentMethod = method
        session.methodStartedAt = step.date
        if !session.usedMethods.contains(method) {
            session.usedMethods.append(method)
        }
    }

    /// Заканчивает текущий этап и дописывает его длительность в шаг.
    private func stopMethod() {
        guard let method = session.currentMethod, let since = session.methodStartedAt else { return }
        let minutes = max(Int((Date().timeIntervalSince(since) / 60).rounded()), 0)
        if let id = session.methodStepID, let index = session.steps.firstIndex(where: { $0.id == id }) {
            session.steps[index].text = minutes > 0 ? "\(method.title), \(minutes) мин" : method.title
        }
        session.currentMethod = nil
        session.methodStartedAt = nil
        session.methodStepID = nil
    }

    private func startTimer(minutes: Int) {
        let seconds = TimeInterval(minutes * 60)
        session.timerEndsAt = Date().addingTimeInterval(seconds)
        let title = session.name.trimmingCharacters(in: .whitespaces)
        Task {
            _ = await NotificationService.requestAuthorization()
            Self.scheduleTimerNotification(title: title, seconds: seconds)
        }
    }

    private static func scheduleTimerNotification(title: String, seconds: TimeInterval) {
        let content = UNMutableNotificationContent()
        content.title = "Таймер готовки"
        content.body = title.isEmpty ? "Время вышло." : "\(title): время вышло."
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(seconds, 1), repeats: false)
        let request = UNNotificationRequest(identifier: timerID, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    private func cancelTimerNotification() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.timerID])
    }

    private func toggleDictation() {
        if dictation.isRecording {
            dictation.stop()
            addStep(.note, dictation.text.trimmingCharacters(in: .whitespacesAndNewlines), at: dictationStartedAt)
            dictation.reset()
        } else {
            dictationStartedAt = Date()
            Task { await dictation.start() }
        }
    }

    private func finish() {
        if dictation.isRecording { toggleDictation() }
        stopMethod()
        session.persist()
        showEditor = true
    }
}
