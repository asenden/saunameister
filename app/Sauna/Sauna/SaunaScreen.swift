import SaunaKit
import SwiftUI

/// Main screen (spec §6.1, direction "A · Ring"). Two columns above 700 pt width (iPad).
struct SaunaScreen: View {
    let session: AppSession
    @Binding var startRequest: StartRequest?
    @Environment(\.scenePhase) private var scenePhase
    /// Larger text (Dynamic Type) makes everything around the ring taller.
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1
    // Phone layout, measured: the ring gets the height the other parts leave over.
    @State private var phoneContentHeight: CGFloat = 0
    @State private var phoneRingHeight: CGFloat = 0
    @State private var floatingButtonHeight: CGFloat = 0

    private var model: SaunaModel { session.sauna }
    private var theme: ModeTheme { ModeTheme(model.status?.mode) }

    /// The status as shown: a target the user just chose appears before the bridge confirms it.
    private var shown: StatusDTO? {
        guard var status = model.status else { return nil }
        if let pending = model.pendingTarget {
            status.targetTemperature = pending
            status.targets[status.mode] = pending
        }
        return status
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            let presenter = shown.map { StatusPresenter(status: $0, now: context.date) }
            GeometryReader { geometry in
                ScrollView {
                    if geometry.size.width > 700 {
                        HStack(alignment: .top, spacing: 40) {
                            VStack(spacing: 24) {
                                header(presenter, showsTitle: true, showsCommandError: true)
                                ring(presenter)
                            }
                            .frame(maxWidth: .infinity)
                            VStack(spacing: 24) {
                                ModeBar(model: model)
                                    .commandsEnabled(acceptsCommands)
                                controls
                                mainButton
                            }
                            .frame(maxWidth: 420)
                            .padding(.top, 72)
                        }
                        .padding(32)
                    } else {
                        VStack(spacing: 16) {
                            header(presenter, showsTitle: false, showsCommandError: false)
                            ModeBar(model: model)
                                .commandsEnabled(acceptsCommands)
                            ring(presenter, maxSide: phoneRingSide(height: geometry.size.height))
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { phoneRingHeight = $0 }
                            controls
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { phoneContentHeight = $0 }
                    }
                }
                .scrollIndicators(.hidden)
                .safeAreaInset(edge: .bottom) {
                    // Phone: start/stop stays pinned above the tab bar, never below the fold.
                    if geometry.size.width <= 700 {
                        mainButton
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { floatingButtonHeight = $0 }
                    }
                }
                .overlay(alignment: .bottom) {
                    // phone: next to the finger, just above start/stop, and on top of the layout,
                    // so it never pushes the tiles beneath the button
                    // The cabin-check hint floats there too; the answer to a command replaces it.
                    if geometry.size.width <= 700, let text = model.error ?? presenter?.cabinCheckBanner {
                        floatingNote(text)
                            .padding(.horizontal, 20)
                            .padding(.bottom, floatingButtonHeight)
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: model.error)
                .animation(.easeInOut(duration: 0.2), value: presenter?.cabinCheckBanner)
            }
        }
        .background(theme.background)
        .task(id: scenePhase != .background) {
            // Polls while visible; leaving for the background cancels the loop.
            guard scenePhase != .background else { return }
            await model.runForegroundLoop()
        }
        .sheet(item: $startRequest) { request in
            StartSheet(request: request, coordinator: session.makeStartCoordinator(), model: model)
        }
    }

    // MARK: parts

    /// Phone: everything above the floating start/stop button has to fit without scrolling, so the
    /// ring gets what the other parts leave over (iPhone Duo and SE are much shorter than a Pro Max).
    /// The other parts are measured, so a banner (e.g. "offline") shrinks the ring instead of pushing
    /// the tiles beneath the floating button; before the first measurement an estimate stands in.
    private func phoneRingSide(height: CGFloat) -> CGFloat {
        let others: CGFloat
        if phoneContentHeight > 0, phoneRingHeight > 0, floatingButtonHeight > 0 {
            others = phoneContentHeight - phoneRingHeight + floatingButtonHeight
        } else {
            let hasLevels = model.status.map { $0.mode != .sauna } ?? false
            // status row, mode bar, tiles, floating button, gaps and padding
            others = (36 + 50 + 110 + 80 + (hasLevels ? 96 : 0)) * textScale + 3 * 16 + 24
        }
        return min(360, max(160, height - others))
    }

    private func header(_ presenter: StatusPresenter?, showsTitle: Bool, showsCommandError: Bool) -> some View {
        VStack(spacing: 10) {
            if showsTitle {
                // on phones the mode bar right below already names the mode
                Text(model.status?.mode.displayName ?? "Sauna")
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .contentTransition(.opacity)
            }
            HStack(spacing: 8) {
                Text(presenter?.chip ?? "Verbinde …")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .glassEffect(.regular.tint(theme.accent.opacity(0.25)), in: .capsule)
                if let stale = presenter?.staleLine {
                    Text(stale)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if model.isStale && model.error == nil {
                    ProgressView().controlSize(.small)
                }
            }
            ForEach(banners(presenter, includesCommandError: showsCommandError), id: \.self) { text in
                banner(text)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func banners(_ presenter: StatusPresenter?, includesCommandError: Bool) -> [String] {
        var texts: [String] = []
        // phones float the cabin-check hint above the start button instead (see body)
        if includesCommandError, let hint = presenter?.cabinCheckBanner { texts.append(hint) }
        if let banner = presenter?.bridgeBanner { texts.append(banner) }
        if includesCommandError, let error = model.error, !texts.contains(error) { texts.append(error) }
        return texts
    }

    private func banner(_ text: String) -> some View {
        // the cabin check is a step at the sauna, not a fault: door symbol and a calmer colour
        let isCabinCheck = text == StatusPresenter.cabinCheckText
        return Label(text, systemImage: isCabinCheck ? "door.left.hand.open" : "exclamationmark.triangle.fill")
            .font(.footnote.weight(.medium))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .glassEffect(.regular.tint((isCabinCheck ? Color.orange : .red).opacity(0.3)), in: .rect(cornerRadius: 16))
    }

    /// Phone: the answer to the last command, or the cabin-check hint, floating just above the
    /// start/stop button. It lets taps through to what lies beneath; the error disappears with the
    /// next good status, the hint once the cabin was checked at the panel.
    private func floatingNote(_ text: String) -> some View {
        let isCabinCheck = text == StatusPresenter.cabinCheckText
        return Label(text, systemImage: isCabinCheck ? "door.left.hand.open" : "exclamationmark.triangle.fill")
            .font(.footnote.weight(.medium))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .glassEffect(.regular.tint((isCabinCheck ? Color.orange : .red).opacity(0.45)), in: .rect(cornerRadius: 16))
            .allowsHitTesting(false)
    }

    private func ring(_ presenter: StatusPresenter?, maxSide: CGFloat = 360) -> some View {
        ThermostatRing(
            status: shown,
            presenter: presenter,
            theme: theme,
            onSet: { model.setTarget($0) },
            onStep: { model.adjustTarget(by: $0) }
        )
        .frame(maxWidth: maxSide)
        .commandsEnabled(acceptsCommands)
    }

    private var controls: some View {
        VStack(spacing: 20) {
            if let status = model.status, status.mode != .sauna {
                LevelDots(
                    title: status.mode == .sanarium ? "Feuchte" : "IR-Intensität",
                    level: status.mode == .sanarium ? status.humLevel : status.irLevel,
                    accent: theme.accent
                ) { level in Task { await model.setLevel(level) } }
            }
            ControlTiles(model: model, accent: theme.accent)
        }
        .commandsEnabled(acceptsCommands)
    }

    private var mainButton: some View {
        MainButton(
            isOn: isOn,
            accent: theme.accent,
            onStart: { startRequest = StartRequest(autoStart: true) },
            onStartLater: { startRequest = StartRequest(scheduled: true) },
            onStop: { Task { await model.stop() } }
        )
    }

    /// Offline (or unknown) only the main button works: Klafs cannot reach the cabin.
    private var acceptsCommands: Bool {
        StatusPresenter.acceptsCommands(model.status?.state)
    }

    /// Start only when the sauna is definitely off; otherwise (also offline or unknown) the main button stops.
    private var isOn: Bool {
        !StatusPresenter.offersStart(model.status?.state)
    }
}

private extension View {
    /// Dimmed and untouchable while the sauna cannot take commands (taps and glass highlights included).
    func commandsEnabled(_ enabled: Bool) -> some View {
        self.allowsHitTesting(enabled)
            .opacity(enabled ? 1 : 0.4)
            .accessibilityHint(enabled ? "" : "Nicht verfügbar, solange die Sauna offline ist")
    }
}

#Preview("Aus") {
    SaunaScreen(session: PreviewData.session(.off), startRequest: .constant(nil))
}

#Preview("Heizt auf") {
    SaunaScreen(session: PreviewData.session(.heating), startRequest: .constant(nil))
}

#Preview("Bereit") {
    SaunaScreen(session: PreviewData.session(.ready), startRequest: .constant(nil))
}

#Preview("Offline") {
    SaunaScreen(session: PreviewData.session(.offline), startRequest: .constant(nil))
}

#Preview("Veraltet") {
    SaunaScreen(session: PreviewData.session(.stale), startRequest: .constant(nil))
}

#Preview("Dienstfehler") {
    SaunaScreen(session: PreviewData.session(.bridgeError), startRequest: .constant(nil))
}

#Preview("Kurzer Bildschirm", traits: .fixedLayout(width: 540, height: 800)) {
    SaunaScreen(session: PreviewData.session(.off), startRequest: .constant(nil))
}

#Preview("iPad", traits: .fixedLayout(width: 1180, height: 820)) {
    SaunaScreen(session: PreviewData.session(.heating), startRequest: .constant(nil))
}
