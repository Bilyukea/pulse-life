import SwiftUI

/// Цвета экранов тренировки: тёмный «приборный» фон, лайм — в коридоре, оранжевый — выше, синий — ниже и ходьба.
enum PulseColors {
    static let ground = Color(red: 0.043, green: 0.055, blue: 0.067)
    static let card = Color(red: 0.082, green: 0.102, blue: 0.125)
    static let cardRaised = Color(red: 0.114, green: 0.141, blue: 0.173)
    static let line = Color(red: 0.165, green: 0.196, blue: 0.235)
    static let text = Color(red: 0.949, green: 0.961, blue: 0.969)
    static let soft = Color(red: 0.788, green: 0.820, blue: 0.851)
    static let muted = Color(red: 0.604, green: 0.651, blue: 0.698)
    static let inZone = Color(red: 0.722, green: 0.941, blue: 0.235)
    static let over = Color(red: 1.0, green: 0.541, blue: 0.239)
    static let under = Color(red: 0.353, green: 0.690, blue: 1.0)

    /// Цвет пульса относительно коридора.
    static func heartRate(_ bpm: Double?, low: Double, high: Double) -> Color {
        guard let bpm else { return muted }
        if bpm > high { return over }
        if bpm < low { return under }
        return inZone
    }
}

/// Шкала коридора: коридор занимает среднюю треть, белая метка — пульс сейчас, оранжевая — прогноз.
struct CorridorGauge: View {
    let value: Double?
    var forecast: Double? = nil
    let low: Double
    let high: Double
    var barHeight: CGFloat = 8

    private func position(_ v: Double, width: CGFloat) -> CGFloat {
        let span = max(high - low, 1) * 3
        let start = low - max(high - low, 1)
        let share = min(max((v - start) / span, 0), 1)
        return CGFloat(share) * width
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let left = position(low, width: width)
            let right = position(high, width: width)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.14))
                    .frame(height: barHeight)
                Rectangle()
                    .fill(PulseColors.inZone.opacity(0.55))
                    .frame(width: max(right - left, 1), height: barHeight)
                    .offset(x: left)
                if let forecast {
                    Rectangle()
                        .fill(PulseColors.over)
                        .frame(width: 2, height: barHeight + 8)
                        .offset(x: position(forecast, width: width) - 1)
                }
                if let value {
                    Capsule()
                        .fill(Color.white)
                        .frame(width: 4, height: barHeight + 10)
                        .offset(x: position(value, width: width) - 2)
                }
            }
            .frame(width: width, height: barHeight + 10, alignment: .leading)
        }
        .frame(height: barHeight + 10)
        .accessibilityElement()
        .accessibilityLabel("Коридор пульса \(Int(low))–\(Int(high))")
    }
}

/// Линия без осей: для темпа и профиля высоты на маленьком экране.
struct Sparkline: View {
    let values: [Double]
    var color: Color = .white
    var lineWidth: CGFloat = 2

    var body: some View {
        GeometryReader { geo in
            let lo = values.min() ?? 0
            let hi = values.max() ?? 1
            let span = max(hi - lo, 0.0001)
            Path { path in
                guard values.count > 1 else { return }
                for (index, value) in values.enumerated() {
                    let x = geo.size.width * CGFloat(index) / CGFloat(values.count - 1)
                    let y = geo.size.height * (1 - CGFloat((value - lo) / span))
                    if index == 0 {
                        path.move(to: CGPoint(x: x, y: y))
                    } else {
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                }
            }
            .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
        }
    }
}
