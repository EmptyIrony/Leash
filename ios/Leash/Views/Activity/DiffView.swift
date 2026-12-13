import SwiftUI

enum DiffLine: Hashable {
    case same(String), add(String), del(String), gap(Int)
}

enum LineDiff {
    private final class CacheKey: NSObject {
        let old: String
        let new: String
        let precomputedHash: Int
        init(old: String, new: String) {
            self.old = old
            self.new = new
            var h = Hasher()
            h.combine(old)
            h.combine(new)
            self.precomputedHash = h.finalize()
        }
        override var hash: Int { precomputedHash }
        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? CacheKey else { return false }
            return precomputedHash == other.precomputedHash && old == other.old && new == other.new
        }
    }

    private final class CacheEntry: NSObject {
        let full: [DiffLine]
        let hunks: [DiffLine]
        let add: Int
        let del: Int
        init(full: [DiffLine], hunks: [DiffLine], add: Int, del: Int) {
            self.full = full
            self.hunks = hunks
            self.add = add
            self.del = del
        }
    }

    private static let cache: NSCache<CacheKey, CacheEntry> = {
        let c = NSCache<CacheKey, CacheEntry>()
        #if os(iOS)
        c.countLimit = 128
        #else
        c.countLimit = 256
        #endif
        return c
    }()

    static func trimCache() {
        cache.removeAllObjects()
    }

    static func cached(old: String?, new: String) -> (full: [DiffLine], hunks: [DiffLine], stats: (add: Int, del: Int)) {
        let oldStr = old ?? ""
        let key = CacheKey(old: oldStr, new: new)
        if let hit = cache.object(forKey: key) {
            return (hit.full, hit.hunks, (hit.add, hit.del))
        }
        let full = computeUncached(old: oldStr, new: new)
        let hunkLines = hunks(full)
        let st = stats(full)
        cache.setObject(CacheEntry(full: full, hunks: hunkLines, add: st.add, del: st.del), forKey: key)
        return (full, hunkLines, st)
    }

    static func compute(old: String?, new: String) -> [DiffLine] {
        cached(old: old, new: new).full
    }

    private static func computeUncached(old: String, new: String) -> [DiffLine] {
        let a = old.isEmpty ? [] : old.components(separatedBy: "\n")
        let b = new.components(separatedBy: "\n")
        if a.isEmpty { return b.map { .add($0) } }
        if a == b { return a.map { .same($0) } }

        // Trim common prefix and suffix lines first: turns a small edit in a 2,000-line file from O(N^2) into O(1).
        var prefix = 0
        let minLen = min(a.count, b.count)
        while prefix < minLen && a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < (minLen - prefix) && a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }

        let midA = Array(a[prefix..<(a.count - suffix)])
        let midB = Array(b[prefix..<(b.count - suffix)])

        var out: [DiffLine] = []
        out.reserveCapacity(max(a.count, b.count) + 8)
        for idx in 0..<prefix { out.append(.same(a[idx])) }

        if midA.isEmpty {
            for line in midB { out.append(.add(line)) }
        } else if midB.isEmpty {
            for line in midA { out.append(.del(line)) }
        } else if midA.count * midB.count > 4_000_000 {
            for line in midA { out.append(.del(line)) }
            for line in midB { out.append(.add(line)) }
        } else {
            let diff = midB.difference(from: midA)
            var removed = Set<Int>(), inserted = Set<Int>()
            for c in diff {
                switch c {
                case .remove(let o, _, _): removed.insert(o)
                case .insert(let o, _, _): inserted.insert(o)
                }
            }
            var i = 0, j = 0
            while i < midA.count || j < midB.count {
                if i < midA.count && removed.contains(i) { out.append(.del(midA[i])); i += 1 }
                else if j < midB.count && inserted.contains(j) { out.append(.add(midB[j])); j += 1 }
                else if i < midA.count && j < midB.count { out.append(.same(midA[i])); i += 1; j += 1 }
                else if i < midA.count { out.append(.del(midA[i])); i += 1 }
                else { out.append(.add(midB[j])); j += 1 }
            }
        }

        if suffix > 0 {
            for idx in (a.count - suffix)..<a.count { out.append(.same(a[idx])) }
        }
        return out
    }

    /// Keep `context` unchanged lines around each change, collapse the rest.
    static func hunks(_ lines: [DiffLine], context: Int = 3) -> [DiffLine] {
        var keep = [Bool](repeating: false, count: lines.count)
        for (idx, l) in lines.enumerated() {
            if case .same = l { continue }
            for k in max(0, idx - context)...min(lines.count - 1, idx + context) { keep[k] = true }
        }
        var out: [DiffLine] = []
        var skipped = 0
        for (idx, l) in lines.enumerated() {
            if keep[idx] {
                if skipped > 0 { out.append(.gap(skipped)); skipped = 0 }
                out.append(l)
            } else { skipped += 1 }
        }
        if skipped > 0 { out.append(.gap(skipped)) }
        return out
    }

    static func stats(_ lines: [DiffLine]) -> (add: Int, del: Int) {
        var a = 0, d = 0
        for l in lines { if case .add = l { a += 1 } else if case .del = l { d += 1 } }
        return (a, d)
    }
}

struct DiffView: View {
    let path: String
    let old: String?
    let new: String
    var openFile: ((String) -> Void)? = nil
    var maxCollapsedLines = 400
    @State private var showAll = false

    var body: some View {
        let computed = LineDiff.cached(old: old, new: new)
        let full = computed.full
        let lines = showAll ? full : computed.hunks
        let s = computed.stats
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Button { openFile?(path) } label: {
                    #if os(macOS)
                    Text(path).font(Theme.MacFont.codeMetaMono).lineLimit(1).truncationMode(.head)
                    #else
                    Text(path).font(.caption.monospaced()).lineLimit(1).truncationMode(.head)
                    #endif
                }.buttonStyle(.pressable(scale: 1))
                    .fileMenu(path)
                Spacer()
                Text("+\(s.add)").foregroundStyle(.green)
                Text("-\(s.del)").foregroundStyle(.red)
            }
            #if os(macOS)
            .font(Theme.MacFont.codeMetaMono)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(Theme.macHoverBg)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.macHairline).frame(height: 1) }
            #else
            .font(.caption.monospaced())
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(Theme.hairline)
            #endif

            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(lines.prefix(showAll ? 5000 : maxCollapsedLines).enumerated()), id: \.offset) { _, l in
                        row(l)
                    }
                }
                .padding(.vertical, 4)
            }
            if lines.count > maxCollapsedLines && !showAll || full.count != lines.count {
                Button(showAll ? LocalizedStringKey("Show changes only") : LocalizedStringKey("Show whole file")) { showAll.toggle() }
                    #if os(macOS)
                    .font(Theme.MacFont.meta)
                    #else
                    .font(.caption)
                    #endif
                    .padding(8)
            }
        }
        .background(Theme.bgSunken)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
        #if os(macOS)
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous).strokeBorder(Theme.macSunkenBorder, lineWidth: 1))
        #else
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
        #endif
    }

    @ViewBuilder private func row(_ l: DiffLine) -> some View {
        switch l {
        case .same(let t): line(" ", t, bg: .clear, fg: .primary)
        case .add(let t): line("+", t, bg: Color.green.opacity(0.15), fg: .primary)
        case .del(let t): line("-", t, bg: Color.red.opacity(0.15), fg: .primary)
        case .gap(let n):
            #if os(macOS)
            Text("⋯ \(n) unchanged lines").font(Theme.MacFont.meta).foregroundStyle(Theme.textTertiary).padding(.horizontal, 10).padding(.vertical, 3)
            #else
            Text("⋯ \(n) unchanged lines").font(.caption2).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.vertical, 3)
            #endif
        }
    }

    private func line(_ sign: String, _ t: String, bg: Color, fg: Color) -> some View {
        Text(sign + " " + t)
            #if os(macOS)
            .font(Theme.MacFont.diff)
            #else
            .font(.caption2.monospaced())
            #endif
            .foregroundStyle(fg)
            .fixedSize(horizontal: true, vertical: false)
            #if os(macOS)
            .padding(.horizontal, 10).padding(.vertical, 1.5)
            #else
            .padding(.horizontal, 8).padding(.vertical, 1)
            #endif
            .frame(minWidth: 0, alignment: .leading)
            .background(bg)
    }
}
