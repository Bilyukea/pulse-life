import SwiftUI
import SwiftData

/// Силовая тренировка: упражнения, подходы, вес и повторы. Время начала — момент открытия экрана.
struct StrengthSessionView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<WorkoutLog> { $0.kindRaw == "strength" },
           sort: \WorkoutLog.start, order: .reverse) private var history: [WorkoutLog]

    @State private var start = Date()
    @State private var exercises: [StrengthExercise] = []
    @State private var showPicker = false

    private var pastSessions: [StrengthSession] { history.compactMap(\.strength) }

    private var knownNames: [String] {
        var names = StrengthExercise.defaultNames
        for session in pastSessions {
            for exercise in session.exercises where !names.contains(exercise.name) {
                names.append(exercise.name)
            }
        }
        return names
    }

    private var hasSets: Bool { exercises.contains { !$0.sets.isEmpty } }

    var body: some View {
        Form {
            Section {
                LabeledContent("Начало", value: start.formatted(date: .omitted, time: .shortened))
            }
            ForEach($exercises) { $exercise in
                Section {
                    ForEach($exercise.sets) { $set in
                        HStack {
                            TextField("0", value: $set.weight, format: .number)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 70)
                            Text("кг ×")
                            TextField("0", value: $set.reps, format: .number)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 50)
                            Text("повт.")
                        }
                    }
                    .onDelete { exercise.sets.remove(atOffsets: $0) }
                    Button("Добавить подход") {
                        let last = exercise.sets.last
                        exercise.sets.append(StrengthSet(weight: last?.weight ?? lastWeight(for: exercise.name),
                                                         reps: last?.reps ?? 10))
                    }
                } header: {
                    Text(exercise.name)
                } footer: {
                    if let previous = previousSets(for: exercise.name) {
                        Text("В прошлый раз: \(previous)")
                    }
                }
            }
            Section {
                Button {
                    showPicker = true
                } label: {
                    Label("Добавить упражнение", systemImage: "plus")
                }
            }
        }
        .navigationTitle("Силовая")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Завершить", action: save).disabled(!hasSets)
            }
        }
        .sheet(isPresented: $showPicker) {
            ExercisePicker(names: knownNames) { name in
                exercises.append(StrengthExercise(
                    name: name,
                    sets: [StrengthSet(weight: lastWeight(for: name), reps: 10)]))
            }
        }
    }

    private func lastExercise(named name: String) -> StrengthExercise? {
        for session in pastSessions {
            if let match = session.exercises.first(where: { $0.name == name }) { return match }
        }
        return nil
    }

    private func lastWeight(for name: String) -> Double {
        lastExercise(named: name)?.sets.last?.weight ?? 20
    }

    private func previousSets(for name: String) -> String? {
        guard let exercise = lastExercise(named: name), !exercise.sets.isEmpty else { return nil }
        return exercise.sets.map { "\($0.weight.short)×\($0.reps)" }.joined(separator: ", ")
    }

    private func save() {
        let end = Date()
        let session = StrengthSession(exercises: exercises.filter { !$0.sets.isEmpty })
        let log = WorkoutLog(kind: "strength", title: "Силовая", start: start,
                             duration: end.timeIntervalSince(start))
        log.detailData = (try? JSONEncoder().encode(session)) ?? Data()
        context.insert(log)
        try? context.save()
        let start = self.start
        Task { await HealthKitService.shared.saveStrengthWorkout(start: start, end: end) }
        dismiss()
    }
}

private struct ExercisePicker: View {
    let names: [String]
    let onPick: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var custom = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("Своё упражнение", text: $custom)
                        Button("Добавить") { pick(custom) }
                            .disabled(custom.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                Section {
                    ForEach(names, id: \.self) { name in
                        Button(name) { pick(name) }
                    }
                }
            }
            .navigationTitle("Упражнение")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
            }
        }
    }

    private func pick(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        onPick(trimmed)
        dismiss()
    }
}
