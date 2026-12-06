import SaunaKit
import SwiftUI

/// Segmented glass bar: Sauna · Sanarium · Infrarot.
struct ModeBar: View {
    let model: SaunaModel

    var body: some View {
        let current = model.status?.mode
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(Mode.allCases, id: \.self) { mode in
                    let selected = mode == current
                    Button {
                        guard !selected else { return }
                        Task { await model.setMode(mode) }
                    } label: {
                        Text(mode.displayName)
                            .font(.subheadline.weight(selected ? .semibold : .regular))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(
                        selected ? .regular.tint(ModeTheme(mode).accent.opacity(0.55)).interactive() : .regular.interactive(),
                        in: .capsule)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .disabled(model.status == nil)
    }
}

#Preview {
    ModeBar(model: PreviewData.session(.heating).sauna)
        .padding()
        .background(ModeTheme(.sauna).background)
}
