import SwiftUI
import SwiftData

struct WorkoutsView: View {
    private enum Tab: String, CaseIterable, Identifiable {
        case journal = "Журнал"
        case programs = "Программы"
        var id: String { rawValue }
    }

    @State private var tab = Tab.journal

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Раздел", selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.bottom, 8)

                switch tab {
                case .journal: JournalList()
                case .programs: ProgramList()
                }
            }
            .navigationTitle("Тренировки")
        }
    }
}

// MARK: - Журнал

private struct JournalList: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \WorkoutLog.start, order: .reverse) private var logs: [WorkoutLog]
    @Query(sort: \ProgramRecord.sortIndex) private var programs: [ProgramRecord]
    @ObservedObject private var live = LiveWorkoutStore.shared

    var body: some View {
        List {
            if live.isActive() {
                Section {
                    NavigationLink {
                        LiveWorkoutView()
                    } label: {
                        Label("Идёт тренировка: \(live.state?.segment ?? "часы на связи")",
                              systemImage: "waveform.path.ecg")
                    }
                }
            }
            Section {
                NavigationLink {
                    StrengthSessionView()
                } label: {
                    Label("Начать силовую", systemImage: "dumbbell.fill")
                }
                NavigationLink {
                    LiveWorkoutView()
                } label: {
                    Label("Экран тренировки на часах", systemImage: "applewatch")
                }
            } footer: {
                Text("Бег на дорожке и на улице запускается на часах и попадает сюда сам.")
            }
            if !programs.isEmpty {
                Section("Перед стартом") {
                    ForEach(programs) { record in
                        if let program = record.program {
                            NavigationLink {
                                WorkoutBriefView(program: program)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(program.title)
                                    Text("готовность, план и правила · ≈\(program.estimatedSeconds / 60) мин")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            if logs.isEmpty {
                Text("Пока нет тренировок.").foregroundStyle(.secondary)
            } else {
                Section("История") {
                    ForEach(logs) { log in
                        NavigationLink {
                            WorkoutDetailView(log: log)
                        } label: {
                            WorkoutRow(log: log)
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets { context.delete(logs[index]) }
                        try? context.save()
                    }
                }
            }
        }
    }
}

struct WorkoutRow: View {
    let log: WorkoutLog

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: log.isStrength ? "dumbbell.fill" : "figure.run")
                .foregroundStyle(log.isStrength ? .blue : .red)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(log.title)
                Text("\(log.start.formatted(date: .abbreviated, time: .shortened)) · \(formatClock(log.duration))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if log.avgHR > 0 {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(Int(log.avgHR)) уд/мин").font(.subheadline)
                    Text("макс. \(Int(log.maxHR))").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Программы

private struct ProgramList: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \ProgramRecord.sortIndex) private var records: [ProgramRecord]

    var body: some View {
        List {
            Section {
                ForEach(records) { record in
                    NavigationLink {
                        ProgramEditorView(record: record)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(record.title)
                            Text(subtitle(record)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                }
                .onDelete { offsets in
                    for index in offsets { context.delete(records[index]) }
                    SnapshotService.refresh()
                }
                .onMove { source, destination in
                    var ordered = records
                    ordered.move(fromOffsets: source, toOffset: destination)
                    for (index, record) in ordered.enumerated() { record.sortIndex = index }
                    SnapshotService.refresh()
                }
                NavigationLink {
                    ProgramEditorView(record: nil)
                } label: {
                    Label("Новая программа", systemImage: "plus")
                }
            } footer: {
                Text("Программы передаются на часы автоматически. На часах: Pulse Life → прокрутить вниз → «Тренировка».")
            }
        }
        .toolbar { EditButton() }
        .onAppear(perform: seedIfNeeded)
    }

    private func subtitle(_ record: ProgramRecord) -> String {
        let minutes = (record.program?.estimatedSeconds ?? 0) / 60
        return record.subtitle.isEmpty ? "≈\(minutes) мин" : "\(record.subtitle) · ≈\(minutes) мин"
    }

    private func seedIfNeeded() {
        guard records.isEmpty else { return }
        for (index, program) in TreadmillProgram.builtIn.enumerated() {
            context.insert(ProgramRecord(program: program, sortIndex: index))
        }
        SnapshotService.refresh()
    }
}
