import SwiftUI

/// What the work came to: lines changed, checks, effort. One surface in three columns (stacked when narrow), so it reads
/// as a line of the page.
struct ProjectStatsBand: View {
    let stats: ProjectStats
    var wide = false

    var body: some View {
        Group {
            if wide {
                HStack(alignment: .top, spacing: 16) {
                    changes
                    Rectangle().fill(Theme.hairline).frame(width: 1)
                    checks
                    Rectangle().fill(Theme.hairline).frame(width: 1)
                    effort
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    changes
                    Rectangle().fill(Theme.hairline).frame(height: 1)
                    checks
                    Rectangle().fill(Theme.hairline).frame(height: 1)
                    effort
                }
            }
        }
        .projectCard(padding: 16)
    }

    private var changes: some View {
        column("Changes") {
            Text(verbatim: String(localized: "\(stats.files) files") + " · " + String(localized: "\(stats.commits) commits"))
                .foregroundStyle(Theme.textPrimary)
            if stats.adds + stats.dels > 0 {
                HStack(spacing: 8) {
                    figure("plus", Theme.success, "\(stats.adds)")
                    figure("minus", Theme.danger, "\(stats.dels)")
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("\(stats.adds) lines added, \(stats.dels) removed"))
                ProjectShareBar(good: stats.adds, bad: stats.dels)
            }
        }
    }

    private var checks: some View {
        column("Checks") {
            if stats.checksPassed + stats.checksFailed == 0 {
                Text("No checks were run").foregroundStyle(Theme.textTertiary)
            } else {
                Text("\(stats.checksPassed) passed · \(stats.checksFailed) failed")
                    .foregroundStyle(Theme.textPrimary)
                HStack(spacing: 8) {
                    figure("checkmark.seal.fill", Theme.success, "\(stats.checksPassed)")
                    if stats.checksFailed > 0 { figure("xmark.seal.fill", Theme.danger, "\(stats.checksFailed)") }
                }
                .accessibilityHidden(true)
                ProjectShareBar(good: stats.checksPassed, bad: stats.checksFailed)
            }
        }
    }

    private var effort: some View {
        column("Effort") {
            pair("Turns", "\(stats.turns)")
            pair("Tools", "\(stats.tools)")
            pair("Active time", durationText(stats.activeMs / 1000))
        }
    }

    private func column<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(ProjectReportFont.caption.weight(.semibold))
                .foregroundStyle(Theme.textSecondary)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .font(ProjectReportFont.detail)
        .monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func figure(_ symbol: String, _ tint: Color, _ value: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).imageScale(.small).fontWeight(.semibold).foregroundStyle(tint)
            Text(verbatim: value).foregroundStyle(Theme.textSecondary)
        }
    }

    private func pair(_ label: LocalizedStringKey, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).foregroundStyle(Theme.textSecondary)
            Spacer(minLength: 4)
            Text(verbatim: value).fontWeight(.medium).foregroundStyle(Theme.textPrimary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Two parts of a whole, 2 pt of surface between them.
struct ProjectShareBar: View {
    let good: Int
    let bad: Int
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            let both = good > 0 && bad > 0
            let room = max(0, geo.size.width - (both ? 2 : 0))
            let share = CGFloat(good) / CGFloat(max(1, good + bad))
            // the smaller part stays visible
            let lead = both ? min(max(room * share, height), room - height) : room * share
            HStack(spacing: both ? 2 : 0) {
                if good > 0 { Capsule().fill(Theme.success).frame(width: max(0, lead)) }
                if bad > 0 { Capsule().fill(Theme.danger).frame(width: max(0, room - lead)) }
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}
