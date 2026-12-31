package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.protocol.WorkspaceBashArgs
import dev.leash.personal.core.protocol.WorkspaceCommandArgs
import dev.leash.personal.core.protocol.WorkspaceEditArgs
import dev.leash.personal.core.protocol.WorkspaceGlobArgs
import dev.leash.personal.core.protocol.WorkspaceGrepArgs
import dev.leash.personal.core.protocol.WorkspaceGrepMode
import dev.leash.personal.core.protocol.WorkspaceReadArgs
import dev.leash.personal.core.protocol.WorkspaceToolKind
import dev.leash.personal.core.protocol.WorkspaceToolPayload
import dev.leash.personal.core.protocol.WorkspaceWriteArgs
import dev.leash.personal.core.protocol.toProtocolJson

/** The tool calls the bridge sends, with its defaults. */
internal object ToolCalls {
    fun readArgs(path: String, offset: Long = 1, limit: Long = 2000, maxBytes: Long = 100_000) =
        WorkspaceReadArgs(filePath = path, offset = offset, limit = limit, maxBytes = maxBytes)

    fun globArgs(pattern: String, path: String? = null, limit: Long = 100) = WorkspaceGlobArgs(pattern = pattern, path = path, limit = limit)

    fun grepArgs(
        pattern: String, path: String? = null, globs: List<String> = emptyList(), mode: WorkspaceGrepMode = WorkspaceGrepMode.Content, ignoreCase: Boolean = false,
        multiline: Boolean = false, onlyMatching: Boolean = false, before: Long = 0, after: Long = 0, skip: Long = 0, limit: Long = 250, maxBytes: Long = 100_000,
    ) = WorkspaceGrepArgs(pattern, path, globs, mode, ignoreCase, multiline, onlyMatching, before, after, skip, limit, maxBytes)

    fun bashArgs(command: String, timeoutMs: Long = 120_000, maxBytes: Long = 30_000, background: Boolean = false) =
        WorkspaceBashArgs(command = command, timeoutMs = timeoutMs, maxBytes = maxBytes, background = background)

    fun commandArgs(id: String, waitMs: Long = 0, maxBytes: Long = 8000) = WorkspaceCommandArgs(id = id, waitMs = waitMs, maxBytes = maxBytes)

    fun read(path: String): String = json(WorkspaceToolPayload(WorkspaceToolKind.Read, read = readArgs(path)))
    fun write(path: String, content: String): String = json(WorkspaceToolPayload(WorkspaceToolKind.Write, write = WorkspaceWriteArgs(path, content)))
    fun edit(path: String, old: String, new: String, all: Boolean = false): String = json(WorkspaceToolPayload(WorkspaceToolKind.Edit, edit = WorkspaceEditArgs(path, old, new, all)))
    fun bash(command: String): String = json(WorkspaceToolPayload(WorkspaceToolKind.Bash, bash = bashArgs(command)))

    fun readIn(conversation: String, path: String): String = json(WorkspaceToolPayload(WorkspaceToolKind.Read, read = readArgs(path), conversation = conversation))
    fun background(conversation: String, command: String): String =
        json(WorkspaceToolPayload(WorkspaceToolKind.Bash, bash = bashArgs(command, background = true), conversation = conversation))
    fun output(conversation: String, id: String, waitMs: Long): String =
        json(WorkspaceToolPayload(WorkspaceToolKind.CommandOutput, command = commandArgs(id, waitMs), conversation = conversation))

    private fun json(payload: WorkspaceToolPayload): String = payload.toProtocolJson().toString()
}
