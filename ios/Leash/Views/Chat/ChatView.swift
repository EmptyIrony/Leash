import SwiftUI
import PhotosUI

struct ChatView: View {
    @Environment(AppModel.self) var model
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.undoManager) var undoManager
    let store: ChatStore
    var openSession: (String) -> Void = { _ in }
    /// Shown inside a Team thread inspector: skips window navigation title and toolbar so they don't clash with Team's.
    var embedded = false
    /// The iPhone's Team tab is there (RootView): a conversation in a thread links to it, a standalone one can be handed
    /// over to the team. The Mac's MacChatHostView does both around ChatView.
    var openTeamThread: ((String) -> Void)? = nil
    #if os(macOS)
    /// Optional Mac Inspector callbacks: when provided, clicking files or changed-files cards opens them right beside
    /// the conversation instead of presenting blocking modal sheets.
    var onInspectFile: ((String) -> Void)? = nil
    var onInspectChanges: ((TurnChanges) -> Void)? = nil
    var onOpenUsage: (() -> Void)? = nil
    /// Bumped by ⌘⇧M on macOS to toggle live voice input in this chat's composer.
    var voiceToggleTick: Int = 0
    /// When true, omits the opaque canvas background so the Mac project thread layer can sit between canvas and text.
    var transparentCanvas: Bool = false
    /// Optional Mac project thread probe for `rect(ofRow:)` endpoints, pinning state, and user-scroll interruption.
    var threadProbe: MacTranscriptThreadProbe? = nil
    var onThreadMetrics: ((Bool, CGFloat, Set<AnyHashable>) -> Void)? = nil
    #endif
    #if os(macOS)
    @State var macComposer = MacComposerState()
    #endif
    #if os(iOS)
    @State var teamHandOver: IOSTeamHandoverMode?
    @State var iosComposer = IOSComposerState()
    @AppStorage("iosNativeTranscript") var iosNativeTranscript = true
    @State var iosScrollTick = 0
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    #endif

    /// Following the newest output; cleared when the user scrolls up, set again at the bottom or on send.
    @State var pinned = true
    /// Keeps the transcript also while another screen covers this one.
    @State var transcriptHold = TranscriptHold()
    @State var scrollHelper = ScrollHelper()
    @State var userScrolling = false
    @State var lastAtEnd = true
    @State var lastExactAtEnd = true
    /// Keeps transcript rows hidden for one tick until the initial bottom jump lands, avoiding a flash of row 0.
    @State var initialPositioned = false
    @State var fileToOpen: String?
    /// A turn's "files changed" row was tapped.
    @State var changesShown: TurnChanges?
    /// A user message bubble targeted by "Undo to this point".
    @State var undoTarget: UndoTarget?
    /// An approve-everything mode (agy's Turbo, Claude Code's Bypass permissions) waiting for its one-time confirmation.
    @State var confirmMode: String?
    @State var sendTick = 0
    @State var stopTick = 0
    @State var showSecondOpinion = false
    @State var showQuota = false
    @State var showFiles = false
    /// "New Conversation Here" is waiting on the agent (session/new can take a while)
    @State var startingNew = false
    @State var newError: String?
    @AppStorage("turboConfirmed") var turboConfirmed = false
    #if os(macOS)
    /// The AppKit transcript (MacTranscriptList); false falls back to the SwiftUI `ScrollView` + `LazyVStack` one.
    @AppStorage("macNativeTranscript") var macNativeTranscript = true
    /// Bumped to ask the AppKit transcript for an animated scroll to the end.
    @State var macScrollTick = 0
    #endif
    @AppStorage("bypassConfirmed") var bypassConfirmed = false
    @Namespace var quotaNS
    /// A message on its way has waited ≥ 2 s for its echo: show "Sending…" under it.
    @State var sendingSlow = false
    /// The agent's mark above an empty conversation.
    @ScaledMetric(relativeTo: .title2) var emptyMark: CGFloat = 28
    #if os(macOS)
    /// The detail column's width: the transcript and the composer keep 24 pt margins, 16 pt in a narrow window.
    @State var detailWidth: CGFloat = 800
    @State var isDropTargeted = false
    var sideMargin: CGFloat { detailWidth < 560 ? 16 : 24 }
    #endif

    var pendingHere: [PendingRequest] { model.pendingFor(store.sessionId) }
    var permissionRequests: [PendingRequest] { pendingHere.filter { $0.isPermission } }
    var questionRequests: [PendingRequest] { pendingHere.filter { !$0.isPermission } }


    #if os(macOS)
    init(
        store: ChatStore,
        openSession: @escaping (String) -> Void = { _ in },
        embedded: Bool = false,
        openTeamThread: ((String) -> Void)? = nil,
        onInspectFile: ((String) -> Void)? = nil,
        onInspectChanges: ((TurnChanges) -> Void)? = nil,
        onOpenUsage: (() -> Void)? = nil,
        voiceToggleTick: Int = 0,
        transparentCanvas: Bool = false,
        threadProbe: MacTranscriptThreadProbe? = nil,
        onThreadMetrics: ((Bool, CGFloat, Set<AnyHashable>) -> Void)? = nil
    ) {
        self.store = store
        self.openSession = openSession
        self.embedded = embedded
        self.openTeamThread = openTeamThread
        self.onInspectFile = onInspectFile
        self.onInspectChanges = onInspectChanges
        self.onOpenUsage = onOpenUsage
        self.voiceToggleTick = voiceToggleTick
        self.transparentCanvas = transparentCanvas
        self.threadProbe = threadProbe
        self.onThreadMetrics = onThreadMetrics
    }
    #else
    init(
        store: ChatStore,
        openSession: @escaping (String) -> Void = { _ in },
        embedded: Bool = false,
        openTeamThread: ((String) -> Void)? = nil
    ) {
        self.store = store
        self.openSession = openSession
        self.embedded = embedded
        self.openTeamThread = openTeamThread
    }
    #endif

    // Split into small pieces so the type checker stays fast.
    var body: some View {
        if ChatViewInstrumentation.trackBodyEvaluations {
            ChatViewInstrumentation.bodyEvaluations += 1
        }
        return lifecycle(folderActions(chrome(scrollArea)))
    }

    /// Unified rows inside the lazy transcript stack so programmatic scrolls always resolve a `ForEach` element ID
    /// (jumping to a trailing sibling or `.bottom` edge on a `LazyVStack` with variable-height rows can strand the
    /// viewport on an inflated height estimate with no rows realized).
    enum TranscriptRow: Identifiable {
        case historyLoader
        case item(DisplayItem, isFirst: Bool)
        case stop(String)
        case reloadError(String)
        case locked(String)

        enum ID: Hashable {
            case historyLoader
            case item(UUID)
            case stop
            case reloadError
            case locked
        }

        var id: ID {
            switch self {
            case .historyLoader: return .historyLoader
            case .item(let item, _): return .item(item.id)
            case .stop: return .stop
            case .reloadError: return .reloadError
            case .locked: return .locked
            }
        }
    }

    /// What pinning needs from the scroll view: content height, container height, bottom inset (composer + trays)
    /// and whether the visible area reaches the end.
    struct ScrollMetrics: Equatable {
        var contentHeight: Int
        var containerHeight: Int
        var bottomInset: Int
        /// Close enough to the bottom for manual scrolling to re-pin.
        var atEnd: Bool
        /// Actually flush with the bottom (no small new row like "Thinking…" or a wrapped line clipped below).
        var exactAtEnd: Bool
        /// The visible area runs past the end: content shrank under a scroll that was at the bottom (a lazy row
        /// measured shorter than its estimate). The scroll view doesn't pull back on its own, so it reads blank
        /// until touched.
        var pastEnd: Bool
    }


    struct ChipOverflow: Equatable {
        var leading = false
        var trailing = false
    }

    /// What the primary circle shows. One control whose fill and symbol morph in place between these.
    enum ActionGlyph: Equatable {
        case stop
        case send(shell: Bool)
        case disabled(shell: Bool)

        var symbol: String {
            switch self {
            case .stop: return "stop.fill"
            case .send(let shell), .disabled(let shell): return shell ? "return" : "arrow.up"
            }
        }
        var isDisabled: Bool {
            if case .disabled = self { return true }
            return false
        }
    }
}

/// Lightweight test hook proving composer typing never re-evaluates `ChatView.body`.
enum ChatViewInstrumentation {
    @MainActor static var trackBodyEvaluations = false
    @MainActor static var bodyEvaluations = 0
}
