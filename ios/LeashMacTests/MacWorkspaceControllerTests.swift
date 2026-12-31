import XCTest
@testable import Leash

/// The switch in Settings › Local and the connection to the bridge: what they start and stop on this Mac.
final class MacWorkspaceControllerTests: MacWorkspaceTestCase {
    @MainActor
    private func makeController(_ servers: [MacLocalMcpServerConfig] = []) throws -> (MacLocalWorkspaceController, AppModel) {
        var config = config(picked: [project])
        config.mcpServers = servers
        config.skillPaths = []
        try config.save(home: home)
        let (controller, model) = (MacLocalWorkspaceController(home: home, path: path), AppModel(persisting: false))
        model.connection = .connected
        controller.bind(to: model)
        return (controller, model)
    }

    private func bash(_ command: String, background: Bool = false) throws -> WorkspaceRequestPush {
        let call = call(.bash, bash: bashArgs(command, background: background), conversation: "a")
        return WorkspaceRequestPush(id: UUID().uuidString, kind: .workspaceTool, root: project, payload: try json(call), timeoutMs: 60_000)
    }

    @MainActor
    private func waits(_ seconds: TimeInterval = 5, for what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () throws -> Bool) async throws {
        let deadline = MacProcessRunner.now() + seconds
        while try !condition() {
            guard MacProcessRunner.now() < deadline else { return XCTFail(what, file: file, line: line) }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// `setEnabled` is what the switch calls.
    @MainActor
    func testSwitchingOffStopsARunningCommandAndWhatItStarted() async throws {
        let (controller, model) = try makeController()
        let marker = "sleep 65.\(UInt16.random(in: 1000...9999))"
        model.onWorkspaceRequest?(try bash("\(marker) & (\(marker); true) | cat; echo never > late"))
        try await waits(for: "it never started") { try isRunning(marker) }
        controller.setEnabled(false)
        try await waits(for: "it still runs") { try !isRunning(marker) }
        XCTAssertFalse(MacPath.hasEntry(project + "/late"))

        model.onWorkspaceRequest?(try bash("touch late"))
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertFalse(MacPath.hasEntry(project + "/late"), "off is off")
        guard case .fine(let saved) = MacLocalWorkspaceConfig.load(home: home) else { return XCTFail("the settings are damaged") }
        XCTAssertFalse(saved.enabled)
    }

    @MainActor
    func testALostConnectionStopsARunningCommand() async throws {
        let (_controller, model) = try makeController()
        let marker = "sleep 66.\(UInt16.random(in: 1000...9999))"
        model.onWorkspaceRequest?(try bash(marker))
        try await waits(for: "it never started") { try isRunning(marker) }
        model.connection = .idle
        try await waits(for: "it still runs") { try !isRunning(marker) }
        withExtendedLifetime(_controller) {}
    }

    @MainActor
    func testACommandInTheBackgroundOutlivesALostConnectionButNotTheSwitch() async throws {
        let (controller, model) = try makeController()
        let marker = "sleep 69.\(UInt16.random(in: 1000...9999))"
        model.onWorkspaceRequest?(try bash("\(marker) & \(marker)", background: true))
        try await waits(for: "it never started") { try isRunning(marker) }
        model.connection = .idle
        try await Task.sleep(nanoseconds: 1_000_000_000)
        model.connection = .connected
        model.onBridgeReadyForWorkspace?()
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertTrue(try isRunning(marker), "a network fault must not end a build")
        controller.setEnabled(false)
        try await waits(for: "it still runs") { try !isRunning(marker) }
    }

    @MainActor
    func testQuittingEndsWhatRunsInTheBackground() async throws {
        let (controller, model) = try makeController()
        let marker = "sleep 70.\(UInt16.random(in: 1000...9999))"
        model.onWorkspaceRequest?(try bash("trap '' TERM; \(marker) & \(marker); \(marker)", background: true))
        try await waits(for: "it never started") { try isRunning(marker) }
        // on the main thread, as the app does it
        within(4) { controller.quit() }
        XCTAssertFalse(try isRunning(marker))
    }

    @MainActor
    func testAFolderThatIsNotAllowedAnyMoreEndsItsCommands() async throws {
        let (controller, model) = try makeController()
        let marker = "sleep 72.\(UInt16.random(in: 1000...9999))"
        model.onWorkspaceRequest?(try bash(marker, background: true))
        try await waits(for: "it never started") { try isRunning(marker) }
        controller.update { $0.name = "Another name" }
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertTrue(try isRunning(marker))
        let other = home.path + "/other"
        try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
        controller.update { $0.allowedRoots = [other] }
        try await waits(for: "it still runs") { try !isRunning(marker) }
    }

    @MainActor
    func testASlowServerHidesNoOther() async throws {
        let (controller, _) = try makeController([try makeServer("slow", before: "sleep 60"), try makeServer("quick")])
        try await waits(for: "the quick server is not there") { controller.mcpSummaries.map(\.id) == ["quick"] }
        XCTAssertTrue(controller.reloading)
        controller.setEnabled(false)
        try await waits(for: "it still asks") { !controller.reloading && controller.mcpSummaries.isEmpty }
    }
}
