package dev.leash.personal.desktop.workspace

import java.io.File
import java.nio.file.Files
import java.nio.file.Path
import java.util.concurrent.TimeUnit
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/**
 * Runs Leash's project task git worktree operations (`create`, `status`, `merge`, `remove`) locally on this desktop
 * computer, matching the exact JSON contract and safety invariants of `bridge/remote/helper.mjs`.
 */
internal class DesktopLocalWorktree(
    private val baseDir: File = defaultBaseDir(),
    /** A command that still runs in a folder. */
    private val runningIn: (Path) -> String? = { null },
) {
    companion object {
        private const val GIT_TIMEOUT_MS = 120_000L
        private val ID_RE = Regex("^[\\w-]+$")
        private val BRANCH_RE = Regex("^[\\w][\\w./-]*$")
        private val IS_WIN = System.getProperty("os.name").orEmpty().lowercase().contains("win")

        fun defaultBaseDir(): File = File(System.getProperty("user.home"), ".leash/worktrees")
    }

    /**
     * True when `dir` is, or lies in, one of Leash's worktrees (`<base>/<project>/<task>`) whose repository is in one of
     * `roots` or is the one a root belongs to.
     */
    fun belongs(dir: Path, roots: List<Path>): Boolean {
        val base = realPath(baseDir)
        if (roots.isEmpty() || !dir.startsWith(base)) return false
        val rel = base.relativize(dir)
        if (rel.nameCount < 2 || !ID_RE.matches(rel.getName(0).toString()) || !ID_RE.matches(rel.getName(1).toString())) return false
        val shared = linkedGitFolder(base.resolve(rel.subpath(0, 2))) ?: return false
        return roots.any { shared.startsWith(it) || sharedGitFolder(it) == shared }
    }

    /** The `.git` folder that all worktrees of the repository around `dir` share; null outside of one. Read from disk, git is not run. */
    fun sharedGitFolder(dir: Path): Path? {
        val top = generateSequence(dir) { it.parent }.firstOrNull { Files.exists(it.resolve(".git")) } ?: return null
        return linkedGitFolder(top) ?: ownGitFolder(top)
    }

    /** For a worktree that `git worktree add` made: the `.git` folder of its repository. */
    private fun linkedGitFolder(top: Path): Path? = runCatching {
        val own = ownGitFolder(top) ?: return@runCatching null
        val common = own.resolve("commondir")
        if (!Files.isRegularFile(common)) return@runCatching null
        // The repository knows its worktrees: a `.git` file somebody wrote by hand does not make a folder one of them.
        val back = own.resolve(Files.readString(own.resolve("gitdir")).trim()).toRealPath()
        if (back != top.resolve(".git").toRealPath()) return@runCatching null
        own.resolve(Files.readString(common).trim()).toRealPath()
    }.getOrNull()

    /** What `.git` in `top` is or, being a file, points to. */
    private fun ownGitFolder(top: Path): Path? = runCatching {
        val dotGit = top.resolve(".git")
        if (Files.isDirectory(dotGit)) return@runCatching dotGit.toRealPath()
        val line = Files.readString(dotGit).lineSequence().first()
        if (!line.startsWith("gitdir:")) return@runCatching null
        top.resolve(line.removePrefix("gitdir:").trim()).toRealPath()
    }.getOrNull()

    fun execute(payload: JsonObject, roots: DesktopLocalRoots): String {
        val op = (payload["op"] as? JsonPrimitive)?.content?.trim().orEmpty()
        val args = (payload["args"] as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.content } ?: emptyList()
        val out: JsonObject = when (op) {
            "create" -> {
                val cwd = args.getOrNull(0) ?: error("missing cwd")
                val project = args.getOrNull(1) ?: error("missing project id")
                val task = args.getOrNull(2) ?: error("missing task id")
                val branch = args.getOrNull(3) ?: error("missing branch")
                val validCwd = roots.validated(cwd)
                create(validCwd.toFile(), project, task, branch)
            }
            "status" -> {
                val path = args.getOrNull(0) ?: error("missing path")
                val base = args.getOrNull(1)
                val baseHead = args.getOrNull(2)
                val dir = File(DesktopLocalWorkspaceConfig.expandHome(path))
                // One that is gone is reported as gone; one that is there has to be the user's.
                status(if (dir.isDirectory) roots.validated(path).toFile() else dir, base, baseHead)
            }
            "merge" -> {
                val root = args.getOrNull(0) ?: error("missing root")
                val wtPath = args.getOrNull(1) ?: error("missing worktree path")
                val branch = args.getOrNull(2) ?: error("missing branch")
                val validRoot = roots.validatedRepository(root)
                merge(validRoot.toFile(), File(DesktopLocalWorkspaceConfig.expandHome(wtPath)), branch)
            }
            "remove" -> {
                val root = args.getOrNull(0) ?: error("missing root")
                val wtPath = args.getOrNull(1) ?: error("missing worktree path")
                val branch = args.getOrNull(2).orEmpty()
                val base = args.getOrNull(3).orEmpty()
                val baseHead = args.getOrNull(4).orEmpty()
                val force = args.getOrNull(5) == "force"
                val validRoot = roots.validatedRepository(root)
                remove(validRoot.toFile(), File(DesktopLocalWorkspaceConfig.expandHome(wtPath)), branch, base, baseHead, force)
            }
            else -> error("unknown worktree op: $op")
        }
        return out.toString()
    }

    internal fun create(cwd: File, project: String, task: String, branch: String): JsonObject {
        if (!ID_RE.matches(project) || !ID_RE.matches(task)) error("bad id")
        if (!BRANCH_RE.matches(branch)) error("bad branch")
        val rootPath = gitOut(cwd, listOf("rev-parse", "--show-toplevel"))
            ?: return buildJsonObject { put("supported", false); put("reason", "not_git") }
        val root = File(rootPath)
        val baseHead = gitOut(root, listOf("rev-parse", "--verify", "HEAD"))
            ?: return buildJsonObject { put("supported", false); put("reason", "no_commits") }
        val base = gitOut(root, listOf("symbolic-ref", "--short", "-q", "HEAD"))?.takeIf { it.isNotEmpty() } ?: baseHead
        val dest = File(File(baseDir, project), task)
        if (dest.exists()) {
            return buildJsonObject {
                put("supported", false)
                put("reason", "failed")
                put("message", "${dest.path} exists already")
            }
        }
        dest.parentFile?.mkdirs()
        var name = branch
        var suffix = 2
        while (gitOk(root, listOf("show-ref", "--verify", "--quiet", "refs/heads/$name"))) {
            name = "$branch-$suffix"
            suffix++
        }
        val addRes = runGit(root, listOf("worktree", "add", "-b", name, dest.absolutePath, baseHead))
        if (addRes.exitCode != 0) {
            return buildJsonObject {
                put("supported", false)
                put("reason", "failed")
                put("message", addRes.combined().take(400))
            }
        }
        val realRoot = realPath(root)
        val realCwd = realPath(cwd)
        val destReal = realPath(dest)
        val sub = if (realCwd.startsWith(realRoot) && realCwd != realRoot) {
            val rel = realRoot.relativize(realCwd)
            val candidate = destReal.resolve(rel).toFile()
            if (candidate.exists()) candidate.absolutePath else destReal.toString()
        } else {
            destReal.toString()
        }
        val dirty = isDirty(root)
        return buildJsonObject {
            put("supported", true)
            put("root", realRoot.toString())
            put("path", destReal.toString())
            put("cwd", sub)
            put("branch", name)
            put("base", base)
            put("baseHead", baseHead)
            put("dirty", dirty)
        }
    }

    internal fun status(dir: File, base: String?, baseHead: String?): JsonObject {
        val head = if (dir.isDirectory) gitOut(dir, listOf("rev-parse", "--verify", "HEAD")) else null
        if (head.isNullOrEmpty()) return buildJsonObject { put("exists", false) }
        val bases = listOfNotNull(base?.takeIf { it.isNotEmpty() }, baseHead?.takeIf { it.isNotEmpty() })
        val n = aheadCount(dir, "HEAD", bases) ?: 0
        val commits = if (n > 0 && bases.isNotEmpty()) {
            val against = if (gitOk(dir, listOf("rev-parse", "--verify", "--quiet", "${bases[0]}^{commit}"))) bases[0] else bases.last()
            gitOut(dir, listOf("log", "-50", "--format=%H %s", "HEAD", "--not", against, "--"))
                .orEmpty()
                .lineSequence()
                .filter { it.isNotBlank() }
                .map { line ->
                    val sp = line.indexOf(' ')
                    val hash = if (sp > 0) line.substring(0, sp) else line
                    val subj = if (sp > 0) line.substring(sp + 1).take(200) else ""
                    hash to subj
                }
                .toList()
        } else {
            emptyList()
        }
        val subject = gitOut(dir, listOf("log", "-1", "--format=%s")).orEmpty().take(200)
        val branch = gitOut(dir, listOf("symbolic-ref", "--short", "-q", "HEAD")).orEmpty()
        return buildJsonObject {
            put("exists", true)
            put("head", head)
            put("subject", subject)
            put("branch", branch)
            put("ahead", n)
            put("dirty", isDirty(dir))
            put("commits", buildJsonArray {
                for ((h, s) in commits) {
                    add(buildJsonObject {
                        put("hash", h)
                        put("subject", s)
                    })
                }
            })
        }
    }

    internal fun merge(root: File, wtDir: File, branch: String): JsonObject {
        val dir = verifyOwnWorktree(root, wtDir)
        busy(dir, "merged")?.let { return it }
        val head = gitOut(dir, listOf("rev-parse", "--verify", "HEAD"))
            ?: return buildJsonObject { put("merged", false); put("reason", "failed"); put("message", "the worktree has no commit") }
        if (isDirty(dir)) return buildJsonObject { put("merged", false); put("reason", "dirty") }
        val into = gitOut(root, listOf("symbolic-ref", "--short", "-q", "HEAD")).orEmpty()
        if (!gitOk(root, listOf("merge-base", "--is-ancestor", head, "HEAD"))) {
            val busy = gitOpUnderWay(root)
            if (busy != null) {
                return buildJsonObject {
                    put("merged", false)
                    put("reason", "conflict")
                    put("message", "the folder is in the middle of something else ($busy)")
                }
            }
            val treeCheck = runGit(root, listOf("merge-tree", "--write-tree", "HEAD", head))
            if (treeCheck.exitCode == 1) {
                return buildJsonObject { put("merged", false); put("reason", "conflict"); put("message", "the branches conflict") }
            }
            val mergeRes = runGit(root, listOf("-c", "merge.autostash=false", "merge", "--no-ff", "--no-edit", "-m", "Merge branch '$branch'", head))
            if (mergeRes.exitCode != 0) {
                if (gitOpUnderWay(root) != null) runGit(root, listOf("merge", "--abort"))
                val msg = mergeRes.combined().take(400)
                val reason = if (msg.contains("conflict", ignoreCase = true) || msg.contains("overwritten", ignoreCase = true)) "conflict" else "failed"
                return buildJsonObject { put("merged", false); put("reason", reason); put("message", msg) }
            }
        }
        // once more: a command may have started there meanwhile
        val dropped = runningIn(dir.toPath())?.let { false to "a command still runs in it: ${oneLine(it)}" } ?: dropWorktree(root, dir, branch, force = false)
        val newHead = gitOut(root, listOf("rev-parse", "--verify", "HEAD")).orEmpty()
        return buildJsonObject {
            put("merged", true)
            put("into", into)
            put("head", newHead)
            put("removed", dropped.first)
            dropped.second?.let { put("message", it) }
        }
    }

    internal fun remove(root: File, wtDir: File, branch: String, base: String, baseHead: String, force: Boolean): JsonObject {
        val dir = verifyOwnWorktree(root, wtDir)
        busy(dir, "removed")?.let { return it }
        val exists = dir.exists()
        val dirty = exists && isDirty(dir)
        val ref = "refs/heads/$branch"
        val hasBranch = branch.isNotEmpty() && gitOk(root, listOf("show-ref", "--verify", "--quiet", ref))
        val tips = buildList {
            if (hasBranch) add(ref)
            if (exists) gitOut(dir, listOf("rev-parse", "--verify", "HEAD"))?.let { add(it) }
        }
        var ahead = 0
        val bases = listOf(base, baseHead).filter { it.isNotEmpty() }
        for (tip in tips) {
            val n = aheadCount(root, tip, bases) ?: 1
            if (n > ahead) ahead = n
        }
        if ((dirty || ahead > 0) && !force) {
            return buildJsonObject {
                put("removed", false)
                put("reason", "unmerged")
                put("ahead", ahead)
                put("dirty", dirty)
            }
        }
        busy(dir, "removed")?.let { return it }
        val (removed, msg) = dropWorktree(root, dir, "", force = dirty || force)
        val branchGone = removed && hasBranch && gitOk(root, listOf("branch", "-D", "--", branch))
        return buildJsonObject {
            put("removed", removed)
            put("branchGone", branchGone)
            msg?.let { put("message", it) }
        }
    }

    /** The refusal while a command in the background still writes to the worktree, whether or not work may be lost. */
    private fun busy(dir: File, what: String): JsonObject? = runningIn(dir.toPath())?.let { command ->
        buildJsonObject { put(what, false); put("reason", "busy"); put("message", oneLine(command)) }
    }

    private fun oneLine(command: String) = command.lineSequence().joinToString(" ").take(200)

    private fun verifyOwnWorktree(root: File, wtDir: File): File {
        val base = realPath(baseDir)
        val dir = realPath(wtDir)
        if (!dir.startsWith(base)) error("not a worktree of a project: $dir")
        val rel = base.relativize(dir)
        if (rel.nameCount != 2 || !ID_RE.matches(rel.getName(0).toString()) || !ID_RE.matches(rel.getName(1).toString())) {
            error("not a worktree of a project: $dir")
        }
        val list = gitOut(root, listOf("worktree", "list", "--porcelain")).orEmpty()
        val targetNorm = normCompare(dir.toString())
        val found = list.lineSequence().any { line ->
            line.startsWith("worktree ") && normCompare(realPath(File(line.removePrefix("worktree ").trim())).toString()) == targetNorm
        }
        if (!found) error("this repository has no worktree $dir")
        return dir.toFile()
    }

    private fun dropWorktree(root: File, dir: File, branch: String, force: Boolean): Pair<Boolean, String?> {
        val args = buildList {
            add("worktree"); add("remove")
            if (force) add("--force")
            add(dir.absolutePath)
        }
        val res = runGit(root, args)
        if (res.exitCode != 0) return false to res.combined().take(400)
        if (branch.isNotEmpty()) {
            gitOk(root, listOf("branch", if (force) "-D" else "-d", "--", branch))
        }
        runCatching {
            val parent = dir.parentFile
            if (parent != null && parent.isDirectory && parent.list().isNullOrEmpty()) parent.delete()
        }
        return true to null
    }

    private fun gitOpUnderWay(root: File): String? {
        for (marker in listOf("MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-merge", "rebase-apply")) {
            val p = gitOut(root, listOf("rev-parse", "--git-path", marker)) ?: continue
            val f = File(p).let { if (it.isAbsolute) it else File(root, p) }
            if (f.exists()) return marker
        }
        return null
    }

    private fun aheadCount(cwd: File, tip: String, bases: List<String>): Int? {
        for (b in bases) {
            val out = gitOut(cwd, listOf("rev-list", "--count", tip, "--not", b, "--"))?.toIntOrNull()
            if (out != null) return out
        }
        return null
    }

    private fun isDirty(dir: File): Boolean = gitOut(dir, listOf("status", "--porcelain")).orEmpty().isNotEmpty()
    private fun gitOk(cwd: File, args: List<String>): Boolean = runGit(cwd, args).exitCode == 0
    private fun gitOut(cwd: File, args: List<String>): String? {
        val r = runGit(cwd, args)
        return if (r.exitCode == 0) r.stdout.trim() else null
    }

    private data class GitResult(val exitCode: Int, val stdout: String, val stderr: String) {
        fun combined(): String = listOf(stdout.trim(), stderr.trim()).filter { it.isNotEmpty() }.joinToString("\n")
    }

    private fun runGit(cwd: File, args: List<String>): GitResult {
        val pb = DesktopLocalProcess.builder(listOf("git") + args).directory(cwd)
        pb.environment()["LC_ALL"] = "C"
        pb.environment()["GIT_TERMINAL_PROMPT"] = "0"
        pb.environment()["GIT_EDITOR"] = "true"
        val proc = pb.start()
        val outBuf = StringBuilder()
        val errBuf = StringBuilder()
        val tOut = Thread { proc.inputStream.bufferedReader(Charsets.UTF_8).use { outBuf.append(it.readText()) } }.apply { isDaemon = true; start() }
        val tErr = Thread { proc.errorStream.bufferedReader(Charsets.UTF_8).use { errBuf.append(it.readText()) } }.apply { isDaemon = true; start() }
        val ok = proc.waitFor(GIT_TIMEOUT_MS, TimeUnit.MILLISECONDS)
        if (!ok) {
            runCatching { proc.destroyForcibly() }
            return GitResult(-1, outBuf.toString(), "git timed out")
        }
        tOut.join(2000)
        tErr.join(2000)
        return GitResult(proc.exitValue(), outBuf.toString(), errBuf.toString())
    }

    private fun realPath(f: File): Path = runCatching { f.toPath().toRealPath() }.getOrElse { f.toPath().toAbsolutePath().normalize() }
    private fun normCompare(p: String): String = if (IS_WIN) p.replace('/', '\\').lowercase() else p
}
