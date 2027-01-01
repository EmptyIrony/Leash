package dev.leash.personal.desktop.translation

/**
 * Words of the trade that stay English inside a Chinese sentence. In are those the en-zh model gets wrong ("socket" as a wall socket)
 * and those Chinese developers say in English; words it translates well (function, branch, merge, thread pool, snapshot) are not.
 */
internal object DeveloperTerms {
    /** With their plurals. */
    private const val NOUNS = """
        race condition, data race, deadlock, mutex, coroutine, goroutine, stack trace, core dump, segfault, socket, socket pool,
        websocket, webhook, payload, header, endpoint, nonce, checksum, rate limit, rate limiter, cron job, access token,
        refresh token, session, schema, shard, foreign key, transaction, rollout, outbox, pull request, merge commit, hotfix,
        worktree, monorepo, pre-commit hook, callback, reducer, lambda, source map, bundler, polyfill, linter, lockfile,
        service worker, viewport, layout shift, first paint, dropped frame, popover, modal, toast, spinner, gutter, caret,
        splash screen, accent color, slug, locale, stub, fixture, smoke test, happy path, corner case, teardown, struct, singleton,
        wrapper, macro, regex, serializer, deserializer, mutation, invariant, no-op, caller, callee, call site, backtick,
        curly brace, glob, subagent, pipeline, artifact, feature flag, dry run, breaking change, workaround, watchdog, cold start,
        cache hit, cache miss, wire format, state machine, source of truth, monkey patch
    """

    /** Exactly as they stand. */
    private const val FIXED = """
        backpressure, polling, upstream, detached HEAD, memoization, hydration, virtual DOM, flexbox, z-index, tree shaking,
        lazy loading, padding, generics, off-by-one, async, idempotent, flaky, whitespace, camel case, snake case, stdin, stdout,
        stderr, classpath, staging, exponential backoff, backoff, jitter
    """

    /** Verbs, with -s, -ed and -ing; most are nouns too. */
    private const val VERBS = """
        debounce, throttle, rebase, cherry-pick, stash, diff, mock, memoize, lazy load, unmount, reflow, repaint, force-push
    """

    /** Words that also have an everyday meaning: a pattern that must hold before the word, or must not follow it. */
    private class Guarded(val forms: String, val before: String? = null, val after: String? = null)

    private const val ONE = "a|the|this|each|every|another|new|same|the (?:first|last|next)"
    private const val COUNTED = "$ONE|these|those|two|three|four|five|\\d+|last|previous|recent|earlier|following|new|few|several|many|more|merge"
    private val GUARDED = listOf(
        Guarded("token, tokens", after = "of|gesture|effort|amount|gift"),
        Guarded("commit, commits", before = COUNTED),
        Guarded("commit, commits, committed, committing", after = "to(?! (?:main|master|git|the (?:branch|repo|repository|index)))|myself|ourselves|suicide|murder|crimes?|fraud"),
        Guarded("hook, hooks", after = "up|into|onto|it|them|the|a|this"),
        Guarded("prop, props", after = "up"),
        Guarded("fork, forks, forked, forking", after = "in the road|out"),
        Guarded("promise, promises", before = "$ONE|that|returned|pending|rejected|unhandled|resolved|async", after = "of|that|to|made|(?:is|was) to"),
        Guarded("closure, closures", before = "$ONE|stale|inner|outer|nested|escaping|two|these", after = "of"),
        Guarded("await", before = "an|the|missing|without|forgotten|extra|every|each"),
        Guarded("build, builds", before = "$ONE|failed|broken|clean|full|debug|release|production|nightly|incremental|local|CI", after = "on|upon|up|the|a"),
        Guarded("prompt", before = "$ONE|that|my|system|user|initial|whole|full|long|longer|short|empty", after = "reply|response|answer|action|attention|the|them|users?"),
        Guarded("prompts", before = "$ONE|system|two|these|long|longer|short"),
        Guarded("race, races", before = "$ONE|possible|potential|two|these", after = "to|against|car|track"),
    )

    private val pattern: Regex by lazy {
        val words = ArrayList<Pair<String, String>>() // a term and its pattern
        fun put(form: String, guard: Guarded? = null) {
            val word = form.split(' ', '-').joinToString("[ -]") { Regex.escape(it) }
            words += form to guard?.before?.let { "(?<=\\b(?:$it) )" }.orEmpty() + word + guard?.after?.let { "(?! (?:$it)\\b)" }.orEmpty()
        }
        list(NOUNS).forEach { put(it); put(plural(it)) }
        list(FIXED).forEach { put(it) }
        list(VERBS).forEach { verb -> forms(verb).forEach { put(it) } }
        GUARDED.forEach { guard -> list(guard.forms).forEach { put(it, guard) } }
        // whole words only, and none inside a path, an identifier or a call
        words.sortedByDescending { it.first.length }.joinToString(
            "|", """(?<![\p{L}\p{N}_./\\@#$-])(?:""", """)(?![\p{L}\p{N}_/\\(-]|[.:][\p{L}\p{N}_])""",
        ) { it.second }.toRegex(RegexOption.IGNORE_CASE)
    }

    private fun list(words: String) = words.split(',').map { it.trim() }

    private fun plural(noun: String) = when {
        noun.endsWith("x") || noun.endsWith("ch") || noun.endsWith("s") -> noun + "es"
        noun.endsWith("y") && noun[noun.length - 2] !in "aeiou" -> noun.dropLast(1) + "ies"
        else -> noun + "s"
    }

    private fun forms(verb: String): List<String> {
        val stem = verb.removeSuffix("e")
        return listOf(verb, if (verb.endsWith("sh")) verb + "es" else verb + "s", stem + "ed", stem + "ing")
    }

    /** Where terms stand in [text], in order, the longest where several begin. */
    fun find(text: String): List<IntRange> = pattern.findAll(text).map { it.range }.toList()
}