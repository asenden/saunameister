import SwiftUI

/// Humidity (Sanarium) or IR intensity (Infrarot) as ten dots; tapping a dot sets that level.
struct LevelDots: View {
    let title: String
    let level: Int
    let accent: Color
    let onSet: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                Spacer()
                Text("Stufe \(level)").monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.subheadline)
            HStack(spacing: 0) {
                ForEach(1...10, id: \.self) { step in
                    Button { onSet(step) } label: {
                        Circle()
                            .fill(step <= level ? accent : .white.opacity(0.18))
                            .frame(width: 16, height: 16)
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stufe \(step)")
                }
            }
        }
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .accessibilityElement(children: .contain)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onSet(min(level + 1, 10))
            case .decrement: onSet(max(level - 1, 1))
            @unknown default: break
            }
        }
    }
}

#Preview {
    LevelDots(title: "Feuchte", level: 6, accent: ModeTheme(.sanarium).accent) { _ in }
        .padding()
        .background(ModeTheme(.sanarium).background)
}
