import Foundation

/// One message (or "!" command) from the moment the user sends it until the bridge has it for good. It carries its own id
/// to the bridge (`PromptParams.id`), which runs an id once, so sending it again after a lost connection is safe.
struct OutboxItem: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case message, shell }

    enum State: String, Codable {
        /// Goes out by itself as soon as it can (a shell command never does).
        case waiting
        /// In the bridge's queue: the queue tray shows it. Kept until it ran, since a bridge that restarts loses its queue.
        case handedOver
        /// Not sent, and not by itself any more: it waited too long, someone wrote in the conversation meanwhile, the
        /// bridge refused it.
        case late, movedOn, failed
        /// The bridge stopped while it was on its way to the agent, and cannot say whether it got there.
        case unsure
        /// Thrown away by the user after it had left once; the bridge still has to hear of it.
        case discarding

        var isNotSent: Bool { self == .late || self == .movedOn || self == .failed || self == .unsure }
    }

    struct File: Codable, Equatable {
        let name: String
        var size: Int?
        /// Its bytes, kept with the outbox.
        var blob: String?
        /// Mac: read from this Mac when the message goes out.
        var localPath: String?
        var isDirectory = false
        /// Where it lies on the agent's host (a resource_link block), once it was uploaded.
        var link: JSON?
    }

    var id: String
    let sessionId: String
    let agent: String
    let kind: Kind
    let text: String
    /// Blob names of the pictures (JPEG).
    var images: [String] = []
    var files: [File] = []
    var steer = false
    var writtenAt: Date
    /// The conversation as the user saw it when writing; nil when it was never loaded.
    var after: PromptBasis?
    /// It may have reached the bridge.
    var attempted = false
    var state: State = .waiting

    var blobs: [String] { images + files.compactMap(\.blob) }
}

/// What the user sent and the bridge has not confirmed, of every conversation, in the order it was written. It holds the
/// rules and the storage; AppModel+Outbox does the sending.
@MainActor
final class Outbox {
    /// A message that waited longer than this is not sent by itself any more.
    static let autoSendLimit: TimeInterval = 5 * 60
    /// What nobody sent or discarded in this time is dropped at the next start.
    private static let keep: TimeInterval = 30 * 24 * 3600

    private(set) var items: [OutboxItem]
    /// Message under way per conversation: one at a time, so they arrive in order. `run` tells one attempt from the next.
    private var underWay: [String: (id: String, run: Int)] = [:]
    private var shellsUnderWay: Set<String> = []
    private var runs = 0
    /// Sent by the user on a working link. Without it a message goes out only if the conversation did not move on.
    private var byUser: Set<String> = []
    /// Sent again once already because the conversation had to be loaded first.
    private var reloaded: Set<String> = []
    private let disk: OutboxDisk?
    /// Bytes that are not on disk (yet).
    private var held: [String: Data] = [:]
    /// Sent into a running turn just now: the queue tray is about to show it, so it gets no bubble yet.
    private var quiet: Set<String> = []
    /// The transcript rows of what is shown, so a row stays the same one through every state.
    private var bubbles: [String: MessageItem] = [:]

    init(disk: OutboxDisk? = nil, now: Date = Date()) {
        self.disk = disk
        items = (disk?.load() ?? []).filter { now.timeIntervalSince($0.writtenAt) < Self.keep }
    }

    // MARK: reading

    func item(_ id: String) -> OutboxItem? { items.first { $0.id == id } }
    func items(in sessionId: String) -> [OutboxItem] { items.filter { $0.sessionId == sessionId } }
    func isUnderWay(_ id: String) -> Bool { shellsUnderWay.contains(id) || underWay.values.contains { $0.id == id } }
    func isCurrent(_ id: String, run: Int) -> Bool {
        guard let item = item(id), let u = underWay[item.sessionId] else { return false }
        return u.id == id && u.run == run
    }
    func isByUser(_ id: String) -> Bool { byUser.contains(id) }
    func isQuiet(_ id: String) -> Bool { quiet.contains(id) }
    func data(_ blob: String) -> Data? { held[blob] ?? disk?.blob(blob) }

    /// Ids to ask the bridge about on attach: whatever may have reached it and is not being answered right now.
    func toAskAbout(in sessionId: String) -> [String] {
        items(in: sessionId).filter { $0.attempted && !isUnderWay($0.id) }.map(\.id)
    }

    /// Conversations that need the link though nobody looks at them, with their agent.
    var sessionsNeedingLink: [String: String] {
        var out: [String: String] = [:]
        for i in items where !i.state.isNotSent { out[i.sessionId] = i.agent }
        return out
    }

    /// Something of this conversation is still on its way to the bridge (its queue is the bridge's own business).
    func isBusy(_ sessionId: String) -> Bool {
        items(in: sessionId).contains { $0.state == .waiting || $0.state == .discarding }
    }

    /// When the next waiting message will have waited too long.
    var nextDeadline: Date? {
        items.filter(ages).map { $0.writtenAt.addingTimeInterval(Self.autoSendLimit) }.min()
    }

    /// One that may have arrived is not called unsent before the bridge was asked.
    private func ages(_ i: OutboxItem) -> Bool {
        i.kind == .message && i.state == .waiting && !i.attempted && !byUser.contains(i.id) && !isUnderWay(i.id)
    }

    /// The user's bubble for an item: what the bridge will echo (text, then images, then files), drawn before it does.
    func bubble(_ item: OutboxItem) -> MessageItem {
        if let b = bubbles[item.id] { return b }
        let text = item.kind == .shell ? "<bash-input>\(item.text)</bash-input>" : item.text
        let b = MessageItem(role: .user, text: text, messageId: nil)
        b.synthetic = true
        b.promptId = item.id
        b.images = item.images.compactMap { data($0).map { .local($0) } }
        b.files = item.files.map(Self.ref)
        bubbles[item.id] = b
        return b
    }

    private static func ref(_ f: OutboxItem.File) -> FileRef {
        if let r = f.link.flatMap({ FileRef(block: $0) }) { return r }
        var r = FileRef(name: f.name, path: f.localPath ?? f.blob ?? f.name, size: f.size)
        r.isHere = true
        return r
    }

    // MARK: writing

    /// `sendingNow`: the user sees a working link and the conversation as it is.
    @discardableResult
    func write(_ text: String, images: [Data] = [], files: [PendingFile] = [], steer: Bool = false, kind: OutboxItem.Kind = .message,
               id: String = UUID().uuidString, in sessionId: String, agent: String, after: PromptBasis?, sendingNow: Bool, now: Date = Date()) -> OutboxItem {
        var item = OutboxItem(id: id, sessionId: sessionId, agent: agent, kind: kind, text: text, steer: steer, writtenAt: now, after: after)
        var added: [String: Data] = [:]
        func hold(_ data: Data) -> String {
            let name = UUID().uuidString
            added[name] = data
            return name
        }
        item.images = images.map(hold)
        item.files = files.map { f in
            switch f.source {
            case .upload(let data): return OutboxItem.File(name: f.name, size: data.count, blob: hold(data))
            #if os(macOS)
            case .hostPath(let url, _, let size, let isDirectory):
                return OutboxItem.File(name: f.name, size: size, localPath: url.path, isDirectory: isDirectory)
            #endif
            }
        }
        if sendingNow { byUser.insert(id) }
        items.append(item)
        save(adding: added)
        return item
    }

    /// The next message to go out in a conversation; nil while one is under way or none waits.
    func next(in sessionId: String, now: Date = Date()) -> OutboxItem? {
        guard underWay[sessionId] == nil else { return nil }
        expire(now: now)
        return items.first { $0.sessionId == sessionId && $0.kind == .message && $0.state == .waiting }
    }

    /// Messages that waited too long stop going out by themselves; the conversations they are in.
    @discardableResult
    func expire(now: Date = Date()) -> Set<String> {
        var changed = Set<String>()
        for i in items.indices where ages(items[i]) && now.timeIntervalSince(items[i].writtenAt) >= Self.autoSendLimit {
            items[i].state = .late
            changed.insert(items[i].sessionId)
        }
        if !changed.isEmpty { save() }
        return changed
    }

    // MARK: on its way

    func begin(_ id: String) -> Int {
        runs += 1
        if let item = item(id) {
            if item.kind == .shell { shellsUnderWay.insert(id) } else { underWay[item.sessionId] = (id, runs) }
        }
        return runs
    }

    /// A frame with it is about to leave.
    func attempt(_ id: String) { change(id) { $0.attempted = true } }

    func uploaded(_ id: String, file index: Int, as link: JSON) {
        change(id) { if $0.files.indices.contains(index) { $0.files[index].link = link } }
        // the echo names it the same way
        if let item = item(id), let b = bubbles[id] { b.files = item.files.map(Self.ref) }
    }

    func setQuiet(_ id: String, _ on: Bool) {
        if on { quiet.insert(id) } else { quiet.remove(id) }
    }

    /// Not under way any more, and still to be sent.
    func release(_ id: String) {
        shellsUnderWay.remove(id)
        for (sid, u) in underWay where u.id == id { underWay[sid] = nil }
    }

    /// True once per message: load the conversation and send it again.
    func reloadOnce(_ id: String) -> Bool { reloaded.insert(id).inserted }

    /// The connection went: nothing is under way any more, and what waits goes out by itself later (or not).
    func linkDown() {
        underWay = [:]
        shellsUnderWay = []
        byUser = []
        reloaded = []
        quiet = []
    }

    /// The bridge has it in its queue.
    func handOver(_ id: String) {
        guard item(id)?.state != .discarding else { return }
        release(id)
        change(id) { $0.state = .handedOver }
    }

    func setNotSent(_ id: String, _ why: OutboxItem.State) {
        release(id)
        guard item(id)?.state != .discarding else { remove(id); return }
        change(id) { $0.state = why }
    }

    /// Done with: the bridge has it for good, or the user has it back.
    func remove(_ id: String) {
        release(id)
        byUser.remove(id)
        reloaded.remove(id)
        quiet.remove(id)
        bubbles[id] = nil
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let gone = items.remove(at: i)
        for b in gone.blobs { held[b] = nil }
        save(removing: gone.blobs)
    }

    /// What the bridge says became of an item it was asked about.
    func apply(_ status: PromptStatus) {
        guard let item = item(status.id), !isUnderWay(status.id) else { return }
        switch status.state {
        case .unknown:
            // it never got there, or it waited in the queue of a bridge that restarted
            if item.state == .discarding { remove(item.id); return }
            change(item.id) {
                $0.attempted = false
                if $0.kind == .shell { $0.state = $0.state.isNotSent ? $0.state : .late } else if $0.state == .handedOver { $0.state = .waiting }
            }
        case .accepted:
            if item.kind == .shell { remove(item.id) }
            else if item.state == .handedOver { change(item.id) { $0.state = .waiting } }
        case .queued:
            if item.state != .discarding { handOver(item.id) }
        case .running, .done, .dropped:
            remove(item.id)
        case .unsure:
            setNotSent(item.id, .unsure)
        }
    }

    // MARK: the user's choice

    /// Send on one that was not sent. It goes to the end, as if written now. One nobody can account for gets a new id:
    /// the user decided that it runs again.
    func sendAgain(_ id: String, after: PromptBasis?, sendingNow: Bool, now: Date = Date()) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].state.isNotSent else { return }
        var item = items.remove(at: i)
        if item.state == .unsure {
            item.id = UUID().uuidString
            item.attempted = false
            bubbles[item.id] = bubbles.removeValue(forKey: id)
            bubbles[item.id]?.promptId = item.id
        }
        item.state = .waiting
        item.writtenAt = now
        item.after = after
        reloaded.remove(id)
        if sendingNow { byUser.insert(item.id) }
        items.append(item)
        save()
    }

    func discard(_ id: String) {
        guard let item = item(id) else { return }
        if item.attempted { change(id) { $0.state = .discarding } } else { remove(id) }
    }

    /// The files as the composer had them.
    func pendingFiles(_ item: OutboxItem) -> [PendingFile] { item.files.compactMap(pendingFile) }

    func pendingFile(_ f: OutboxItem.File) -> PendingFile? {
        if let blob = f.blob { return data(blob).map { PendingFile(name: f.name, data: $0) } }
        #if os(macOS)
        if let path = f.localPath {
            return PendingFile(name: f.name, localURL: URL(fileURLWithPath: path, isDirectory: f.isDirectory), mappedPath: path,
                               size: f.size, isDirectory: f.isDirectory)
        }
        #endif
        return nil
    }

    // MARK: storage

    private func change(_ id: String, _ body: (inout OutboxItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let before = items[i]
        body(&items[i])
        if items[i] != before { save() }
    }

    private func save(adding: [String: Data] = [:], removing: [String] = []) {
        held.merge(adding) { $1 }
        guard let disk else { return }
        let names = Array(adding.keys)
        disk.save(items, adding: adding, removing: removing) { written in
            guard written else { return }
            Task { @MainActor [weak self] in for n in names { self?.held[n] = nil } }
        }
    }
}

/// The outbox on disk: an index, and one file per picture or attachment. Written in order on a queue of its own, blobs
/// before the index that names them, the index in one step, so a kill at any moment leaves a readable outbox.
final class OutboxDisk: @unchecked Sendable {
    private let directory: URL
    private let queue = DispatchQueue(label: "dev.leash.outbox", qos: .userInitiated)
    private var index: URL { directory.appendingPathComponent("outbox.json") }

    init?(directory: URL?) {
        guard var url = directory else { return nil }
        do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) } catch { return nil }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        self.directory = url
    }

    /// Application Support/Outbox.
    static func standard() -> OutboxDisk? {
        let base = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return OutboxDisk(directory: base?.appendingPathComponent("Outbox", isDirectory: true))
    }

    func load() -> [OutboxItem] {
        queue.sync {
            guard let data = try? Data(contentsOf: index), let items = try? JSONDecoder().decode([OutboxItem].self, from: data) else { return [] }
            // written, but the app was killed before the index named them (or after it stopped to)
            let known = Set(items.flatMap(\.blobs) + [index.lastPathComponent])
            for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] where !known.contains(name) {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
            return items
        }
    }

    func save(_ items: [OutboxItem], adding: [String: Data], removing: [String], done: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            do {
                for (name, data) in adding { try data.write(to: directory.appendingPathComponent(name), options: .atomic) }
                try JSONEncoder().encode(items).write(to: index, options: .atomic)
                for name in removing { try? FileManager.default.removeItem(at: directory.appendingPathComponent(name)) }
                done(true)
            } catch { done(false) }
        }
    }

    func blob(_ name: String) -> Data? {
        queue.sync { try? Data(contentsOf: directory.appendingPathComponent(name), options: .mappedIfSafe) }
    }

    /// Everything saved so far is on disk (tests).
    func flush() { queue.sync {} }
}
