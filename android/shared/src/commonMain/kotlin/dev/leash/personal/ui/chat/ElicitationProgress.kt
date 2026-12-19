package dev.leash.personal.ui.chat

import dev.leash.personal.core.bool
import dev.leash.personal.core.string

/**
 * How many of [spec]'s questions have an answer so far (ios ElicitationAnswers.answeredCount): a pick, typed text, a
 * switched-on toggle or an "Other" reply. The desktop's question tray shows it as "2/3 answered".
 */
fun ElicitationAnswers.answeredCount(spec: ElicitationSpec): Int = spec.questions.count { q ->
    val own = values[q.name]
    val picked = multi[q.name].orEmpty().isNotEmpty()
    val typed = own != null && (own.string?.isNotEmpty() ?: (own.bool != null || own.toString().isNotEmpty()))
    val custom = spec.custom(q)?.let { !values[it.name].string.isNullOrEmpty() } ?: false
    picked || typed || custom
}
