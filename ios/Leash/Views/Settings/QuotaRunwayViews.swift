import SwiftUI

/// Precision horizontal runway bar showing:
/// - Solid fill (`0 → usedFraction`): actual consumption in the current window
/// - Crisp diagonal hatch (`usedFraction → min(1, projectedEndUsedFraction)`): projected consumption by reset
/// - Vertical hairline needle (`elapsedFraction`): where current time sits in the window
/// When the solid bar crosses right of the time needle, burn rate exceeds sustainable pace.
struct QuotaRunwayBar: View {
    let forecast: QuotaWindowForecast
    var barHeight: CGFloat = 6

    private var fillColor: Color {
        switch forecast.severity {
        case .critical: return Theme.danger
        case .warning: return Theme.attention
        case .caution: return UsageFormat.agentTint(forecast.agent)
        case .healthy: return UsageFormat.agentTint(forecast.agent)
        case .neutral: return Theme.textSecondary.opacity(0.65)
        }
    }

    private var hatchColor: Color {
        switch forecast.severity {
        case .critical: return Theme.danger
        case .warning: return Theme.attention
        default: return UsageFormat.agentTint(forecast.agent)
        }
    }

    var body: some View {
        Canvas { ctx, size in
            let trackY = (size.height - barHeight) / 2
            let trackRect = CGRect(x: 0, y: trackY, width: size.width, height: barHeight)
            let trackPath = Path(roundedRect: trackRect, cornerRadius: barHeight / 2, style: .continuous)

            // 1. Calm neutral track
            ctx.fill(trackPath, with: .color(Theme.textTertiary.opacity(0.14)))

            let used = max(0, min(1, forecast.usedFraction))
            let usedW = size.width * used

            // 2. Projected extension zone (diagonal architectural hatch)
            if let proj = forecast.projectedEndUsedFraction, proj > used + 0.005 {
                let endX = size.width * min(1, proj)
                let hatchRect = CGRect(x: usedW, y: trackY, width: max(0, endX - usedW), height: barHeight)
                ctx.drawLayer { layer in
                    layer.clip(to: trackPath)
                    layer.clip(to: Path(hatchRect))
                    layer.fill(Path(hatchRect), with: .color(hatchColor.opacity(0.11)))
                    var stripes = Path()
                    let step: CGFloat = 5
                    var x = hatchRect.minX - barHeight
                    while x < hatchRect.maxX + barHeight {
                        stripes.move(to: CGPoint(x: x, y: trackY + barHeight + 1))
                        stripes.addLine(to: CGPoint(x: x + barHeight + 1, y: trackY - 1))
                        x += step
                    }
                    layer.stroke(stripes, with: .color(hatchColor.opacity(0.42)), lineWidth: 1.1)
                }
            }

            // 3. Solid consumed bar
            if usedW > 0.5 {
                let solidRect = CGRect(x: 0, y: trackY, width: max(barHeight * 0.65, usedW), height: barHeight)
                ctx.drawLayer { layer in
                    layer.clip(to: trackPath)
                    layer.fill(Path(solidRect), with: .color(fillColor.opacity(0.92)))
                }
            }

            // 4. Right-edge wall marker when projected to deplete before reset
            if let proj = forecast.projectedEndUsedFraction, proj > 1.001, used < 0.995 {
                let capRect = CGRect(x: max(0, size.width - 2.5), y: trackY, width: 2.5, height: barHeight)
                ctx.drawLayer { layer in
                    layer.clip(to: trackPath)
                    layer.fill(Path(capRect), with: .color(Theme.danger))
                }
            }

            // 5. Crisp vertical "Now" elapsed-time needle
            if let el = forecast.elapsedFraction, el > 0.008, el < 0.992 {
                let nx = min(max(1.5, size.width * el), size.width - 1.5)
                let needleH = barHeight + 6
                let ny = (size.height - needleH) / 2
                let haloRect = CGRect(x: nx - 1.6, y: ny, width: 3.2, height: needleH)
                ctx.fill(Path(roundedRect: haloRect, cornerRadius: 1.5), with: .color(Theme.bgRaised.opacity(0.85)))
                let needleRect = CGRect(x: nx - 0.75, y: ny, width: 1.5, height: needleH)
                ctx.fill(Path(roundedRect: needleRect, cornerRadius: 0.75), with: .color(Theme.textPrimary.opacity(0.78)))
            }
        }
        .frame(height: barHeight + 6)
        .accessibilityHidden(true)
    }
}

/// Shared localized text formatting for a `QuotaWindowForecast`.
enum QuotaForecastCopy {
    static func outcomeText(_ f: QuotaWindowForecast, now: Date) -> String {
        switch f.outcome {
        case .depleting(let at, let inSec, _):
            let clock = ForecastFormat.clock(at, now: now)
            let dur = ForecastFormat.duration(inSec)
            return String(localized: "Est. empty \(clock) (in \(dur))")
        case .surviving(let remFrac, let remUsd):
            let pct = Int((remFrac * 100).rounded())
            let usd = ForecastFormat.capUsd(remUsd)
            return String(localized: "Est. \(pct)% left at reset (≈ \(usd))")
        case .exhausted:
            return String(localized: "Exhausted")
        case .idle(let hasReset):
            if hasReset {
                let usd = ForecastFormat.capUsd(f.capUsd)
                return String(localized: "Est. 100% left at reset (≈ \(usd))")
            }
            return String(localized: "Full capacity")
        case .warmingUp(let usedFrac):
            let pct = Int((usedFrac * 100).rounded())
            return String(localized: "Measuring pace · \(pct)% used")
        case .resetting:
            return String(localized: "Resetting now")
        case .ledgerOnly(let spend, let cap, let runway):
            if spend <= 0.001 {
                return String(localized: "No spend in \(f.fullWindowLabel.lowercased()) window")
            }
            if spend >= cap {
                return String(localized: "Over \(ForecastFormat.capUsd(cap)) reference cap")
            }
            if let r = runway {
                let dur = ForecastFormat.duration(r)
                return String(localized: "~\(dur) runway at \(f.shortWindowLabel) pace")
            }
            return String(localized: "Within reference budget")
        }
    }

    static func resetCaption(_ f: QuotaWindowForecast) -> String {
        if !f.hasLiveQuota {
            return f.window == "weekly" ? String(localized: "Rolling 7d") : String(localized: "Rolling 5h")
        }
        if let rem = f.timeRemaining {
            if rem <= 0 { return String(localized: "Resetting") }
            let dur = ForecastFormat.duration(rem)
            return String(localized: "Resets in \(dur)")
        }
        return String(localized: "Idle")
    }

    static func velocityLine(_ f: QuotaWindowForecast) -> String? {
        if !f.hasLiveQuota {
            guard f.windowSpendUsd > 0.001, let burn = f.burnUsdPerUnit else {
                return String(localized: "\(f.windowTurns) turns")
            }
            let rate = "\(UsageFormat.usd(burn))\(f.unitSuffix)"
            return String(localized: "\(rate) avg · \(f.windowTurns) turns")
        }
        guard let burnUsd = f.burnUsdPerUnit, let burnPct = f.burnPctPerUnit, burnPct > 0.05 else {
            if f.windowSpendUsd > 0.001 {
                return String(localized: "Ledger \(UsageFormat.usd(f.windowSpendUsd)) · \(f.windowTurns) turns")
            }
            return nil
        }
        let usdPart = "\(UsageFormat.usd(burnUsd))\(f.unitSuffix)"
        let pctPart = ForecastFormat.pctRate(burnPct, unitSuffix: f.unitSuffix)
        if let pace = f.paceRatio, pace > 0.01 {
            return "\(usdPart) · \(pctPart) · \(ForecastFormat.pace(pace))"
        }
        return "\(usdPart) · \(pctPart)"
    }
}

/// Tactile, zero-clutter calibration control for dynamically adjusting a window's estimated USD value.
struct QuotaCapCalibrationView: View {
    let forecast: QuotaWindowForecast
    let onPreview: (QuotaBudgetAdjustment) -> Void
    let onCommit: (QuotaBudgetAdjustment) -> Void
    var onDismiss: (() -> Void)? = nil

    @State private var isCustom: Bool
    @State private var sliderValue: Double
    @State private var textValue: String
    @State private var commitTask: Task<Void, Never>?

    init(
        forecast: QuotaWindowForecast,
        onPreview: @escaping (QuotaBudgetAdjustment) -> Void,
        onCommit: @escaping (QuotaBudgetAdjustment) -> Void,
        onDismiss: (() -> Void)? = nil
    ) {
        self.forecast = forecast
        self.onPreview = onPreview
        self.onCommit = onCommit
        self.onDismiss = onDismiss
        let initial = max(1, forecast.capUsd)
        _isCustom = State(initialValue: forecast.capSource == .custom)
        _sliderValue = State(initialValue: initial)
        _textValue = State(initialValue: Self.formatEditable(initial))
    }

    private var titleText: String {
        let sameName = forecast.poolLabel.caseInsensitiveCompare(forecast.agentLabel) == .orderedSame
            || forecast.poolId == forecast.agent
        if sameName {
            return "\(forecast.agentLabel) · \(forecast.fullWindowLabel)"
        }
        return "\(forecast.agentLabel) · \(forecast.poolLabel) · \(forecast.fullWindowLabel)"
    }

    private var stepSize: Double {
        if sliderValue < 20 { return 1 }
        if sliderValue < 100 { return 5 }
        return 10
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                AgentIcon(agent: forecast.agent, size: 15)
                Text(verbatim: titleText)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let onDismiss {
                    Button(action: onDismiss) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if forecast.hasLiveQuota {
                Picker("Mode", selection: $isCustom) {
                    Text("Auto").tag(false)
                    Text("Custom").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: isCustom) { _, custom in
                    if !custom {
                        commitTask?.cancel()
                        onPreview(.auto)
                        onCommit(.auto)
                        let autoVal = forecast.impliedCapUsd ?? forecast.observedCapUsd ?? forecast.baselineCapUsd
                        sliderValue = autoVal
                        textValue = Self.formatEditable(autoVal)
                    } else {
                        applyValue(sliderValue, commitNow: true)
                    }
                }
            }

            // Hero editable USD cap + +/- nudges
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Text(verbatim: "≈ $")
                        .font(.system(size: 18, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.textSecondary)
                    TextField("20", text: $textValue)
                        .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Theme.textPrimary)
                        .textFieldStyle(.plain)
                        #if os(iOS)
                        .keyboardType(.decimalPad)
                        #endif
                        .onChange(of: textValue) { _, raw in
                            if let parsed = Double(raw.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)),
                               parsed.isFinite, parsed >= 0.5, parsed <= 100_000 {
                                if abs(parsed - sliderValue) > 0.01 {
                                    sliderValue = parsed
                                    isCustom = true
                                    onPreview(.custom(parsed))
                                    scheduleCommit(.custom(parsed))
                                }
                            }
                        }
                        .onSubmit {
                            if let parsed = Double(textValue.trimmingCharacters(in: .whitespaces)),
                               parsed.isFinite, parsed >= 0.5, parsed <= 100_000 {
                                applyValue(parsed, commitNow: true)
                            }
                        }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline) }

                nudgeButton(systemImage: "minus") {
                    let next = max(1, (sliderValue - stepSize).rounded())
                    applyValue(next, commitNow: true)
                }
                nudgeButton(systemImage: "plus") {
                    let next = min(100_000, (sliderValue + stepSize).rounded())
                    applyValue(next, commitNow: true)
                }
            }

            // Smooth dynamic slider
            Slider(
                value: Binding(
                    get: { min(max(sliderValue, forecast.sliderBounds.lowerBound), forecast.sliderBounds.upperBound) },
                    set: { newVal in
                        let snapped = newVal < 20 ? newVal.rounded() : (newVal / 5).rounded() * 5
                        sliderValue = max(1, snapped)
                        textValue = Self.formatEditable(sliderValue)
                        isCustom = true
                        onPreview(.custom(sliderValue))
                    }
                ),
                in: forecast.sliderBounds
            ) { editing in
                if !editing {
                    commitTask?.cancel()
                    onCommit(.custom(sliderValue))
                }
            }
            .tint(UsageFormat.agentTint(forecast.agent))

            // Quick presets
            HStack(spacing: 6) {
                ForEach(forecast.calibrationPresets, id: \.self) { preset in
                    let active = isCustom && abs(sliderValue - preset) < 0.5
                    Button {
                        applyValue(preset, commitNow: true)
                    } label: {
                        Text(verbatim: ForecastFormat.capUsd(preset))
                            .font(.system(size: 11.5, weight: active ? .semibold : .medium).monospacedDigit())
                            .foregroundStyle(active ? Theme.textPrimary : Theme.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(active ? UsageFormat.agentTint(forecast.agent).opacity(0.16) : Theme.bgSunken, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(active ? UsageFormat.agentTint(forecast.agent).opacity(0.55) : Theme.hairline)
                            }
                    }
                    .buttonStyle(.plain)
                }
            }

            evidenceBox
        }
        .padding(14)
        #if os(macOS)
        .frame(width: 300)
        #endif
    }

    private func nudgeButton(systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .frame(width: 30, height: 32)
                .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline) }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var evidenceBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            if forecast.hasLiveQuota {
                let usedPct = Int((forecast.usedFraction * 100).rounded())
                Text("Window ledger: \(UsageFormat.usd(forecast.windowSpendUsd)) (\(forecast.windowTurns) turns) · \(usedPct)% quota used")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
                if let imp = forecast.impliedCapUsd {
                    HStack {
                        Text("Implied 100% value: ≈ \(ForecastFormat.capUsd(imp))")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(Theme.textPrimary)
                        Spacer()
                        if isCustom {
                            Button("Use Auto") {
                                isCustom = false
                            }
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                            .buttonStyle(.plain)
                        }
                    }
                } else if let ob = forecast.observedCapUsd {
                    Text("Learned auto baseline: ≈ \(ForecastFormat.capUsd(ob))")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                } else {
                    Text("Auto refines from recorded spend once ≥5% of the window is used.")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textTertiary)
                }
            } else {
                Text("No live quota feed for this agent. Reference cap tracks rolling \(forecast.fullWindowLabel.lowercased()) ledger spend (\(UsageFormat.usd(forecast.windowSpendUsd))).")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Theme.bgSunken.opacity(0.85), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline.opacity(0.8)) }
    }

    private func applyValue(_ v: Double, commitNow: Bool) {
        let clamped = min(max(v, 0.5), 100_000)
        sliderValue = clamped
        textValue = Self.formatEditable(clamped)
        isCustom = true
        onPreview(.custom(clamped))
        if commitNow {
            commitTask?.cancel()
            onCommit(.custom(clamped))
        } else {
            scheduleCommit(.custom(clamped))
        }
    }

    private func scheduleCommit(_ adj: QuotaBudgetAdjustment) {
        commitTask?.cancel()
        commitTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            onCommit(adj)
        }
    }

    private static func formatEditable(_ v: Double) -> String {
        if v.truncatingRemainder(dividingBy: 1) == 0 {
            return String(format: "%.0f", v)
        }
        return String(format: "%.1f", v)
    }
}
