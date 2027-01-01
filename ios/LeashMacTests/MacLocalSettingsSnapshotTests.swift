import SwiftUI
import XCTest
@testable import Leash

/// Settings › Local in English and Chinese, light and dark: with folders, MCP servers and Skills, and with nothing yet.
final class MacLocalSettingsSnapshotTests: MacWorkspaceTestCase {
    @MainActor
    private func render(_ name: String, height: CGFloat, _ workspace: MacLocalWorkspaceController, _ model: AppModel) {
        for (language, locale) in [("en", "en"), ("zh", "zh-Hans")] {
            for dark in [false, true] {
                renderSnapshot(
                    "settings-local-\(name)-\(language)-\(dark ? "dark" : "light")", size: CGSize(width: 560, height: height), dark: dark,
                    view: MacLocalWorkspaceSettingsTab(workspace: workspace)
                        .environment(model)
                        .environment(\.locale, Locale(identifier: locale))
                )
            }
        }
    }

    @MainActor
    func testWithFoldersServersAndSkills() async throws {
        var config = config(allowed: ["~/Projects/Leash", "~/Projects/A folder with quite a long name, longer than the window is wide"])
        config.name = "Studio"
        var off = MacLocalMcpServerConfig(id: "docs", name: "docs", transport: "http", url: "http://127.0.0.1:9/mcp")
        off.enabled = false
        config.mcpServers = [try makeServer("files"), MacLocalMcpServerConfig(id: "db", name: "db", command: "no-such-server", args: ["--stdio"]), off]
        config.skillPaths = ["~/.claude/skills"]
        config.disabledSkills = ["release-notes"]
        for (skill, text) in [("review", "Reads a diff and says what is wrong with it."), ("release-notes", "Writes the notes of a release from its commits.")] {
            try write("---\nname: \(skill)\ndescription: \(text)\n---\n", to: home.path + "/.claude/skills/\(skill)/SKILL.md")
        }
        try config.save(home: home)

        let workspace = MacLocalWorkspaceController(home: home, path: path), model = AppModel(persisting: false)
        await workspace.refreshAll()
        XCTAssertEqual(workspace.mcpSummaries.map { $0.error == nil }, [true, false])
        XCTAssertEqual(workspace.discoveredSkills.count, 2)
        model.connection = .connected
        model.workspacePeers = [WorkspacePeerSummary(peerId: config.peerId, name: "Studio", platform: .macos, home: home.path, roots: config.allowedRoots,
                                                     mcpServers: workspace.mcpSummaries, skills: [], online: true)]
        render("filled", height: 1240, workspace, model)
    }

    @MainActor
    func testWithNothingYet() throws {
        var config = MacLocalWorkspaceConfig()
        config.name = "Studio"
        try config.save(home: home)
        render("empty", height: 980, MacLocalWorkspaceController(home: home, path: path), AppModel(persisting: false))
    }
}
