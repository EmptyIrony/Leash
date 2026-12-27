import SwiftUI

/// A picture in the reply, sent as JPEG.
struct ProjectReplyImage: Identifiable {
    let id = UUID()
    let data: Data
    let thumbnail: PlatformImage?

    init(jpeg: Data) {
        data = jpeg
        #if os(iOS)
        thumbnail = ImageTools.thumbnail(jpeg, maxSide: 168)
        #else
        thumbnail = PlatformImage(data: jpeg)
        #endif
    }
}

/// Words on their way: they stand in the record, dimmed, until the bridge's own entry takes their place.
struct ProjectSentReply: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let attachments: Int
    let at = Date()
}

/// The reply being written on a task's page (its text is ProjectsModel.replyDrafts', shared with the card's field), and
/// the ones just sent.
@Observable
@MainActor
final class ProjectReplyState {
    var images: [ProjectReplyImage] = []
    var files: [PendingFile] = []
    private(set) var uploading = false
    var error: String?
    private(set) var sent: [ProjectSentReply] = []
    /// Goes up when something wants the cursor in the field.
    private(set) var focusTick = 0
    #if os(macOS)
    /// Native text buffer shared across `ProjectReplyField` and `ProjectReplyState` (`take`/`giveBack`) on Mac.
    let draftBuffer = ComposerTextBuffer()
    /// The user asked for the field, which the Mac shows only then, or while something is in it.
    var isOpen = false
    /// The field that opens takes the cursor.
    @ObservationIgnored var takesCursor = false
    /// It closes because its words were sent.
    @ObservationIgnored var closesBySending = false
    #endif

    @ObservationIgnored private var uploaded: [String: JSON] = [:]
    @ObservationIgnored private var seen: Set<String> = []
    private var projects: ProjectsModel { .shared }

    var hasAttachments: Bool { !images.isEmpty || !files.isEmpty }

    /// Puts the cursor in the field; on the Mac this also opens it.
    func write() {
        #if os(macOS)
        isOpen = true
        takesCursor = true
        #endif
        focusTick += 1
    }

    // MARK: attachments

    func add(_ r: PendingFile.LoadResult) {
        if !r.files.isEmpty {
            withAnimation(Motion.layout) { files += r.files }
            Haptics.selection()
        }
        if let message = r.errorMessage { fail(message) }
    }

    /// Any picture data: scaled down off the main thread.
    func add(pictures: [Data]) async {
        for raw in pictures {
            let jpeg = await Task.detached(priority: .userInitiated) { ImageTools.jpeg(raw) }.value
            if let jpeg { withAnimation(Motion.layout) { images.append(ProjectReplyImage(jpeg: jpeg)) } }
        }
    }

    // MARK: sending

    /// Files go to the agent's computer first; until they are there the composer keeps everything. Then the words leave
    /// for the record, and come back if the bridge refuses them.
    func send(to task: ProjectTask, in project: String) {
        let text = projects.replyDraft(for: task.id).trimmed
        guard !uploading, !text.isEmpty || hasAttachments else { return }
        let pictures = images, picked = files
        error = nil
        Task {
            do {
                let (jpegs, links) = try await attachments(pictures, picked, for: task)
                take(task.id, text: text, pictures: pictures, picked: picked)
                let item = ProjectSentReply(text: text, attachments: pictures.count + picked.count)
                withAnimation(Motion.layout) { sent.append(item) }
                Haptics.impact(.light)
                do {
                    try await projects.reply(text, images: jpegs, attachments: links, to: task.id, in: project)
                } catch {
                    giveBack(item, to: task.id, pictures: pictures, picked: picked)
                    throw error
                }
                uploaded = [:]
                _ = try? await projects.loadDetail(task.id, in: project)
            } catch {
                fail(error.localizedDescription)
            }
        }
    }

    /// The bridge's record holds the user's words now: as many of ours leave as there are new entries.
    func settle(_ entries: [ProjectEntry]) {
        for e in entries where e.kind == .you && seen.insert(e.id).inserted {
            // an older entry of a record that has just loaded is not the answer to a reply sent meanwhile
            guard let first = sent.first, Date(ms: e.at) > first.at.addingTimeInterval(-120) else { continue }
            sent.removeFirst()
        }
    }

    private func attachments(_ pictures: [ProjectReplyImage], _ picked: [PendingFile], for task: ProjectTask) async throws -> ([Data], [JSON]) {
        var toUpload = picked
        var jpegs: [Data] = []
        if takesImages(task.agent) {
            jpegs = pictures.map(\.data)
        } else {
            for (i, p) in pictures.enumerated() {
                if let png = ImageTools.png(p.data) {
                    toUpload.append(PendingFile(name: pictures.count == 1 ? "image.png" : "image-\(i + 1).png", data: png))
                }
            }
        }
        guard !toUpload.isEmpty else { return (jpegs, []) }
        uploading = true
        defer { uploading = false }
        var links: [JSON] = []
        for f in toUpload { links.append(try await upload(f, for: task)) }
        return (jpegs, links)
    }

    private func upload(_ f: PendingFile, for task: ProjectTask) async throws -> JSON {
        guard !projects.isSample else {
            return .object(["type": "resource_link", "uri": .string("file:///sample/" + f.name), "name": .string(f.name)])
        }
        let key = task.agent + "|" + f.id.uuidString
        if let done = uploaded[key] { return done }
        let link = try await projects.app.upload(f, agent: task.agent, sessionId: task.sessionId)
        uploaded[key] = link
        return link
    }

    func takesImages(_ agent: String) -> Bool { projects.app.agent(agent)?.imageInput ?? projects.isSample }

    func take(_ task: String, text: String, pictures: [ProjectReplyImage], picked: [PendingFile]) {
        let images = Set(pictures.map(\.id)), files = Set(picked.map(\.id))
        withAnimation(Motion.layout) {
            if projects.replyDraft(for: task).trimmed == text {
                projects.setReplyDraft(nil, for: task)
                #if os(macOS)
                draftBuffer.setText("", clearUndo: true)
                #endif
            }
            self.images.removeAll { images.contains($0.id) }
            self.files.removeAll { files.contains($0.id) }
        }
    }

    func giveBack(_ item: ProjectSentReply, to task: String, pictures: [ProjectReplyImage], picked: [PendingFile]) {
        withAnimation(Motion.layout) {
            sent.removeAll { $0.id == item.id }
            // in front of what was typed meanwhile
            let typed = projects.replyDraft(for: task)
            let merged = ComposerLogic.hasText(typed) ? item.text + "\n" + typed : item.text
            projects.setReplyDraft(merged, for: task)
            #if os(macOS)
            draftBuffer.setText(merged, clearUndo: false)
            #endif
            images = pictures + images
            files = picked + files
        }
    }

    private func fail(_ message: String) {
        withAnimation(Motion.disclose) { error = message }
        Haptics.error()
        AccessibilityNotification.Announcement(message).post()
    }
}

#if os(macOS)
/// The replies being written, by task: what was picked for one is still there after a look at another task.
@MainActor
final class MacProjectReplies {
    static let shared = MacProjectReplies()
    private var byTask: [String: ProjectReplyState] = [:]
    private var mounted: [String: Int] = [:]

    subscript(task: String) -> ProjectReplyState {
        if let r = byTask[task] { return r }
        let r = ProjectReplyState()
        byTask[task] = r
        return r
    }

    func enter(_ task: String) {
        mounted[task, default: 0] += 1
    }

    /// The task's page closed: an empty field is closed with it, and nothing is kept for it.
    func leave(_ task: String) {
        if let n = mounted[task], n > 1 {
            mounted[task] = n - 1
            return
        }
        mounted[task] = nil
        guard let r = byTask[task] else { return }
        r.isOpen = false
        if !r.hasAttachments, !r.uploading, r.sent.isEmpty, r.error == nil { byTask[task] = nil }
    }
}
#endif
