import SwiftUI

// What the task card, the wait card and the task's page share: type sizes, the agent's mark, a button pair, a failed
// call's row.

/// The iPhone's sizes follow Dynamic Type; the Mac names its own (Theme.MacFont).
enum ProjectTaskFont {
    #if os(macOS)
    static let title = Theme.MacFont.trayTitle
    static let text = Theme.MacFont.trayBody
    static let detail = Theme.MacFont.trayDetail
    static let meta = Theme.MacFont.meta
    static let stats = Theme.MacFont.stats
    static let pageTitle = Font.system(size: 17, weight: .semibold)
    static let textSize: CGFloat = 13
    #else
    static let title = Font.body.weight(.semibold)
    static let text = Font.subheadline
    static let detail = Font.footnote
    static let meta = Font.caption
    static let stats = Font.caption.monospacedDigit()
    static let pageTitle = Font.title3.weight(.semibold)
    static let textSize: CGFloat = 15
    #endif
}

enum ProjectTaskMetrics {
    #if os(macOS)
    static let target: CGFloat = 28
    static let row: CGFloat = 30
    static let spacing: CGFloat = 8
    static let icon: CGFloat = 14
    static let iconDisc: CGFloat = 24
    static let cardInset: CGFloat = 12
    static let control: ControlSize = .regular
    #else
    static let target: CGFloat = 44
    static let row: CGFloat = 44
    static let spacing: CGFloat = 10
    static let icon: CGFloat = 18
    static let iconDisc: CGFloat = 32
    static let cardInset: CGFloat = 14
    static let control: ControlSize = .large
    #endif
}

/// Who has a task: the agent's mark in a disc, ringed in its tint.
struct ProjectTaskAgentDisc: View {
    let agent: String

    var body: some View {
        AgentIcon(agent: agent, size: ProjectTaskMetrics.icon)
            .frame(width: ProjectTaskMetrics.iconDisc, height: ProjectTaskMetrics.iconDisc)
            .background(Theme.bgSunken, in: .circle)
            .overlay { Circle().strokeBorder(Theme.agentTint(for: agent), lineWidth: 1.5) }
            .accessibilityHidden(true)
    }
}

/// Two buttons side by side when they fit, else stacked with the primary one first. On the Mac at their own width, on
/// the trailing edge.
struct ProjectTaskButtons<Primary: View, Secondary: View>: View {
    @ViewBuilder let secondary: Secondary
    @ViewBuilder let primary: Primary

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                #if os(macOS)
                Spacer(minLength: 0)
                #endif
                secondary
                primary
            }
            VStack(spacing: 8) {
                primary
                secondary
            }
        }
        .controlSize(ProjectTaskMetrics.control)
    }
}

/// Calls from this task that failed, until dismissed.
struct ProjectTaskErrors: View {
    let keys: [String]
    private var projects: ProjectsModel { .shared }

    var body: some View {
        ForEach(keys.filter { projects.cardErrors[$0] != nil }, id: \.self) { key in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger).accessibilityHidden(true)
                Text(verbatim: projects.cardErrors[key] ?? "")
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button { withAnimation(Motion.disclose) { projects.cardErrors[key] = nil } } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 20, height: 20)
                        .projectHitArea()
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("Dismiss")
            }
            .font(ProjectTaskFont.detail)
            .transition(Motion.reveal)
        }
    }
}

/// A section of the task's page: its name (and how many), over its content.
struct ProjectTaskSection<Content: View>: View {
    let title: LocalizedStringKey
    var count: Int? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(title).sectionLabelStyle().accessibilityAddTraits(.isHeader)
                if let count {
                    Text(count, format: .number).font(ProjectTaskFont.meta.monospacedDigit()).foregroundStyle(Theme.textTertiary)
                }
            }
            .padding(.leading, 2)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// One block of a task's page: a card on the iPhone; on the Mac the text stands on the page, and rows that light up
    /// under the pointer reach `outset` past its edge.
    func projectPageBlock(padding: CGFloat? = nil, outset: CGFloat = 0) -> some View {
        #if os(iOS)
        projectCard(padding: padding)
        #else
        frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, -outset)
        #endif
    }
}

/// The task (or its project) left the board while something about it was open.
struct ProjectTaskGoneView: View {
    var body: some View {
        ContentUnavailableView("This task no longer exists.", systemImage: "tray")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A word on something done that leaves no other trace on screen.
@MainActor
enum ProjectTaskToast {
    static func show(_ message: String, symbol: String) {
        #if os(iOS)
        IOSToastCenter.shared.show(message, systemImage: symbol)
        #else
        MacToastCenter.shared.show(message, systemImage: symbol, tint: Theme.success)
        #endif
    }

    static func copy(_ text: String) {
        Platform.copy(text)
        Haptics.impact(.light, intensity: 0.65)
        show(String(localized: "Copied"), symbol: "doc.on.doc")
    }
}

extension View {
    /// A small glyph's target without growing its line: 44 pt on iPhone, 28 on the Mac.
    func projectHitArea() -> some View {
        #if os(iOS)
        return padding(12).contentShape(Rectangle()).padding(-12)
        #else
        return padding(4).contentShape(Rectangle()).padding(-4)
        #endif
    }

    /// An agent's or a coordinator's words, set apart from the app's own.
    func projectSunkenBox() -> some View {
        padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
    }
}

extension ProjectTask {
    /// Failures of a reply are kept apart from those of the task's other calls, so sending never holds up Stop.
    var replyKey: String { id + ".reply" }

    /// What the reply field asks for.
    var replyPrompt: LocalizedStringKey {
        guard status == .waitingOnYou, let wait else { return "Reply to this task…" }
        switch wait.reason {
        case .decision: return "Your decision…"
        case .failed: return "Tell it how to continue…"
        case .stopped: return "Continue, or change course…"
        case .permission, .question, .agentDown: return "Reply to this task…"
        }
    }

    var replyPromptText: String {
        guard status == .waitingOnYou, let wait else { return String(localized: "Reply to this task…") }
        switch wait.reason {
        case .decision: return String(localized: "Your decision…")
        case .failed: return String(localized: "Tell it how to continue…")
        case .stopped: return String(localized: "Continue, or change course…")
        case .permission, .question, .agentDown: return String(localized: "Reply to this task…")
        }
    }
}
