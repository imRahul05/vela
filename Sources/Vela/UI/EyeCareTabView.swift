import SwiftUI
import VelaCore

/// Lean, reuse-first Eye Care tab inside the Vela notch.
/// Reuses `selectablePill`, `capsuleChip`, `roundedFill`, `Sparkline`, and `UsageBar`.
struct EyeCareTabView: View {
    @Bindable var store: VelaStore

    private let accent = Color(hex: "#22D3EE")
    private let warm = Color(hex: "#F59E0B")
    private let ok = Color(hex: "#34D399")

    private var s: EyeCareSettings { store.eyeCareSettings }
    private var snap: EyeCareSnapshot { store.eyeCareSnapshot }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            headerRow

            if !s.isEnabled {
                disabledBanner
            } else {
                HStack(alignment: .top, spacing: 8) {
                    displayCard
                    ambientAndBreakColumn
                }
                optionsRow
            }
        }
        .onAppear { store.refreshEyeCareDisplays() }
    }

    // MARK: - Header (Master Enable/Disable + Mode Pills + Comfort Badge)

    private var headerRow: some View {
        HStack(spacing: 6) {
            Button {
                store.eyeCareSettings.isEnabled.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: s.isEnabled ? "eye.fill" : "eye.slash")
                    Text(s.isEnabled ? "On" : "Paused")
                }
                .font(.system(size: 10, weight: .semibold))
                .selectablePill(s.isEnabled, tint: ok)
            }
            .buttonStyle(.plain)

            if s.isEnabled {
                ForEach(EyeCareMode.allCases) { mode in
                    Button {
                        store.eyeCareSettings.mode = mode
                    } label: {
                        Text(mode.label)
                            .font(.system(size: 10, weight: .medium))
                            .selectablePill(s.mode == mode, tint: accent)
                    }
                    .buttonStyle(.plain)
                    .help(mode.hint)
                }
            }

            Spacer(minLength: 4)

            if s.isEnabled {
                Text(comfortLabel)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(snap.isGlareRisk ? warm : ok)
                    .capsuleFill((snap.isGlareRisk ? warm : ok).opacity(0.16), h: 7, v: 3)
            }
        }
    }

    private var comfortLabel: String {
        if snap.isGlareRisk { return "Glare Risk" }
        if snap.usingSolarFallback { return "Solar Mode" }
        if let lux = snap.lux { return "\(Int(lux.rounded())) lx" }
        return "Optimal"
    }

    private var disabledBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "eye.slash")
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.5))
            VStack(alignment: .leading, spacing: 2) {
                Text("Eye Care is paused")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))
                Text("0% CPU, sensors off, display gamma restored. Tap On to resume or remove from + Plugins.")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.52))
            }
            Spacer()
        }
        .roundedFill(Color.white.opacity(0.05), radius: 10, h: 10, v: 10)
    }

    // MARK: - Left Card: Dynamic Display Controls + Presets

    private var displayCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(snap.hasExternalDDC ? "External Monitor (DDC/CI)" : "Display Warmth")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                Text(snap.hasExternalDDC ? "VCP 0x10" : "Gamma LUT")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.42))
            }

            if snap.hasExternalDDC {
                sliderRow(
                    title: "Brightness",
                    valueText: "\(s.brightness)%",
                    value: Binding(
                        get: { Double(store.eyeCareSettings.brightness) },
                        set: { store.setEyeCareBrightness(Int($0.rounded())) }
                    ),
                    tint: accent
                )
                sliderRow(
                    title: "Contrast",
                    valueText: "\(s.contrast)%",
                    value: Binding(
                        get: { Double(store.eyeCareSettings.contrast) },
                        set: { store.setEyeCareContrast(Int($0.rounded())) }
                    ),
                    tint: accent
                )
            }

            sliderRow(
                title: "Warmth",
                valueText: "\(EyeCareMath.warmthKelvin(s.warmth))K",
                value: Binding(
                    get: { Double(store.eyeCareSettings.warmth) },
                    set: { store.eyeCareSettings.warmth = Int($0.rounded()) }
                ),
                tint: warm
            )

            HStack(spacing: 4) {
                ForEach(EyeCarePreset.allCases) { preset in
                    Button {
                        store.applyEyeCarePreset(preset)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: preset.sfSymbol)
                            Text(preset.label)
                        }
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.82))
                        .capsuleChip(Color.white.opacity(0.08), h: 7, v: 3.5)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .roundedFill(Color.white.opacity(0.055), radius: 10, h: 10, v: 9)
    }

    private func sliderRow(title: String, valueText: String, value: Binding<Double>, tint: Color) -> some View {
        VStack(spacing: 2) {
            HStack {
                Text(title)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.6))
                Spacer()
                Text(valueText)
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.88))
            }
            Slider(value: value, in: 0...100, step: 1)
                .controlSize(.mini)
                .tint(tint)
        }
    }

    // MARK: - Right Column: Ambient Light Sparkline + 20-20-20 Break

    private var ambientAndBreakColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Ambient Light Card (reuses SystemStats's Sparkline)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(snap.usingSolarFallback ? "Solar Curve" : "Ambient Light")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                    Spacer()
                    Text(snap.lux.map { "\(Int($0.rounded())) lx" } ?? "Lid closed")
                        .font(.system(size: 9.5, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                }
                if snap.luxHistory.count > 1 {
                    Sparkline(values: snap.luxHistory, color: accent)
                } else {
                    Text(s.mode.hint)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.48))
                        .lineLimit(2)
                        .frame(height: 26, alignment: .center)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .roundedFill(Color.white.opacity(0.055), radius: 10, h: 10, v: 8)

            // 20-20-20 Break Card (reuses SystemStats's UsageBar)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(snap.isResting ? "Look 20 ft away" : "20-20-20 Break")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(snap.isResting ? ok : .white.opacity(0.88))
                    Spacer()
                    Text(breakReadout)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(ok)
                }
                UsageBar(fraction: breakProgress, color: ok)
                HStack(spacing: 5) {
                    Button { store.startEyeCareBreakNow() } label: {
                        Text("Rest 20s")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(ok)
                            .capsuleChip(ok.opacity(0.16), h: 7, v: 3)
                    }
                    .buttonStyle(.plain)

                    Button { store.snoozeEyeCareBreak() } label: {
                        Text("+5m")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.75))
                            .capsuleChip(Color.white.opacity(0.08), h: 7, v: 3)
                    }
                    .buttonStyle(.plain)

                    Button { store.resetEyeCareBreak() } label: {
                        Text("Reset")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.58))
                            .capsuleChip(Color.white.opacity(0.06), h: 7, v: 3)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .roundedFill(Color.white.opacity(0.055), radius: 10, h: 10, v: 8)
        }
        .frame(maxWidth: .infinity)
    }

    private var breakReadout: String {
        if !s.breaksEnabled { return "Off" }
        if snap.isResting { return "\(snap.restSecondsRemaining)s" }
        if snap.isPausedByIdle { return "Idle" }
        let m = snap.breakSecondsRemaining / 60
        let sec = snap.breakSecondsRemaining % 60
        return String(format: "%02d:%02d", m, sec)
    }

    private var breakProgress: Double {
        guard s.breaksEnabled else { return 0 }
        if snap.isResting { return Double(snap.restSecondsRemaining) / 20.0 }
        let total = max(60, s.breakIntervalMinutes * 60)
        return min(1, max(0, Double(total - snap.breakSecondsRemaining) / Double(total)))
    }

    // MARK: - Bottom Compact Toggles (All Individually Disableable)

    private var optionsRow: some View {
        HStack(spacing: 5) {
            optionPill("Breaks", active: s.breaksEnabled, tint: ok) { store.eyeCareSettings.breaksEnabled.toggle() }
            optionPill("Glare Alert", active: s.glareAlertEnabled, tint: warm) { store.eyeCareSettings.glareAlertEnabled.toggle() }
            optionPill("Sunset Warmth", active: s.sunsetWarmthEnabled, tint: warm) { store.eyeCareSettings.sunsetWarmthEnabled.toggle() }
            if snap.externalDisplayName != nil {
                optionPill("MacBook", active: s.applyWarmthToBuiltIn, tint: warm) { store.eyeCareSettings.applyWarmthToBuiltIn.toggle() }
            }
            optionPill("Wing", active: s.miniIndicatorEnabled, tint: accent) { store.eyeCareSettings.miniIndicatorEnabled.toggle() }
            Spacer(minLength: 0)
        }
    }

    private func optionPill(_ title: String, active: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9.5, weight: .medium))
                .selectablePill(active, tint: tint)
        }
        .buttonStyle(.plain)
    }
}
