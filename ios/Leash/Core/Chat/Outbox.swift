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
        /// The transcript shows it, or is about to. Kept, out of sight, until the turn is over: a bridge that stops before
        /// the agent has it can only say so to an app that still asks.
        case taken
        /// Not sent, and not by itself any more: it waited too long, someone wrote in the conversation meanwhile, the
        /// bridge refused it.
        case late, movedOn, failed
        /// A message before it in the conversation was not sent, so this one is the user's to send as well.
        case held
        /// The bridge stopped while it was on its way to the agent, and cannot say whether it got there.
        case unsure
        /// Thrown away by the user after it had left once; the bridge still has to hear of it.
        case discarding

        var isNotSent: Bool { self == .late || self == .movedOn || self == .failed || self == .held || self == .unsure }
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
        /// The host clears uploads away after three days.
        var uploadedAt: Date?

        func needsUpload(now: Date = Date()) -> Bool {
            guard link != nil else { return true }
            return blob != nil && now.timeIntervalSince(uploadedAt ?? .distantPast) > 24 * 3600
        }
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
    /// The user took it out of the bridge's queue to have it back, and the answer may have been lost.
    var wantedBack: Bool?
    /// What was not sent already when the user wrote this: they saw it and wrote on, so it does not hold this one.
    var seen: [String]?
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
    /// The bridge remembers what it ran for seven days. When it does not know one older than this, that says nothing.
    static let bridgeRemembers: TimeInterval = 6 * 24 * 3600

    private(set) var items: [OutboxItem]
    /// Message under way per conversation: one at a time, so they arrive in order. `run` tells one attempt from the next.
    private var underWay: [String: (id: String, run: Int)] = [:]
    private var shellsUnderWay: Set<String> = []
    private var runs = 0
    /// Given to the bridge on this connection, and not answered yet.
    private var calls: Set<String> = []
    /// The bridge is being told that these are not wanted.
    private var unsending: Set<String> = []
    /// Sent by the user on a working link, and on its way since. Without it a message goes out only in time, and only if
    /// the conversation did not move on. It is lost for good as soon as the message has to wait for anything else (`park`,
    /// `conversationLeft`, `linkDown`).
    private var byUser: Set<String> = []
    /// Sent again once already because the conversation had to be loaded first.
    private var reloaded: Set<String> = []
    private let disk: OutboxDisk?
    /// What is on disk could not be read yet, and is not written over before it was.
    private var unread = false
    /// The last save failed: the next one writes the bytes again too.
    private var diskFailed = false
    /// Bytes that are not on disk (yet).
    private var held: [String: Data] = [:]
    /// Sent into a running turn just now: the queue tray is about to show it, so it gets no bubble yet.
    private var quiet: Set<String> = []
    /// The transcript rows of what is shown, so a row stays the same one through every state.
    private var bubbles: [String: MessageItem] = [:]

    init(disk: OutboxDisk? = nil, now: Date = Date()) {
        self.disk = disk
        items = []
        unread = disk != nil
        readDisk(now: now)
    }

    /// Reads what is on disk, if that was not possible before. True when there is something new.
    @discardableResult
    func readDisk(now: Date = Date()) -> Bool {
        guard unread, let kept = disk?.load() else { return false }
        unread = false
        items = kept.filter { now.timeIntervalSince($0.writtenAt) < Self.keep } + items
        return !kept.isEmpty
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
    func isUnsending(_ id: String) -> Bool { unsending.contains(id) }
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
        item.seen = items(in: sessionId).filter(\.state.isNotSent).map(\.id)
        put(item, byUser: sendingNow, ahead: sendingNow)
        save(adding: added)
        return item
    }

    /// `ahead`: before what was not sent, as the transcript is about to have it.
    private func put(_ item: OutboxItem, byUser sendingNow: Bool, ahead: Bool) {
        if sendingNow { byUser.insert(item.id) }
        let at = ahead ? items.firstIndex { $0.sessionId == item.sessionId && $0.state.isNotSent } : nil
        items.insert(item, at: at ?? items.endIndex)
    }

    /// Something the user gets back without a composer to put it in: not sent, under an id of its own.
    func putBack(_ text: String, images: [Data], in sessionId: String, agent: String, now: Date = Date()) -> String {
        let names = images.map { _ in UUID().uuidString }
        var item = OutboxItem(id: UUID().uuidString, sessionId: sessionId, agent: agent, kind: .message, text: text, images: names, writtenAt: now)
        item.state = .failed
        items.append(item)
        save(adding: Dictionary(uniqueKeysWithValues: zip(names, images)))
        return item.id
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
        changed.formUnion(holdBack())
        if !changed.isEmpty { save() }
        return changed
    }

    /// Once a message is not sent, those after it in the conversation do not go out by themselves either: "now push it"
    /// is not what the user meant without the first half. One the bridge may have is not judged before it was asked. A
    /// command holds nothing.
    private func holdBack() -> Set<String> {
        var broken: [String: Set<String>] = [:], changed = Set<String>()
        for i in items.indices {
            let item = items[i]
            guard item.kind == .message else { continue }
            if item.state.isNotSent { broken[item.sessionId, default: []].insert(item.id) }
            guard broken[item.sessionId]?.isSubset(of: item.seen ?? []) == false, item.state == .waiting, !item.attempted, !isUnderWay(item.id) else { continue }
            items[i].state = .held
            byUser.remove(item.id)
            quiet.remove(item.id)
            changed.insert(item.sessionId)
        }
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
    func attempt(_ id: String) {
        calls.insert(id)
        change(id) { $0.attempted = true }
    }

    /// The bridge answered, or never will on this connection.
    func answered(_ id: String) { calls.remove(id) }

    func uploaded(_ id: String, file index: Int, as link: JSON, now: Date = Date()) {
        change(id) { if $0.files.indices.contains(index) { $0.files[index].link = link; $0.files[index].uploadedAt = now } }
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

    /// It could not go after all, and waits: from now on under the rules for what goes out by itself.
    func park(_ id: String) {
        release(id)
        byUser.remove(id)
        quiet.remove(id)
    }

    /// The conversation is locked, or not open any more: nothing in it is on its way as the user sent it.
    func conversationLeft(_ sessionId: String) {
        for i in items(in: sessionId) { byUser.remove(i.id); quiet.remove(i.id) }
    }

    /// True once per message: load the conversation and send it again.
    func reloadOnce(_ id: String) -> Bool { reloaded.insert(id).inserted }

    /// The connection went: nothing is under way any more, and what waits goes out by itself later (or not).
    func linkDown() {
        underWay = [:]
        shellsUnderWay = []
        calls = []
        unsending = []
        byUser = []
        reloaded = []
        quiet = []
    }

    /// The bridge has it in its queue.
    func handOver(_ id: String) {
        guard item(id)?.state != .discarding else { return }
        park(id)
        change(id) { $0.state = .handedOver; $0.wantedBack = nil }
    }

    /// Its echo came, or the bridge says that it runs: the transcript has it, and this copy waits for the end of the turn.
    func take(_ id: String) {
        guard let item = item(id) else { return }
        guard item.state != .discarding else { remove(id); return }
        park(id)
        bubbles[id] = nil   // its row is the transcript's now
        change(id) { $0.attempted = true; $0.state = .taken; $0.wantedBack = nil }
    }

    /// The turn (or the command) ended as it should: the agent has what was in it. One whose own call is still open is
    /// not in it yet, or the answer says so.
    func turnEnded(in sessionId: String, kind: OutboxItem.Kind = .message) {
        for i in items(in: sessionId) where i.kind == kind && i.state == .taken && !calls.contains(i.id) { remove(i.id) }
    }

    func setNotSent(_ id: String, _ why: OutboxItem.State) {
        park(id)
        guard item(id)?.state != .discarding else { remove(id); return }
        change(id) { $0.state = why }
    }

    /// Done with: the bridge has it for good, or the user has it back.
    func remove(_ id: String) {
        park(id)
        reloaded.remove(id)
        calls.remove(id)
        unsending.remove(id)
        bubbles[id] = nil
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let gone = items.remove(at: i)
        for b in gone.blobs { held[b] = nil }
        save(removing: gone.blobs)
    }

    /// What the bridge says became of an item it was asked about.
    func apply(_ status: PromptStatus, now: Date = Date()) {
        guard let item = item(status.id), !isUnderWay(status.id) else { return }
        let old = now.timeIntervalSince(item.writtenAt) >= Self.bridgeRemembers
        // the bridge had taken it, and nobody can say more by now: no question for the user
        if old, item.state == .taken, status.state == .unknown || status.state == .unsure { remove(item.id); return }
        switch status.state {
        case .unknown:
            // it never got there, or it waited in the queue of a bridge that restarted
            if item.state == .discarding { remove(item.id); return }
            if old { setNotSent(item.id, .unsure); return }
            change(item.id) {
                $0.attempted = false
                if $0.wantedBack == true { $0.state = .failed; $0.wantedBack = nil }
                else if $0.kind == .shell { $0.state = $0.state.isNotSent ? $0.state : .late }
                else if $0.state == .handedOver || $0.state == .taken { $0.state = .waiting }
            }
        case .accepted:
            if item.kind == .shell { take(item.id) }
            else if item.state == .handedOver || item.state == .taken { change(item.id) { $0.state = .waiting } }
        case .queued:
            handOver(item.id)
        case .running:
            take(item.id)
        case .done:
            remove(item.id)
        case .dropped:
            // the bridge does not take this id again
            if item.wantedBack == true { setNotSent(renew(item.id), .failed) } else { remove(item.id) }
        case .unsure:
            setNotSent(item.id, .unsure)
        }
    }

    // MARK: the user's choice

    /// Send on one that was not sent: as if written now, after what waits already and before the others that were not sent.
    /// One nobody can account for gets a new id: the user decided that it runs again.
    func sendAgain(_ id: String, after: PromptBasis?, sendingNow: Bool, now: Date = Date()) {
        guard let state = item(id)?.state, state.isNotSent else { return }
        let id = state == .unsure ? renew(id) : id
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items.remove(at: i)
        item.state = .waiting
        item.writtenAt = now
        item.after = after
        reloaded.remove(id)
        put(item, byUser: sendingNow, ahead: true)
        save()
    }

    /// The same message under an id the bridge has not had.
    @discardableResult
    private func renew(_ id: String) -> String {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return id }
        let new = UUID().uuidString
        items[i].id = new
        items[i].attempted = false
        items[i].wantedBack = nil
        bubbles[new] = bubbles.removeValue(forKey: id)
        bubbles[new]?.promptId = new
        return new
    }

    /// The user takes it out of the bridge's queue. If the answer gets lost, the next attach tells whether it is out.
    func wantBack(_ id: String, _ on: Bool = true) { change(id) { $0.wantedBack = on ? true : nil } }

    /// What a composer on screen takes over: the message is the composer's from here on. Nil when it is not there any
    /// more, or not all of it can be read (it then stays where it is, as not sent).
    func takeBack(_ id: String) -> (text: String, images: [Data], files: [PendingFile])? {
        guard let item = item(id), item.kind == .message, item.state == .failed else { return nil }
        let images = item.images.compactMap(data), files = item.files.compactMap(pendingFile)
        guard images.count == item.images.count, files.count == item.files.count else { return nil }
        remove(id)
        return (item.text, images, files)
    }

    func discard(_ id: String) {
        guard let item = item(id) else { return }
        if item.attempted { change(id) { $0.state = .discarding } } else { remove(id) }
    }

    /// The bridge hears that it is not wanted; the next message does not wait for that.
    func unsend(_ id: String, _ on: Bool) { if on { unsending.insert(id) } else { unsending.remove(id) } }

    /// The file as the composer had it.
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
        _ = holdBack()
        held.merge(adding) { $1 }
        readDisk()
        guard let disk, !unread else { diskFailed = true; return }
        let adding = diskFailed ? held : adding
        diskFailed = false
        let names = Array(adding.keys)
        disk.save(items, adding: adding, removing: removing) { written in
            Task { @MainActor [weak self] in
                if written { for n in names { self?.held[n] = nil } } else { self?.diskFailed = true }
            }
        }
    }
}
