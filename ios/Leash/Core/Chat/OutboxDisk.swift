import Foundation

/// The outbox on disk: an index, and one file per picture or attachment. Written in order on a queue of its own, blobs
/// before the index that names them, the index in one step, so a kill at any moment leaves a readable outbox.
final class OutboxDisk: @unchecked Sendable {
    private let directory: URL
    private let queue = DispatchQueue(label: "dev.leash.outbox", qos: .userInitiated)
    private var index: URL { directory.appendingPathComponent("outbox.json") }
    /// An index with something in it that could not be understood, kept as it was.
    private var damaged: URL { directory.appendingPathComponent("outbox-damaged.json") }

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

    /// Nil when there is an index that cannot be read now (an iPhone not unlocked since it started): it must not be
    /// written over.
    func load() -> [OutboxItem]? {
        queue.sync {
            guard FileManager.default.fileExists(atPath: index.path) else { return [] }
            guard let data = try? Data(contentsOf: index) else { return nil }
            let rows = try? JSONDecoder().decode([Row].self, from: data)
            let items = (rows ?? []).compactMap(\.item)
            if items.count != rows?.count { try? data.write(to: damaged, options: .atomic) }
            // written, but the app was killed before the index named them (or after it stopped to)
            guard !FileManager.default.fileExists(atPath: damaged.path) else { return items }
            let known = Set(items.flatMap(\.blobs) + [index.lastPathComponent])
            for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] where !known.contains(name) {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
            return items
        }
    }

    /// One item that cannot be decoded does not take the others with it.
    private struct Row: Decodable {
        let item: OutboxItem?
        init(from decoder: Decoder) throws { item = try? OutboxItem(from: decoder) }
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
