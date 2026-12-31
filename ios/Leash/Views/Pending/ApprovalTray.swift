import SwiftUI

/// Permission request docked above the composer. Untinted glass (HIG: tint only key actions); the "needs you"
/// colour lives in the header symbol, and Allow is the one prominent button.
/// The glass shell stays in place while consecutive requests replace each other inside it (`RequestSwap`).
struct ApprovalTray: View {
    let request: PendingRequest
    var index = 1
    var total = 1
    var openFile: (String) -> Void
    /// A subagent's request names it above the title (off inside that subagent's own view).
    var showsAgent = true

    struct PermOption: Identifiable, Hashable { let id: String; let name: String; let kind: String }

    private var tool: ToolItem {
        let j = request.params["toolCall"] ?? .null
        let t = ToolItem(toolCallId: j["toolCallId"]?.string ?? "?")
        t.apply(j)
        return t
    }

    var body: some View {
        let t = tool
        VStack(alignment: .leading, spacing: 10) {
            if showsAgent, let a = request.subagent { SubagentAttribution(agent: a, rootSessionId: request.sessionId) }
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill").foregroundStyle(Theme.attention)
                RequestSwap(current: request.key) {
                    Text(t.title).font(TrayStyle.titleFont).lineLimit(2)
                        .swapped(as: request.key, with: Motion.swap)
                }
                Spacer(minLength: 4)
                RequestCounter(index: index, total: total)
            }
            RequestSwap(current: request.key) {
                ApprovalRequestBody(request: request, tool: t, openFile: openFile)
                    .swapped(as: request.key, with: Motion.tray)
            }
        }
        .requestTrayShell(key: request.key)
    }
}

/// One permission request's details and buttons; its state (the diff sheet) belongs to that request only.
struct ApprovalRequestBody: View {
    @Environment(AppModel.self) private var model
    let request: PendingRequest
    let tool: ToolItem
    let openFile: (String) -> Void
    @State private var showDiff = false

    private var options: [ApprovalTray.PermOption] {
        (request.params["options"]?.array ?? []).compactMap { o in
            guard let id = o["optionId"]?.string else { return nil }
            return ApprovalTray.PermOption(id: id, name: o["name"]?.string ?? id, kind: o["kind"]?.string ?? "")
        }
    }

    var body: some View {
        let t = tool
        let opts = options
        VStack(alignment: .leading, spacing: 10) {
            if let cmd = t.commandPreview, cmd != t.title || t.kind == "execute" {
                ApprovalCommandBox(command: cmd)
            }
            if let d = t.firstDiff {
                Button { showDiff = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.badge.ellipsis")
                        Text((d.path as NSString).lastPathComponent).font(Theme.mono)
                        Text("+\(t.diffAdds)").foregroundStyle(Theme.success).font(Theme.monoSmall)
                        Text("−\(t.diffDels)").foregroundStyle(Theme.danger).font(Theme.monoSmall)
                        #if os(macOS)
                        Text("· View diff").foregroundStyle(Theme.accent).font(Theme.MacFont.trayDetail)
                        #else
                        Text("· View diff").foregroundStyle(Theme.accent).font(.footnote)
                        #endif
                    }
                }
                .buttonStyle(.pressable(scale: 1))
            }
            #if os(macOS)
            // a Mac dialog's buttons sit at their own width on the trailing edge
            HStack(spacing: 8) { Spacer(minLength: 0); buttons(opts, prominentFirst: false) }
                .controlSize(.large)
            #else
            // side by side when they fit, stacked (prominent first) at large text sizes
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons(opts, prominentFirst: false) }
                VStack(spacing: 8) { buttons(opts, prominentFirst: true) }
            }
            .controlSize(.large)
            #endif
        }
        .sheet(isPresented: $showDiff) {
            if let d = t.firstDiff {
                NavigationStack {
                    ScrollView { DiffView(path: d.path, old: d.old, new: d.new, openFile: openFile).padding() }
                        .navigationTitle((d.path as NSString).lastPathComponent)
                        .inlineNavigationTitle()
                        #if os(macOS)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { showDiff = false } } }
                        #endif
                }
                .sheetDetents([.medium, .large])
            }
        }
    }

    @ViewBuilder private func buttons(_ opts: [ApprovalTray.PermOption], prominentFirst: Bool) -> some View {
        let deny = opts.filter { !$0.kind.hasPrefix("allow") }
        let always = opts.filter { $0.kind == "allow_always" }
        let allow = opts.filter { $0.kind.hasPrefix("allow") && $0.kind != "allow_always" }
        if prominentFirst { allowButtons(allow) }
        ForEach(deny) { o in
            Button(role: .destructive) { model.answerPermission(request, optionId: o.id, kind: o.kind) } label: { Text(PermissionNames.name(o)).lineLimit(1).trayButtonWidth() }
                .buttonStyle(.bordered)
        }
        ForEach(always) { o in
            Button { model.answerPermission(request, optionId: o.id, kind: o.kind) } label: { Text(PermissionNames.name(o)).lineLimit(1).trayButtonWidth() }
                .buttonStyle(.bordered)
        }
        if !prominentFirst { allowButtons(allow) }
    }

    private func allowButtons(_ allow: [ApprovalTray.PermOption]) -> some View {
        ForEach(allow) { o in
            Button { model.answerPermission(request, optionId: o.id, kind: o.kind) } label: { Text(PermissionNames.name(o)).bold().lineLimit(1).trayButtonWidth() }
                .buttonStyle(.borderedProminent)
        }
    }
}


/// Command preview inside an approval card: compact (up to ~4 lines) for short commands, scrollable to the end when longer.
private struct ApprovalCommandBox: View {
    let command: String

    var body: some View {
        ViewThatFits(in: .vertical) {
            content.fixedSize(horizontal: false, vertical: true)
            ScrollView(.vertical) { content }
                .scrollIndicators(.visible)
        }
        .frame(maxHeight: 96)
        .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
    }

    private var content: some View {
        Text(command).font(Theme.mono).textSelection(.enabled)
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum PermissionNames {
    /// agy's option names are English; use our localized wording for the standard kinds.
    static func name(_ o: ApprovalTray.PermOption) -> String {
        switch o.kind {
        case "allow_once": return String(localized: "Allow")
        case "allow_always": return String(localized: "Always allow")
        case "reject_once": return String(localized: "Deny")
        case "reject_always": return String(localized: "Always deny")
        default: return o.name
        }
    }
}

/// "⑂ Design the icon · Explore" above a subagent's request; it opens that subagent's transcript (the tray follows).
struct SubagentAttribution: View {
    let agent: SubagentRef
    let rootSessionId: String?

    var body: some View {
        let label = Label {
            Text(agent.label.isEmpty ? String(localized: "Agent") : agent.label).lineLimit(1).truncationMode(.middle)
        } icon: {
            Image(systemName: "arrow.triangle.branch")
        }
        .font(.caption)
        .foregroundStyle(Theme.textSecondary)
        if let root = rootSessionId {
            NavigationLink(value: SubagentRoute(root: root, child: agent.sessionId)) { label }
                .buttonStyle(.pressable(scale: 1))
        } else {
            label
        }
    }
}
