package dev.leash.personal.desktop.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import dev.leash.personal.core.Issue
import dev.leash.personal.core.Problem
import dev.leash.personal.core.toProblem
import dev.leash.personal.ui.components.ErrorWords
import dev.leash.personal.ui.components.LocalErrorWords
import dev.leash.personal.ui.components.ProvideErrorWords

// A failure in words: Leash's own problems ([Issue]) and the bridge's ([dev.leash.personal.core.protocol.CallProblem]) are
// kinds, worded by :sharedUi's ErrorWords (strings_errors.xml) in the app's language. The desktop has one language per run
// (the system's), so these plain functions read the words the window's theme last provided, for callers outside composition
// (a coroutine's catch block); before the first window composes they fall back to the English that came with each kind.

@Volatile
private var current: ErrorWords? = null

fun desktopErrorText(e: Throwable): String = problemText(e.toProblem())

fun problemText(p: Problem): String = current?.problemText(p) ?: p.message

/** Why the link is down ([dev.leash.personal.core.LinkState.Failed] / Waiting): Leash's words for [issue], else [reason]. */
fun linkText(reason: String, issue: Issue?, detail: String?): String = current?.linkText(reason, issue, detail) ?: reason

/** Provides the shared error wording (LocalErrorWords, LocalErrorText) and makes it the one the plain functions above use. */
@Composable
fun ProvideDesktopErrorWords(content: @Composable () -> Unit) {
    ProvideErrorWords {
        val words = LocalErrorWords.current
        // set during composition, so text composed in this pass already reads this language
        remember(words) { current = words; words }
        content()
    }
}
