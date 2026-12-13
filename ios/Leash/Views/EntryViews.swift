import SwiftUI

/// Pieces of a user message. Claude Code writes "!" shell runs and slash commands into the transcript as tagged text
/// (`<bash-input>`, `<bash-stdout>`…, `<command-name>`…, tag bodies HTML-escaped); they render as commands, not prose.
enum UserSegment: Hashable {
    case text(String)
    case shellInput(String)
    case shellOutput(stdout: String, stderr: String, exitCode: Int?)
    case command(String)
    case continued

    private static let tagRegex = try! NSRegularExpression(
        pattern: "<(bash-input|bash-stdout|bash-stderr|bash-exit-code|command-name|command-message|command-args|local-command-stdout|local-command-stderr|local-command-caveat|system-reminder|leash-continue)>([\\s\\S]*?)</\\1>")

    static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private final class SegmentEntry: NSObject {
        let segments: [UserSegment]
        init(_ segments: [UserSegment]) { self.segments = segments }
    }

    private static let segmentCache: NSCache<NSString, SegmentEntry> = {
        let c = NSCache<NSString, SegmentEntry>()
        c.countLimit = 256
        return c
    }()

    static func parse(_ text: String) -> [UserSegment] {
        guard text.contains("</") else { return text.isEmpty ? [] : [.text(text)] }
        let key = text as NSString
        if let hit = segmentCache.object(forKey: key) { return hit.segments }
        let ns = text as NSString
        var out: [UserSegment] = []
        var cursor = 0
        var command: (name: String, args: String)? = nil
        var output: (out: String, err: String, code: Int?, bash: Bool)? = nil
        func flushPending() {
            if let c = command { out.append(.command([c.name, c.args].filter { !$0.isEmpty }.joined(separator: " "))); command = nil }
            if let o = output {
                if o.bash || !o.out.isEmpty || !o.err.isEmpty {   // an empty /command result is dropped, an empty "!" result shows "No output"
                    out.append(.shellOutput(stdout: o.out, stderr: o.err, exitCode: o.code))
                }
                output = nil
            }
        }
        func addText(_ s: String) {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { flushPending(); out.append(.text(t)) }
        }
        for m in tagRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            addText(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
            cursor = m.range.location + m.range.length
            let tag = ns.substring(with: m.range(at: 1))
            let body = unescape(ns.substring(with: m.range(at: 2)))
            switch tag {
            case "bash-input": flushPending(); out.append(.shellInput(body.trimmingCharacters(in: .whitespacesAndNewlines)))
            case "bash-stdout", "local-command-stdout", "bash-stderr", "local-command-stderr":
                var o = output ?? (out: "", err: "", code: nil, bash: false)
                if tag.hasSuffix("stdout") { o.out += body } else { o.err += body }
                if tag.hasPrefix("bash") { o.bash = true }
                output = o
            case "bash-exit-code": var o = output ?? (out: "", err: "", code: nil, bash: true); o.code = Int(body.trimmingCharacters(in: .whitespacesAndNewlines)); output = o
            case "command-name": flushPending(); command = (name: body.trimmingCharacters(in: .whitespacesAndNewlines), args: command?.args ?? "")
            case "command-args": var c = command ?? (name: "", args: ""); c.args = body.trimmingCharacters(in: .whitespacesAndNewlines); command = c
            case "leash-continue": flushPending(); out.append(.continued)
            default: break   // command-message duplicates the name; caveats and reminders are for the model
            }
        }
        addText(ns.substring(from: cursor))
        flushPending()
        segmentCache.setObject(SegmentEntry(out), forKey: key)
        return out
    }

    /// Output belongs to the command above it, so it doesn't open a new "turn" gap.
    static func isContinuation(_ text: String) -> Bool {
        text.hasPrefix("<bash-stdout>") || text.hasPrefix("<local-command-stdout>") || text.hasPrefix("<bash-stderr>") || text.hasPrefix("<leash-continue>")
    }
}

struct UserBubble: View {
    let item: MessageItem

    #if os(macOS)
    /// The Mac reads as a document: a prompt is a full-width card on the same left rail as the answer, its
    /// attachments above it on that rail.
    var body: some View {
        let linked = FileRef.extractLinks(item.text)
        let files = item.files + linked.refs.filter { r in !item.files.contains { $0.path == r.path } }
        let segments = UserSegment.parse(linked.text)
        VStack(alignment: .leading, spacing: 6) {
            if !item.images.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    ForEach(Array(item.images.enumerated()), id: \.offset) { i, image in
                        TranscriptImage(source: image, number: i + 1, maxWidth: 220, maxHeight: 220, cornerRadius: Theme.Radius.card)
                    }
                }
            }
            if !files.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(files) { f in FileChip(ref: f) }
                }
            }
            ForEach(Array(segments.enumerated()), id: \.offset) { _, s in segment(s) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func segment(_ s: UserSegment) -> some View {
        switch s {
        case .text(let t):
            MacPromptCard(text: t)
        case .shellInput(let cmd):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(verbatim: "!").font(Theme.MacFont.promptMono.weight(.bold)).foregroundStyle(Theme.shell)
                Text(cmd).font(Theme.MacFont.promptMono).foregroundStyle(Theme.textPrimary).textSelection(.enabled)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.shell.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.Radius.bubble, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.bubble, style: .continuous).strokeBorder(Theme.shell.opacity(0.28), lineWidth: 1))
            .contextMenu { Button { Platform.copy(cmd) } label: { Label("Copy", systemImage: "doc.on.doc") } }
            .accessibilityLabel(Text("Shell command \(cmd)"))
        case .shellOutput(let out, let err, let code):
            ShellOutputView(stdout: out, stderr: err, exitCode: code)
        case .command(let c):
            Label(c, systemImage: "command").font(Theme.MacFont.commandMono)
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Theme.macSunkenBg, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.macSunkenBorder, lineWidth: 1))
        case .continued:
            HStack(spacing: 8) {
                Rectangle().fill(Theme.hairline).frame(height: 1)
                Label("Continued", systemImage: "arrow.clockwise")
                    .font(Theme.MacFont.meta)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize()
                Rectangle().fill(Theme.hairline).frame(height: 1)
            }
            .padding(.vertical, 4)
        }
    }
    #else
    var body: some View {
        let linked = FileRef.extractLinks(item.text)
        let files = item.files + linked.refs.filter { r in !item.files.contains { $0.path == r.path } }
        let segments = UserSegment.parse(linked.text)
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(Array(item.images.enumerated()), id: \.offset) { i, image in
                TranscriptImage(source: image, number: i + 1, maxWidth: 220, maxHeight: 220, cornerRadius: Theme.Radius.card)
            }
            if !files.isEmpty {
                VStack(alignment: .trailing, spacing: 6) {
                    ForEach(files) { f in FileChip(ref: f) }
                }
                .padding(.leading, 48)
            }
            ForEach(Array(segments.enumerated()), id: \.offset) { _, s in segment(s) }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
    #endif

    /// Something to draw: tag-only messages (a slash-command caveat, …) render nothing.
    static func hasContent(_ m: MessageItem) -> Bool {
        if !m.images.isEmpty || !m.files.isEmpty { return true }
        // Fast path for normal user prompts (zero regex work on long messages during send/scroll)
        if !m.text.contains("<") && !m.text.contains("](file://") {
            return m.text.contains { !$0.isWhitespace && !$0.isNewline }
        }
        let linked = FileRef.extractLinks(m.text)
        return !linked.refs.isEmpty || !UserSegment.parse(linked.text).isEmpty
    }

    #if os(iOS)
    @ViewBuilder private func segment(_ s: UserSegment) -> some View {
        switch s {
        case .text(let t):
            HStack {
                Spacer(minLength: 48)
                Text(t)
                    .font(.system(size: Theme.readingSize))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Theme.accent.opacity(0.16), in: Self.bubble)
                    .messageMenu(t)
            }
        case .shellInput(let cmd):
            HStack {
                Spacer(minLength: 48)
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(verbatim: "!").font(.callout.monospaced().weight(.bold)).foregroundStyle(Theme.shell)
                    Text(cmd).font(.callout.monospaced()).foregroundStyle(Theme.textPrimary).textSelection(.enabled)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Theme.shell.opacity(0.13), in: Self.bubble)
                .contextMenu { Button { Platform.copy(cmd) } label: { Label("Copy", systemImage: "doc.on.doc") } }
                .accessibilityLabel(Text("Shell command \(cmd)"))
            }
        case .shellOutput(let out, let err, let code):
            ShellOutputView(stdout: out, stderr: err, exitCode: code)
        case .command(let c):
            HStack {
                Spacer(minLength: 48)
                Label(c, systemImage: "command").font(.callout.monospaced())
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Theme.hairline, in: Capsule())
            }
        case .continued:
            HStack(spacing: 8) {
                Rectangle().fill(Theme.hairline).frame(height: 1)
                Label("Continued", systemImage: "arrow.clockwise")
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize()
                Rectangle().fill(Theme.hairline).frame(height: 1)
            }
            .padding(.vertical, 4)
        }
    }

    private static let bubble = UnevenRoundedRectangle(topLeadingRadius: Theme.Radius.bubble, bottomLeadingRadius: Theme.Radius.bubble, bottomTrailingRadius: Theme.Radius.bubbleTail, topTrailingRadius: Theme.Radius.bubble, style: .continuous)
    #endif
}

#if os(macOS)
/// A sent prompt on the Mac: a tinted full-width card with a quiet accent bar on its leading edge (so turns scan
/// at a glance) and a Copy button that shows on hover. Also a Team thread's "you" entries.
struct MacPromptCard: View {
    let text: String
    @State private var hovering = false
    @State private var copied = false
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Theme.Radius.bubble, style: .continuous) }

    var body: some View {
        Text(text)
            .font(Theme.MacFont.reading)
            .lineSpacing(5)
            .foregroundStyle(Theme.textPrimary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 14).padding(.trailing, 38).padding(.vertical, 11)
            .background(Theme.macPromptBg, in: shape)
            .overlay(shape.strokeBorder(Theme.macPromptBorder, lineWidth: 1))
            .overlay(alignment: .leading) {
                Capsule().fill(Theme.accent.opacity(0.65)).frame(width: 3)
                    .padding(.vertical, 8).padding(.leading, 4)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .topTrailing) { copyButton }
            .onHover { hovering = $0 }
            .messageMenu(text)
    }

    private var copyButton: some View {
        Button {
            Platform.copy(text)
            MacToastCenter.shared.show(String(localized: "Copied prompt"), systemImage: "doc.on.doc")
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(copied ? Theme.success : Theme.textSecondary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 26, height: 26)
                .macHover(cornerRadius: 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(5)
        .opacity(hovering || copied ? 1 : 0)
        .allowsHitTesting(hovering || copied)
        .animation(Motion.quick, value: hovering)
        .animation(Motion.quick, value: copied)
        .help("Copy")
        .accessibilityLabel("Copy")
    }
}
#endif

/// Result of a "!" shell command: terminal-style block, long output collapsed.
struct ShellOutputView: View {
    let stdout: String
    let stderr: String
    let exitCode: Int?
    @State private var expanded = false
    private static let collapsedLines = 12

    var body: some View {
        let out = stdout.trimmingCharacters(in: .newlines)
        let err = stderr.trimmingCharacters(in: .newlines)
        let lines = (out.isEmpty ? 0 : out.split(separator: "\n", omittingEmptySubsequences: false).count) + (err.isEmpty ? 0 : err.split(separator: "\n", omittingEmptySubsequences: false).count)
        let failed = (exitCode ?? 0) != 0
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                #if os(macOS)
                Image(systemName: "terminal").font(.system(size: 11.5, weight: .semibold))
                #else
                Image(systemName: "terminal").font(.caption.weight(.semibold))
                #endif
                Text("Output")
                if failed, let code = exitCode {
                    Label { Text("exit \(code)") } icon: { Image(systemName: "xmark.circle.fill") }
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(Theme.danger)
                }
                Spacer()
                Button { Platform.copy([out, err].filter { !$0.isEmpty }.joined(separator: "\n")); Haptics.impact(.light, intensity: 0.6) } label: {
                    #if os(macOS)
                    Image(systemName: "doc.on.doc").font(.system(size: 11.5)).frame(width: 22, height: 22).macHover(cornerRadius: 5)
                    #else
                    Image(systemName: "doc.on.doc").font(.caption)
                    #endif
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("Copy")
            }
            #if os(macOS)
            .font(Theme.MacFont.codeMeta)
            .foregroundStyle(Theme.textSecondary)
            #else
            .font(.caption.weight(.medium))
            .foregroundStyle(Theme.textTertiary)
            #endif

            if out.isEmpty && err.isEmpty {
                #if os(macOS)
                Text("No output").font(Theme.MacFont.toolOutput).foregroundStyle(Theme.textTertiary)
                #else
                Text("No output").font(.footnote.monospaced()).foregroundStyle(Theme.textTertiary)
                #endif
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 2) {
                        if !out.isEmpty { Text(clip(out, budget: Self.collapsedLines)).foregroundStyle(Theme.textPrimary) }
                        if !err.isEmpty { Text(clip(err, budget: max(3, Self.collapsedLines - lineCount(out)))).foregroundStyle(failed ? Theme.danger : Theme.attention) }
                    }
                    #if os(macOS)
                    .font(Theme.MacFont.toolOutput)
                    .lineSpacing(3)
                    #else
                    .font(.footnote.monospaced())
                    .lineSpacing(2)
                    #endif
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: false)
                }
                if lines > Self.collapsedLines {
                    Button { withAnimation(Motion.disclose) { expanded.toggle() } } label: {
                        #if os(macOS)
                        Text(expanded ? "Show less" : "Show all \(lines) lines").font(Theme.MacFont.codeMeta)
                        #else
                        Text(expanded ? "Show less" : "Show all \(lines) lines").font(.caption.weight(.medium))
                        #endif
                    }
                    .buttonStyle(.pressable(scale: 1))
                    .foregroundStyle(Theme.accent)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
        #if os(macOS)
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous).strokeBorder(Theme.macSunkenBorder, lineWidth: 1))
        #else
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        #endif
    }

    private func lineCount(_ s: String) -> Int { s.isEmpty ? 0 : s.split(separator: "\n", omittingEmptySubsequences: false).count }
    private func clip(_ s: String, budget: Int) -> String {
        expanded ? s : s.split(separator: "\n", omittingEmptySubsequences: false).prefix(budget).joined(separator: "\n")
    }
}

struct NoticeView: View {
    let item: NoticeItem
    var body: some View {
        let color: Color = item.severity == "error" ? Theme.danger : (item.severity == "warning" ? Theme.attention : Theme.textSecondary)
        VStack(alignment: .leading, spacing: 2) {
            #if os(macOS)
            Label(item.title, systemImage: item.severity == "error" ? "xmark.octagon" : "info.circle").font(.system(size: 12.5, weight: .semibold))
            if let d = item.detail { Text(d).font(Theme.MacFont.activityDetail) }
            #else
            Label(item.title, systemImage: item.severity == "error" ? "xmark.octagon" : "info.circle").font(.footnote.weight(.semibold))
            if let d = item.detail { Text(d).font(.caption) }
            #endif
        }
        .foregroundStyle(color)
    }
}

// MARK: - Tool calls

struct CodeText: View {
    let text: String
    var maxLines = 200
    @State private var expanded = false
    var body: some View {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let shown = expanded ? text : lines.prefix(maxLines).joined(separator: "\n")
        VStack(alignment: .leading, spacing: 4) {
            #if os(macOS)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(shown).font(Theme.MacFont.toolOutput).lineSpacing(2).foregroundStyle(Theme.textSecondary).textSelection(.enabled).fixedSize(horizontal: true, vertical: false)
                    .padding(10)
            }
            .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous).strokeBorder(Theme.macSunkenBorder, lineWidth: 1))
            if lines.count > maxLines && !expanded {
                Button("Show all \(lines.count) lines") { expanded = true }.font(Theme.MacFont.meta)
            }
            #else
            ScrollView(.horizontal, showsIndicators: false) {
                Text(shown).font(Theme.monoSmall).foregroundStyle(Theme.textSecondary).textSelection(.enabled).fixedSize(horizontal: true, vertical: false)
                    .padding(10)
            }
            .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
            if lines.count > maxLines && !expanded {
                Button("Show all \(lines.count) lines") { expanded = true }.font(.caption)
            }
            #endif
        }
    }
}

// MARK: - Plan

struct PlanCard: View {
    let item: PlanItem
    @State private var open = true
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(Motion.disclose) { open.toggle() } } label: {
                HStack {
                    #if os(macOS)
                    Label("Plan", systemImage: "list.bullet.clipboard").font(.system(size: 13, weight: .semibold))
                    #else
                    Label("Plan", systemImage: "list.bullet.clipboard").font(.subheadline.weight(.semibold))
                    #endif
                    Spacer()
                    if !item.entries.isEmpty {
                        Text("\(item.entries.filter { $0.status == "completed" }.count)/\(item.entries.count)").font(.caption).foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right").font(.caption2).rotationEffect(.degrees(open ? 90 : 0))
                }.contentShape(Rectangle())
            }.buttonStyle(.pressable(scale: 1))
            if open {
                ForEach(item.entries) { e in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: e.status == "completed" ? "checkmark.circle.fill" : (e.status == "in_progress" ? "circle.dashed.inset.filled" : "circle"))
                            .foregroundStyle(e.status == "completed" ? Color.green : (e.status == "in_progress" ? Color.accentColor : Color.secondary))
                            #if os(macOS)
                            .font(.system(size: 13))
                            #else
                            .font(.footnote)
                            #endif
                        #if os(macOS)
                        Text(e.content).font(.system(size: 13)).strikethrough(e.status == "completed", color: .secondary)
                        #else
                        Text(e.content).font(.footnote).strikethrough(e.status == "completed", color: .secondary)
                        #endif
                    }
                }
                if let md = item.markdown { MarkdownView(text: md) }
            }
        }
        .padding(14)
        .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
    }
}
