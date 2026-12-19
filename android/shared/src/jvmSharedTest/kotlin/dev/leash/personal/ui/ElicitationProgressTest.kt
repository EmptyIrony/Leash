package dev.leash.personal.ui

import dev.leash.personal.core.j
import dev.leash.personal.ui.chat.ElicitationAnswers
import dev.leash.personal.ui.chat.ElicitationSpec
import dev.leash.personal.ui.chat.answeredCount
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Test

class ElicitationProgressTest {
    private val spec = ElicitationSpec.of(j(mapOf(
        "message" to "A few questions",
        "requestedSchema" to mapOf(
            "type" to "object",
            "required" to listOf("question_0"),
            "properties" to mapOf(
                "question_0" to mapOf("type" to "string", "title" to "Database", "oneOf" to listOf(mapOf("const" to "pg", "title" to "pg"), mapOf("const" to "sqlite", "title" to "sqlite"))),
                "question_0_custom" to mapOf("type" to "string", "title" to "Other"),
                "question_1" to mapOf("type" to "string", "title" to "Notes"),
                "question_2" to mapOf("type" to "boolean", "title" to "Run tests"),
            ),
        ),
    )))

    @Test fun countsEachAnsweredQuestionOnce() {
        assertEquals(3, spec.questions.size)
        assertEquals(0, ElicitationAnswers().answeredCount(spec))
        val q0 = spec.questions.first { it.name == "question_0" }
        var a = ElicitationAnswers().with("question_0_custom", JsonPrimitive("mongo"))
        assertEquals(1, a.answeredCount(spec))
        a = a.with("question_1", JsonPrimitive(""))
        assertEquals(1, a.answeredCount(spec))
        a = a.with("question_1", JsonPrimitive("be careful")).with("question_2", JsonPrimitive(false))
        assertEquals(3, a.answeredCount(spec))
        assertEquals(q0.name, "question_0")
    }
}
