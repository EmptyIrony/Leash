import Foundation
import XCTest
@testable import Leash

@MainActor
final class AttachmentMappingTests: XCTestCase {
    private func ccContext(
        macHome: String = "/Users/tester",
        localHostname: String? = "dev-mac",
        bridgeHostname: String? = "dev-mac.local",
        bridgePlatform: String? = "darwin",
        bridgeHome: String? = "/Users/tester",
        agentHome: String? = "/config"
    ) -> MacAttachmentMapper.HostContext {
        MacAttachmentMapper.HostContext(
            macHome: macHome,
            localHostname: localHostname,
            bridgeHome: bridgeHome,
            bridgeHostname: bridgeHostname,
            bridgePlatform: bridgePlatform,
            agentId: "claude",
            agentHome: agentHome,
            ccMounts: MacAttachmentMapper.HostContext.defaultCCMounts
        )
    }

    private func nativeMacContext(
        agentId: String = "agy",
        macHome: String = "/Users/tester",
        localHostname: String? = "dev-mac",
        bridgeHostname: String? = "dev-mac",
        bridgePlatform: String? = "darwin",
        agentHome: String? = "/Users/tester"
    ) -> MacAttachmentMapper.HostContext {
        MacAttachmentMapper.HostContext(
            macHome: macHome,
            localHostname: localHostname,
            bridgeHome: macHome,
            bridgeHostname: bridgeHostname,
            bridgePlatform: bridgePlatform,
            agentId: agentId,
            agentHome: agentHome,
            ccMounts: MacAttachmentMapper.HostContext.defaultCCMounts
        )
    }

    /// Regression test for pasting a Downloads item (e.g. `~/Downloads/Village_man`, folder or unreadable under
    /// App Sandbox ⌘V) into containerized Claude Code: must map directly to `/config/Downloads/Village_man` without
    /// reading disk or producing a "Couldn't read" error.
    func testDownloadsFolderPasteMapsDirectlyForContainerizedClaudeWithoutReadingDisk() throws {
        let ctx = ccContext()
        let folderWithSlash = URL(fileURLWithPath: "/Users/tester/Downloads/Village_man", isDirectory: true)
        let folderNoSlash = URL(fileURLWithPath: "/Users/tester/Downloads/Village_man", isDirectory: false)

        let r1 = PendingFile.load(.success([folderWithSlash]), hostContext: ctx)
        XCTAssertNil(r1.errorMessage)
        XCTAssertTrue(r1.unreadable.isEmpty)
        XCTAssertEqual(r1.files.count, 1)
        let f1 = try XCTUnwrap(r1.files.first)
        XCTAssertEqual(f1.name, "Village_man")
        XCTAssertEqual(f1.mappedHostPath, "/config/Downloads/Village_man")
        XCTAssertTrue(f1.isDirectory)
        XCTAssertNil(f1.size)

        let link1 = try XCTUnwrap(AppModel.directResourceLink(
            for: folderWithSlash,
            name: f1.name,
            size: f1.size,
            isDirectory: f1.isDirectory,
            context: ctx
        ))
        XCTAssertEqual(link1["type"]?.string, "resource_link")
        XCTAssertEqual(link1["uri"]?.string, "file:///config/Downloads/Village_man")
        XCTAssertEqual(link1["name"]?.string, "Village_man")

        let r2 = PendingFile.load(.success([folderNoSlash]), hostContext: ctx)
        XCTAssertNil(r2.errorMessage)
        XCTAssertEqual(r2.files.first?.mappedHostPath, "/config/Downloads/Village_man")
        XCTAssertEqual(r2.files.first?.name, "Village_man")
    }

    func testDownloadsAndWorkspaceFilesMapForContainerizedClaude() throws {
        let ctx = ccContext()
        let dlFile = URL(fileURLWithPath: "/Users/tester/Downloads/spec.pdf")
        let wsFile = URL(fileURLWithPath: "/Users/tester/workspace/Leash/README.md")
        let dlRoot = URL(fileURLWithPath: "/Users/tester/Downloads")

        let m1 = try XCTUnwrap(MacAttachmentMapper.mapToAgentPath(dlFile, context: ctx))
        XCTAssertEqual(m1.agentPath, "/config/Downloads/spec.pdf")
        XCTAssertEqual(m1.name, "spec.pdf")

        let m2 = try XCTUnwrap(MacAttachmentMapper.mapToAgentPath(wsFile, context: ctx))
        XCTAssertEqual(m2.agentPath, "/config/workspace/Leash/README.md")
        XCTAssertEqual(m2.name, "README.md")

        let m3 = try XCTUnwrap(MacAttachmentMapper.mapToAgentPath(dlRoot, context: ctx))
        XCTAssertEqual(m3.agentPath, "/config/Downloads")
        XCTAssertTrue(m3.isDirectoryHint)
    }

    func testMountPrefixBoundaryDoesNotFalseMatchSiblingFolders() {
        let ctx = ccContext()
        let siblingDownloads = URL(fileURLWithPath: "/Users/tester/Downloads2/a.txt")
        let siblingWorkspace = URL(fileURLWithPath: "/Users/tester/workspace_old/b.txt")

        XCTAssertNil(MacAttachmentMapper.mapToAgentPath(siblingDownloads, context: ctx))
        XCTAssertNil(MacAttachmentMapper.mapToAgentPath(siblingWorkspace, context: ctx))
    }

    func testNativeMacAgentMapsAnyLocalPathDirectly() throws {
        let ctx = nativeMacContext(agentId: "agy")
        let dlFolder = URL(fileURLWithPath: "/Users/tester/Downloads/Village_man", isDirectory: true)
        let desktopFile = URL(fileURLWithPath: "/Users/tester/Desktop/notes.md")

        let r = PendingFile.load(.success([dlFolder, desktopFile]), hostContext: ctx)
        XCTAssertNil(r.errorMessage)
        XCTAssertEqual(r.files.count, 2)
        XCTAssertEqual(r.files[0].mappedHostPath, "/Users/tester/Downloads/Village_man")
        XCTAssertEqual(r.files[1].mappedHostPath, "/Users/tester/Desktop/notes.md")
        XCTAssertEqual(MacAttachmentMapper.compactFolderLabel(for: "/Users/tester/Downloads/Village_man", macHome: "/Users/tester"), "~/Downloads")
        XCTAssertEqual(MacAttachmentMapper.compactFolderLabel(for: "/config/Downloads/Village_man", macHome: "/Users/tester"), "/config/Downloads")

        // Local Antigravity before `ready` populates bridgeHome/agentHome still maps local Mac paths cleanly.
        let preReadyAgy = MacAttachmentMapper.HostContext(
            macHome: "/Users/tester",
            localHostname: "dev-mac",
            bridgeHome: nil,
            bridgeHostname: nil,
            bridgePlatform: nil,
            agentId: "agy",
            agentHome: nil,
            ccMounts: MacAttachmentMapper.HostContext.defaultCCMounts
        )
        let rPre = PendingFile.load(.success([dlFolder]), hostContext: preReadyAgy)
        XCTAssertNil(rPre.errorMessage)
        XCTAssertEqual(rPre.files.first?.mappedHostPath, "/Users/tester/Downloads/Village_man")
    }

    func testUnmountedMacItemsFallbackToUploadOrClearErrorsForContainerizedClaude() throws {
        let fm = FileManager.default
        let tmpDir = fm.temporaryDirectory.appending(path: "leash-attach-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }

        let fileURL = tmpDir.appending(path: "outside.txt")
        try Data("hello".utf8).write(to: fileURL)

        let subDir = tmpDir.appending(path: "OutsideFolder", directoryHint: .isDirectory)
        try fm.createDirectory(at: subDir, withIntermediateDirectories: true)

        let blockedURL = tmpDir.appending(path: "secret.txt")
        try Data("locked".utf8).write(to: blockedURL)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: blockedURL.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: blockedURL.path) }

        let ctx = ccContext()

        // Readable file outside mounts falls back to `.upload(Data)` so it can still be sent via temporary upload.
        let rFile = PendingFile.load(.success([fileURL]), hostContext: ctx)
        XCTAssertNil(rFile.errorMessage)
        XCTAssertEqual(rFile.files.count, 1)
        XCTAssertNil(rFile.files[0].mappedHostPath)
        XCTAssertEqual(rFile.files[0].size, 5)
        if case .upload(let d) = rFile.files[0].source {
            XCTAssertEqual(String(data: d, encoding: .utf8), "hello")
        } else {
            XCTFail("Expected .upload fallback for unmounted readable file")
        }

        // Unmounted folder reports dedicated unmountedDirectories error rather than generic unreadable.
        let rDir = PendingFile.load(.success([subDir]), hostContext: ctx)
        XCTAssertTrue(rDir.files.isEmpty)
        XCTAssertEqual(rDir.unmountedDirectories, ["OutsideFolder"])
        XCTAssertNotNil(rDir.errorMessage)

        // Unreadable (EPERM/EACCES) file outside mounts reports sandboxBlocked error.
        let rBlocked = PendingFile.load(.success([blockedURL]), hostContext: ctx)
        XCTAssertTrue(rBlocked.files.isEmpty)
        XCTAssertEqual(rBlocked.sandboxBlocked, ["secret.txt"])
        XCTAssertNotNil(rBlocked.errorMessage)
    }

    func testRemoteBridgeOrRemoteAgentNeverMapsLocalMacPathsDirectly() throws {
        let dlURL = URL(fileURLWithPath: "/Users/tester/Downloads/Village_man")

        // Remote Linux bridge
        let linuxCtx = ccContext(bridgePlatform: "linux")
        XCTAssertNil(MacAttachmentMapper.mapToAgentPath(dlURL, context: linuxCtx))

        // Different Mac over Tailscale
        let otherMacCtx = nativeMacContext(localHostname: "my-macbook", bridgeHostname: "studio-mac.local")
        XCTAssertNil(MacAttachmentMapper.mapToAgentPath(dlURL, context: otherMacCtx))

        // SSH agent running on a remote Linux host (home != macHome and != /config)
        let sshAgentCtx = nativeMacContext(agentId: "remote-codex", agentHome: "/home/ubuntu")
        XCTAssertNil(MacAttachmentMapper.mapToAgentPath(dlURL, context: sshAgentCtx))
    }

    func testDirectResourceLinkReResolvesWhenSwitchingAgents() throws {
        let dlFolder = URL(fileURLWithPath: "/Users/tester/Downloads/Village_man", isDirectory: true)
        let desktopFile = URL(fileURLWithPath: "/Users/tester/Desktop/notes.txt")

        let agyCtx = nativeMacContext(agentId: "agy")
        let claudeCtx = ccContext()

        let agyLink = try XCTUnwrap(AppModel.directResourceLink(for: dlFolder, name: "Village_man", size: nil, isDirectory: true, context: agyCtx))
        XCTAssertEqual(agyLink["uri"]?.string, "file:///Users/tester/Downloads/Village_man")

        let claudeLink = try XCTUnwrap(AppModel.directResourceLink(for: dlFolder, name: "Village_man", size: nil, isDirectory: true, context: claudeCtx))
        XCTAssertEqual(claudeLink["uri"]?.string, "file:///config/Downloads/Village_man")

        // Desktop file maps for native agy, but returns nil when switched to containerized Claude Code.
        XCTAssertNotNil(AppModel.directResourceLink(for: desktopFile, name: "notes.txt", size: 10, isDirectory: false, context: agyCtx))
        XCTAssertNil(AppModel.directResourceLink(for: desktopFile, name: "notes.txt", size: 10, isDirectory: false, context: claudeCtx))
    }

    func testFileURIEscapingAndTranscriptRoundTrip() throws {
        let original = "/config/Downloads/村民 模型 (v2) #1?test%50.zip"
        let uri = MacAttachmentMapper.fileURI(forPath: original)
        XCTAssertEqual(uri, "file:///config/Downloads/村民%20模型%20%28v2%29%20%231%3Ftest%2550.zip")
        XCTAssertEqual(FileRef.path(fromURI: uri), original)

        let extracted = FileRef.extractLinks("看下这个文件 [@村民 模型 (v2) #1?test%50.zip](\(uri))")
        XCTAssertEqual(extracted.text, "看下这个文件")
        XCTAssertEqual(extracted.refs.count, 1)
        XCTAssertEqual(extracted.refs[0].path, original)
        XCTAssertEqual(extracted.refs[0].name, "村民 模型 (v2) #1?test%50.zip")
    }

    func testFetchedFileCleanupRemovesStaleTempPreviewsAndKeepsFreshOnes() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "leash-temp-clean-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let now = Date()
        let staleDir = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let freshDir = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: staleDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: freshDir, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: staleDir.appending(path: "old.txt"))
        try Data("new".utf8).write(to: freshDir.appending(path: "new.txt"))
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-36 * 3600)], ofItemAtPath: staleDir.path)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-300)], ofItemAtPath: freshDir.path)

        FetchedFile.cleanupStaleTempFiles(in: root, now: now, maxAge: 24 * 3600)

        XCTAssertFalse(fm.fileExists(atPath: staleDir.path))
        XCTAssertTrue(fm.fileExists(atPath: freshDir.path))
    }

    func testLoadForUploadAcceptsPlainNonScopedURLAndPreservesNameAndBytes() throws {
        let fm = FileManager.default
        let tmpDir = fm.temporaryDirectory.appending(path: "leash-upload-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }

        let noteURL = URL(fileURLWithPath: tmpDir.appending(path: "notes.txt").path)
        let photoURL = URL(fileURLWithPath: tmpDir.appending(path: "diagram.png").path)
        let noteBytes = Data("plain file bytes".utf8)
        let photoBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        try noteBytes.write(to: noteURL)
        try photoBytes.write(to: photoURL)

        // Returning false from startAccessingSecurityScopedResource() (as on iOS asCopy: true copies) must succeed
        // and must not call stopAccessingSecurityScopedResource().
        var startCalls = 0
        var stopCalls = 0
        let result = PendingFile.loadForUpload(
            .success([noteURL, photoURL]),
            removeCopies: false,
            startSecurityScope: { _ in startCalls += 1; return false },
            stopSecurityScope: { _ in stopCalls += 1 }
        )
        XCTAssertEqual(startCalls, 2)
        XCTAssertEqual(stopCalls, 0)
        XCTAssertNil(result.errorMessage)
        XCTAssertEqual(result.files.count, 2)
        XCTAssertEqual(result.files[0].name, "notes.txt")
        XCTAssertEqual(result.files[0].size, noteBytes.count)
        XCTAssertEqual(result.files[1].name, "diagram.png")
        XCTAssertEqual(result.files[1].size, photoBytes.count)
        if case .upload(let loadedNote) = result.files[0].source {
            XCTAssertEqual(loadedNote, noteBytes)
        } else {
            XCTFail("Expected .upload source")
        }
        if case .upload(let loadedPhoto) = result.files[1].source {
            XCTAssertEqual(loadedPhoto, photoBytes)
        } else {
            XCTFail("Expected .upload source")
        }
        // Without removeCopies, originals stay on disk until removed explicitly.
        XCTAssertTrue(fm.fileExists(atPath: noteURL.path))
        XCTAssertTrue(fm.fileExists(atPath: photoURL.path))

        PendingFile.removeTemporaryCopies([noteURL, photoURL])
        XCTAssertFalse(fm.fileExists(atPath: noteURL.path))
        XCTAssertFalse(fm.fileExists(atPath: photoURL.path))
    }

    func testLoadForUploadRemovesTemporaryCopyImmediatelyAfterReading() throws {
        let fm = FileManager.default
        let inboxDir = fm.temporaryDirectory.appending(path: "leash-inbox-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: inboxDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: inboxDir) }

        let copyURL = inboxDir.appending(path: "picked.pdf")
        let payload = Data("pdf-copy-content".utf8)
        try payload.write(to: copyURL)

        let result = PendingFile.loadForUpload(.success([copyURL]), removeCopies: true)
        XCTAssertNil(result.errorMessage)
        XCTAssertEqual(result.files.count, 1)
        XCTAssertEqual(result.files[0].name, "picked.pdf")
        if case .upload(let loaded) = result.files[0].source {
            XCTAssertEqual(loaded, payload)
        } else {
            XCTFail("Expected in-memory upload data")
        }
        // Bytes are already in memory, so the temporary copy must be gone immediately.
        XCTAssertFalse(fm.fileExists(atPath: copyURL.path))
    }

    func testLoadForUploadReportsErrorsAndNeverFailsSilently() throws {
        let fm = FileManager.default
        let tmpDir = fm.temporaryDirectory.appending(path: "leash-upload-err-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }

        // 1. Unreadable file (no read permissions) reports error and still cleans up temporary copy.
        let lockedURL = tmpDir.appending(path: "locked.txt")
        try Data("secret".utf8).write(to: lockedURL)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedURL.path)
        let lockedResult = PendingFile.loadForUpload(.success([lockedURL]), removeCopies: true)
        XCTAssertTrue(lockedResult.files.isEmpty)
        XCTAssertEqual(lockedResult.unreadable, ["locked.txt"])
        XCTAssertNotNil(lockedResult.errorMessage)
        XCTAssertFalse(fm.fileExists(atPath: lockedURL.path))

        // 2. Missing file reports unreadable error.
        let missingURL = tmpDir.appending(path: "missing.txt")
        let missingResult = PendingFile.loadForUpload(.success([missingURL]), removeCopies: true)
        XCTAssertTrue(missingResult.files.isEmpty)
        XCTAssertEqual(missingResult.unreadable, ["missing.txt"])
        XCTAssertNotNil(missingResult.errorMessage)

        // 3. Picker-level failure surfaces an error message instead of returning empty silence.
        let pickerError = NSError(domain: "LeashTest", code: 42, userInfo: [NSLocalizedDescriptionKey: "Picker failed"])
        let failedUpload = PendingFile.loadForUpload(.failure(pickerError))
        XCTAssertTrue(failedUpload.files.isEmpty)
        XCTAssertEqual(failedUpload.errorMessage, "Picker failed")

        let failedMac = PendingFile.load(.failure(pickerError), hostContext: nil)
        XCTAssertTrue(failedMac.files.isEmpty)
        XCTAssertEqual(failedMac.errorMessage, "Picker failed")
    }
}
