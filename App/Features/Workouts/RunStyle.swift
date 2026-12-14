import SwiftUI
import Charts

/// Экран тренировки в тёмном «приборном» стиле: прокрутка, тёмный фон и тёмная панель навигации.
struct RunScreen<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                content
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(PulseColors.ground.ignoresSafeArea())
        .foregroundStyle(PulseColors.text)
        .environment(\.colorScheme, .dark)
        .toolbarBackground(PulseColors.ground, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
    }
}

/// Карточка на экране тренировки.
struct RunCard<Content: View>: View {
    private let tint: Color
    private let content: Content

    init(tint: Color = PulseColors.card, @ViewBuilder content: () -> Content) {
        self.tint = tint
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            content
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

extension View {
    /// Узкие крупные цифры показателей.
    func numeral(_ size: CGFloat, weight: Font.Weight = .bold) -> some View {
        self.font(.system(size: size, weight: weight))
            .fontWidth(.condensed)
            .monospacedDigit()
    }

    /// Мелкая подпись прописными над блоком.
    func runCaption(_ color: Color = PulseColors.muted) -> some View {
        self.font(.caption.weight(.semibold))
            .kerning(0.8)
            .foregroundStyle(color)
    }
}

/// Плитка показателя.
struct RunTile: View {
    let title: String
    let value: String
    var note: String? = nil
    var highlighted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(highlighted ? PulseColors.ground : PulseColors.muted)
            Text(value)
                .numeral(34)
                .foregroundStyle(highlighted ? PulseColors.ground : PulseColors.text)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if let note {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(highlighted ? PulseColors.ground : PulseColors.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(highlighted ? PulseColors.inZone : PulseColors.card,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// Точка графика: минуты от старта по горизонтали.
struct RunPoint: Identifiable {
    let id: Int
    let x: Double
    let y: Double
}

/// Одна дорожка на общей оси времени.
struct LaneChart: View {
    let title: String
    let points: [RunPoint]
    var color: Color = PulseColors.text
    var band: ClosedRange<Double>? = nil
    let xMax: Double
    var reversed = false
    var height: CGFloat = 110

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(PulseColors.muted)
            Chart {
                if let band {
                    RectangleMark(xStart: .value("Начало", 0.0), xEnd: .value("Конец", max(xMax, 1)),
                                  yStart: .value("Низ", band.lowerBound), yEnd: .value("Верх", band.upperBound))
                        .foregroundStyle(PulseColors.inZone.opacity(0.18))
                }
                ForEach(points) { point in
                    LineMark(x: .value("Минута", point.x), y: .value("Значение", point.y))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 1.6))
                }
            }
            .chartXScale(domain: 0...max(xMax, 1))
            .chartYScale(domain: .automatic(includesZero: false, reversed: reversed))
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                    AxisGridLine().foregroundStyle(PulseColors.line)
                    AxisValueLabel().foregroundStyle(PulseColors.muted)
                }
            }
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine().foregroundStyle(PulseColors.line)
                    AxisValueLabel().foregroundStyle(PulseColors.muted)
                }
            }
            .frame(height: height)
        }
    }
}
