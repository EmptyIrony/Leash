package dev.leash.personal.desktop.ui

import dev.leash.personal.core.Issue
import dev.leash.personal.core.Problem
import dev.leash.personal.core.toProblem

/**
 * A failure in words, for [dev.leash.personal.ui.components.LocalErrorText]. Leash's own problems ([Issue]) and the bridge's
 * ([dev.leash.personal.core.protocol.CallProblem]) are kinds to be worded per language; that wording lives only in the Android
 * app's resources today (android/app text/CoreText.kt), so until it moves to :sharedUi this shows the English message that
 * comes with each kind.
 */
fun desktopErrorText(e: Throwable): String = problemText(e.toProblem())

fun problemText(p: Problem): String = p.message

/** Why the link is down ([dev.leash.personal.core.LinkState.Failed] / Waiting): the reason that came with it, as [problemText]. */
@Suppress("UNUSED_PARAMETER")
fun linkText(reason: String, issue: Issue?, detail: String?): String = reason
