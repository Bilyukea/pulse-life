import SwiftUI
import SwiftData

/// Шаг программы в удобном для редактирования виде.
struct EditableStep: Identifiable, Hashable {
    var id = UUID()
    var isBlock: Bool
    var blockMinutes: Int
    var segments: [Segment]

    init(_ step: ProgramStep) {
        switch step {
        case .single(let segment):
            isBlock = false
            blockMinutes = 30
            segments = [segment]
        case .repeating(_, let segs, let total):
            isBlock = true
            blockMinutes = max(1, total / 60)
            segments = segs.isEmpty ? [.newDefault(.run)] : segs
        }
    }

    init(block: Bool) {
        isBlock = block
        blockMinutes = 30
        segments = block ? [.newDefault(.run), .newDefault(.walk)] : [.newDefault(.run)]
    }

    var step: ProgramStep {
        if isBlock {
            return .repeating(id: id.uuidString, segments: segments, totalSeconds: blockMinutes * 60)
        }
        return .single(segments.first ?? .newDefault(.run))
    }
}

extension Segment {
    static func newDefault(_ kind: Kind) -> Segment {
        switch kind {
        case .run:
            return Segment(id: UUID().uuidString, name: "Бег", kind: .run, speed: 6.0, incline: 1,
                           exit: ExitRule(maxSeconds: 300))
        case .walk:
            return Segment(id: UUID().uuidString, name: "Ходьба", kind: .walk, speed: 5.0, incline: 1,
                           exit: ExitRule(maxSeconds: 120))
        case .warmup:
            return Segment(id: UUID().uuidString, name: "Разминка", kind: .warmup, speed: 5.0, incline: 1,
                           exit: ExitRule(maxSeconds: 300))
        case .recovery:
            return Segment(id: UUID().uuidString, name: "Восстановление", kind: .recovery, speed: 4.5, incline: 0,
                           exit: ExitRule(maxSeconds: 120))
        case .cooldown:
            return Segment(id: UUID().uuidString, name: "Заминка", kind: .cooldown, speed: 4.5, incline: 0,
                           exit: ExitRule(maxSeconds: 300))
        }
    }
}

struct ProgramEditorView: View {
    let record: ProgramRecord?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query private var allRecords: [ProgramRecord]

    @State private var title: String
    @State private var subtitle: String
    @State private var steps: [EditableStep]

    init(record: ProgramRecord?) {
        self.record = record
        let program = record?.program
        _title = State(initialValue: program?.title ?? "Новая программа")
        _subtitle = State(initialValue: program?.subtitle ?? "")
        _steps = State(initialValue: program?.steps.map { EditableStep($0) } ?? [
            EditableStep(.single(.newDefault(.warmup))),
            EditableStep(block: true),
            EditableStep(.single(.newDefault(.cooldown))),
        ])
    }

    private var estimatedMinutes: Int {
        let program = TreadmillProgram(id: "", title: "", subtitle: "", steps: steps.map(\.step))
        return program.estimatedSeconds / 60
    }

    var body: some View {
        Form {
            Section("Программа") {
                TextField("Название", text: $title)
                TextField("Описание", text: $subtitle)
            }
            Section {
                ForEach($steps) { $step in
                    NavigationLink {
                        StepEditor(step: $step)
                    } label: {
                        StepSummary(step: step)
                    }
                }
                .onDelete { steps.remove(atOffsets: $0) }
                .onMove { steps.move(fromOffsets: $0, toOffset: $1) }
                Menu {
                    Button("Отрезок") { steps.append(EditableStep(block: false)) }
                    Button("Блок повторов") { steps.append(EditableStep(block: true)) }
                } label: {
                    Label("Добавить шаг", systemImage: "plus")
                }
            } header: {
                HStack {
                    Text("Шаги")
                    Spacer()
                    EditButton().font(.caption)
                }
            } footer: {
                Text("Примерно \(estimatedMinutes) мин. Блок повторяет свои отрезки по кругу, пока не истечёт его время.")
            }
        }
        .navigationTitle(title.isEmpty ? "Программа" : title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Сохранить", action: save)
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || steps.isEmpty)
            }
        }
    }

    private func save() {
        let program = TreadmillProgram(
            id: record?.programID ?? UUID().uuidString,
            title: title.trimmingCharacters(in: .whitespaces),
            subtitle: subtitle.trimmingCharacters(in: .whitespaces),
            steps: steps.map(\.step))
        if let record {
            record.update(program)
        } else {
            context.insert(ProgramRecord(program: program, sortIndex: allRecords.count))
        }
        SnapshotService.refresh()
        dismiss()
    }
}

private struct StepSummary: View {
    let step: EditableStep

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if step.isBlock {
                Text("Блок \(step.blockMinutes) мин").font(.headline)
                ForEach(step.segments) { segment in
                    Text(line(segment)).font(.caption).foregroundStyle(.secondary)
                }
            } else if let segment = step.segments.first {
                Text(segment.name).font(.headline)
                Text(line(segment)).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func line(_ segment: Segment) -> String {
        var parts = ["\(segment.name): \(segment.speed.short) км/ч · \(segment.incline.short)%"]
        let exit = segment.exit.summary
        if !exit.isEmpty { parts.append(exit) }
        if let corridor = segment.corridorSummary { parts.append(corridor) }
        return parts.joined(separator: " · ")
    }
}

private struct StepEditor: View {
    @Binding var step: EditableStep

    var body: some View {
        if step.isBlock {
            Form {
                Section {
                    Stepper(value: $step.blockMinutes, in: 1...120) {
                        LabeledContent("Длительность блока", value: "\(step.blockMinutes) мин")
                    }
                }
                Section("Отрезки круга") {
                    ForEach($step.segments) { $segment in
                        NavigationLink {
                            Form { SegmentFields(segment: $segment) }
                                .navigationTitle(segment.name)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(segment.name)
                                Text("\(segment.speed.short) км/ч · \(segment.incline.short)% · \(segment.exit.summary)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { offsets in
                        if step.segments.count > offsets.count { step.segments.remove(atOffsets: offsets) }
                    }
                    Button("Добавить отрезок") { step.segments.append(.newDefault(.walk)) }
                }
            }
            .navigationTitle("Блок повторов")
        } else {
            Form { SegmentFields(segment: $step.segments[0]) }
                .navigationTitle(step.segments.first?.name ?? "Отрезок")
        }
    }
}

/// Поля одного отрезка.
private struct SegmentFields: View {
    @Binding var segment: Segment

    var body: some View {
        Section("Отрезок") {
            TextField("Название", text: $segment.name)
            Picker("Тип", selection: $segment.kind) {
                ForEach(Segment.Kind.allCases) { Text($0.title).tag($0) }
            }
            Stepper(value: $segment.speed, in: 0...20, step: 0.1) {
                LabeledContent("Скорость", value: "\(segment.speed.short) км/ч")
            }
            Stepper(value: $segment.incline, in: 0...15, step: 0.5) {
                LabeledContent("Наклон", value: "\(segment.incline.short)%")
            }
        }
        Section {
            Toggle("По времени", isOn: $segment.exit.maxSeconds.isPresent(default: 300))
            if segment.exit.maxSeconds != nil {
                Stepper(value: $segment.exit.maxSeconds.unwrapped(default: 300), in: 30...3600, step: 30) {
                    LabeledContent("Длительность", value: formatClock(Double(segment.exit.maxSeconds ?? 0)))
                }
            }
            Toggle("Когда пульс выше", isOn: $segment.exit.hrAbove.isPresent(default: 150))
            if segment.exit.hrAbove != nil {
                Stepper(value: $segment.exit.hrAbove.unwrapped(default: 150), in: 80...200) {
                    LabeledContent("Порог", value: "\(segment.exit.hrAbove ?? 0) уд/мин")
                }
            }
            Toggle("Когда пульс ниже", isOn: $segment.exit.hrBelow.isPresent(default: 125))
            if segment.exit.hrBelow != nil {
                Stepper(value: $segment.exit.hrBelow.unwrapped(default: 125), in: 60...180) {
                    LabeledContent("Порог", value: "\(segment.exit.hrBelow ?? 0) уд/мин")
                }
            }
        } header: {
            Text("Переход к следующему отрезку")
        } footer: {
            Text("Если заданы и время, и пульс, переход — по тому, что наступит раньше.")
        }
        Section {
            Toggle("Нижняя граница", isOn: $segment.corridorLow.isPresent(default: 125))
            if segment.corridorLow != nil {
                Stepper(value: $segment.corridorLow.unwrapped(default: 125), in: 60...200) {
                    LabeledContent("Не ниже", value: "\(segment.corridorLow ?? 0) уд/мин")
                }
            }
            Toggle("Верхняя граница", isOn: $segment.corridorHigh.isPresent(default: 140))
            if segment.corridorHigh != nil {
                Stepper(value: $segment.corridorHigh.unwrapped(default: 140), in: 60...200) {
                    LabeledContent("Не выше", value: "\(segment.corridorHigh ?? 0) уд/мин")
                }
            }
        } header: {
            Text("Коридор пульса")
        } footer: {
            Text("Вне коридора часы вибрируют и подсказывают: снизить скорость или прибавить. Z2 — 125–140.")
        }
    }
}

extension Binding where Value == Int? {
    func isPresent(default value: Int) -> Binding<Bool> {
        Binding<Bool>(
            get: { self.wrappedValue != nil },
            set: { self.wrappedValue = $0 ? (self.wrappedValue ?? value) : nil })
    }

    func unwrapped(default value: Int) -> Binding<Int> {
        Binding<Int>(
            get: { self.wrappedValue ?? value },
            set: { self.wrappedValue = $0 })
    }
}
