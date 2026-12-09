import SwiftUI

struct LaunchGalaxy: View {
    let isDrawn: Bool

    @Environment(\.colorScheme) private var colorScheme

    private var ink: Color {
        colorScheme == .dark ? Color(red: 0.77, green: 0.65, blue: 1) : Color(red: 0.34, green: 0.19, blue: 0.65)
    }

    var body: some View {
        ZStack {
            ForEach(0..<2) { arm in
                spiral(startAngle: Double(arm) * .pi)
                    .trim(from: 0, to: isDrawn ? 1 : 0)
                    .stroke(
                        ink.gradient,
                        style: StrokeStyle(lineWidth: 1.65, lineCap: .round, lineJoin: .round)
                    )
            }

            Circle()
                .fill(ink)
                .frame(width: 4, height: 4)
                .shadow(color: ink.opacity(0.65), radius: 6)

            Image(systemName: "sparkle")
                .font(.system(size: 11))
                .position(x: 77, y: 14)

            Image(systemName: "sparkle")
                .font(.system(size: 7))
                .position(x: 15, y: 49)
                .opacity(0.7)
        }
        .frame(width: 92, height: 64)
        .foregroundStyle(ink)
        .rotationEffect(.degrees(isDrawn ? -19 : 29))
        .opacity(isDrawn ? 1 : 0)
    }

    private func spiral(startAngle: Double) -> Path {
        Path { path in
            for step in 0...48 {
                let progress = Double(step) / 48
                let angle = startAngle + progress * 1.53 * .pi
                let radius = 6 + progress * 34
                let point = CGPoint(x: 46 + cos(angle) * radius, y: 32 + sin(angle) * radius * 0.57)
                if step == 0 {
                    path.move(to: point)
                } else {
                    path.addLine(to: point)
                }
            }
        }
    }
}
