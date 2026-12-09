import SaunaKit
import SwiftUI

/// 270° thermostat arc over the mode's temperature range. The knob marks the target;
/// the fill runs from the range's lower end towards it (`ringFraction` of the way).
/// Drag the knob or tap −/+ to change the target.
struct ThermostatRing: View {
    let status: StatusDTO?
    let presenter: StatusPresenter?
    let theme: ModeTheme
    let onSet: (Int) -> Void
    let onStep: (Int) -> Void

    @State private var dragValue: Int?

    private static let sweep = 270.0
    private static let startAngle = 135.0
    /// Everything inside the ring is drawn for a 300 pt ring and scales down with it (short phones,
    /// large text elsewhere on the screen), so the numbers never spill over the arc or the steppers.
    private static let designSide: CGFloat = 300

    private var range: ClosedRange<Int> { (status?.mode ?? .sauna).temperatureRange }

    /// Position of the target on the arc, 0...1.
    private var targetFraction: Double {
        guard let target = status?.targetTemperature else { return 0 }
        let span = Double(range.upperBound - range.lowerBound)
        return min(1, max(0, Double(target - range.lowerBound) / span))
    }

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            let scale = min(1, side / Self.designSide)
            let lineWidth = max(10, 18 * scale)
            let radius = (side - lineWidth) / 2 - 8
            let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
            ZStack {
                arc(to: 1, lineWidth: lineWidth)
                    .stroke(.white.opacity(0.12), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                arc(to: targetFraction * (presenter?.ringFraction ?? 0), lineWidth: lineWidth)
                    .stroke(
                        AngularGradient(colors: theme.arc, center: .center,
                                        startAngle: .degrees(Self.startAngle), endAngle: .degrees(Self.startAngle + Self.sweep)),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .animation(.easeOut(duration: 0.5), value: presenter?.ringFraction)
                centerText(scale)
                steppers(scale)
                    .offset(y: radius * 0.78)
                if status != nil {
                    knob(lineWidth: lineWidth)
                        .position(point(at: targetFraction, center: center, radius: radius))
                        .gesture(drag(center: center))
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Temperatur")
        .accessibilityValue(accessibilityValue)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onStep(1)
            case .decrement: onStep(-1)
            @unknown default: break
            }
        }
    }

    // MARK: parts

    private func arc(to fraction: Double, lineWidth: CGFloat) -> some Shape {
        Circle()
            .inset(by: lineWidth / 2 + 8)
            .trim(from: 0, to: 0.75 * fraction)
            .rotation(.degrees(Self.startAngle))
    }

    private func centerText(_ scale: CGFloat) -> some View {
        VStack(spacing: 6 * scale) {
            Text(status?.currentTemperature.map { "\($0)°" } ?? "–")
                .font(.system(size: 76 * scale, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
            if let presenter {
                Text(presenter.targetLine)
                    .font(.system(size: max(13, 20 * scale), weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(theme.accent)
                if let readiness = presenter.readinessLine {
                    Text(readiness)
                        .font(.system(size: max(12, 15 * scale)))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .lineLimit(1)
        .padding(.bottom, 24 * scale)
    }

    private func steppers(_ scale: CGFloat) -> some View {
        let glyph = Font.system(size: max(14, 20 * scale), weight: .semibold)
        let box = 28 * scale
        return GlassEffectContainer(spacing: 24 * scale) {
            HStack(spacing: 56 * scale) {
                Button { onStep(-1) } label: {
                    Image(systemName: "minus").font(glyph).frame(width: box, height: box)
                }
                .accessibilityLabel("Kälter")
                Button { onStep(1) } label: {
                    Image(systemName: "plus").font(glyph).frame(width: box, height: box)
                }
                .accessibilityLabel("Wärmer")
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
        }
        .disabled(status == nil)
    }

    private func knob(lineWidth: CGFloat) -> some View {
        Circle()
            .fill(.white)
            .frame(width: lineWidth + 10, height: lineWidth + 10)
            .shadow(color: theme.accent.opacity(0.8), radius: 8)
            .frame(width: 48, height: 48)   // comfortable hit area
            .contentShape(.circle)
    }

    // MARK: geometry

    private func point(at fraction: Double, center: CGPoint, radius: CGFloat) -> CGPoint {
        let angle = Angle.degrees(Self.startAngle + Self.sweep * fraction).radians
        return CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
    }

    private func drag(center: CGPoint) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { gesture in
                let value = temperature(at: gesture.location, center: center)
                guard value != dragValue else { return }
                dragValue = value
                onSet(value)
            }
            .onEnded { _ in dragValue = nil }
    }

    /// Angle around the centre → temperature in the mode's range (the gap snaps to the nearer end).
    private func temperature(at location: CGPoint, center: CGPoint) -> Int {
        var degrees = atan2(location.y - center.y, location.x - center.x) * 180 / .pi
        if degrees < 0 { degrees += 360 }
        var along = (degrees - Self.startAngle + 360).truncatingRemainder(dividingBy: 360)
        if along > Self.sweep { along = along - Self.sweep < (360 - Self.sweep) / 2 ? Self.sweep : 0 }
        let fraction = along / Self.sweep
        return range.lowerBound + Int((fraction * Double(range.upperBound - range.lowerBound)).rounded())
    }

    private var accessibilityValue: String {
        let current = status?.currentTemperature.map { "\($0) Grad" } ?? "unbekannt"
        return [current, presenter?.targetLine, presenter?.readinessLine].compactMap { $0 }.joined(separator: ", ")
    }
}

#Preview {
    let status = PreviewData.status(.heating)
    ThermostatRing(
        status: status, presenter: StatusPresenter(status: status, now: .now),
        theme: ModeTheme(status.mode), onSet: { _ in }, onStep: { _ in })
        .padding()
        .background(ModeTheme(status.mode).background)
}
