package dev.leash.personal.core

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class ThoughtTranslatorTest {
    private class FakeBackend(
        var availability: TranslationAvailability = TranslationAvailability.DownloadRequired,
    ) : ThoughtTranslationBackend {
        val downloadedTargets = mutableListOf<String>()
        val translatedSegments = mutableListOf<String>()

        override suspend fun isModelDownloaded(targetLanguage: String): TranslationAvailability = availability

        override suspend fun downloadModel(targetLanguage: String) {
            downloadedTargets += targetLanguage
            availability = TranslationAvailability.Installed
        }

        override suspend fun translate(text: String, targetLanguage: String): String {
            translatedSegments += text
            return "[$targetLanguage] $text"
        }
    }

    @Test
    fun targetLanguageResolvesDeviceLocaleAndFallsBackToChinese() {
        assertEquals("ja", ThoughtTranslatorText.resolveTargetLanguage("", "ja"))
        assertEquals("zh", ThoughtTranslatorText.resolveTargetLanguage("", "en-US"))
        assertEquals("fr", ThoughtTranslatorText.resolveTargetLanguage("fr", "en-US"))
        assertEquals("zh", ThoughtTranslatorText.resolveTargetLanguage("unsupported", "en"))
    }

    @Test
    fun languageHeuristicSkipsInlineCodeAndAlreadyLocalizedText() {
        assertTrue(ThoughtTranslatorText.needsTranslationFromEnglish("Inspecting the build configuration now.", "zh"))
        assertFalse(ThoughtTranslatorText.needsTranslationFromEnglish("正在检查 `AppModel.kt` 中的构建配置。", "zh"))
        assertFalse(ThoughtTranslatorText.needsTranslationFromEnglish("`FooBarBazQux`", "zh"))
        assertFalse(ThoughtTranslatorText.needsTranslationFromEnglish("ok", "zh"))
    }

    @Test
    fun completedParagraphPrefixRespectsCodeFences() {
        assertNull(ThoughtTranslatorText.completedParagraphPrefix("Single paragraph without break"))
        assertEquals(
            "First paragraph.",
            ThoughtTranslatorText.completedParagraphPrefix("First paragraph.\n\nSecond paragraph streaming"),
        )
        assertNull(
            ThoughtTranslatorText.completedParagraphPrefix("```kotlin\nval a = 1\n\nval b = 2\n```"),
        )
        assertEquals(
            "```kotlin\nval a = 1\n\nval b = 2\n```",
            ThoughtTranslatorText.completedParagraphPrefix("```kotlin\nval a = 1\n\nval b = 2\n```\n\nNext paragraph"),
        )
        val nested = "````text\n```powershell\n# comment\n\nWrite-Host hi\n```\n\nstill inside"
        assertNull(ThoughtTranslatorText.completedParagraphPrefix(nested))
        assertEquals(
            "$nested\n````",
            ThoughtTranslatorText.completedParagraphPrefix("$nested\n````\n\nAfter outer fence"),
        )
        assertNull(ThoughtTranslatorText.completedParagraphPrefix("~~~sh\necho a\n\necho b\n~~~"))
        assertEquals(
            "~~~sh\necho a\n\necho b\n~~~~",
            ThoughtTranslatorText.completedParagraphPrefix("~~~sh\necho a\n\necho b\n~~~~\n\nAfter tilde"),
        )
        assertEquals(
            "```inline```",
            ThoughtTranslatorText.completedParagraphPrefix("```inline```\n\nNext paragraph"),
        )
    }

    @Test
    fun preservesNestedAndTildeFencesDuringTranslation() = runTest {
        val src = listOf(
            "Inspecting the PowerShell wrapper script now.",
            "````text",
            "```powershell",
            "# Checking deployment status in the script.",
            "Write-Host \"hello`nworld\"",
            "```",
            "This line is still inside the outer fence.",
            "````",
            "~~~sh",
            "# Another English comment inside tilde fence.",
            "~~~",
            "```inline``` is kept as normal prose.",
            "Finished checking the output now.",
        ).joinToString("\n")
        val cache = mutableMapOf<String, String>()
        val out = ThoughtTranslatorText.translatePreservingStructure(
            source = src,
            targetLang = "zh",
            lookupLine = { cache[it] },
            storeLine = { k, v -> cache[k] = v },
            translateSegment = { seg -> "ZH:$seg" },
        )
        val lines = out.split('\n')
        assertEquals("ZH:Inspecting the PowerShell wrapper script now.", lines[0])
        assertEquals("````text", lines[1])
        assertEquals("```powershell", lines[2])
        assertEquals("# Checking deployment status in the script.", lines[3])
        assertEquals("Write-Host \"hello`nworld\"", lines[4])
        assertEquals("```", lines[5])
        assertEquals("This line is still inside the outer fence.", lines[6])
        assertEquals("````", lines[7])
        assertEquals("~~~sh", lines[8])
        assertEquals("# Another English comment inside tilde fence.", lines[9])
        assertEquals("~~~", lines[10])
        assertTrue(lines[11].startsWith("ZH:"))
        assertEquals("ZH:Finished checking the output now.", lines[12])
    }

    @Test
    fun preservesMarkdownFencesBoldHeadersListsAndInlineCode() = runTest {
        val src = """
            **Inspecting tests**
            - Checking `ChatStore.kt` for race conditions.
            ```kotlin
            val keepOriginal = true
            ```
            1. Running verification suite.
        """.trimIndent()
        val cache = mutableMapOf<String, String>()
        val out = ThoughtTranslatorText.translatePreservingStructure(
            source = src,
            targetLang = "zh",
            lookupLine = { cache[it] },
            storeLine = { k, v -> cache[k] = v },
            translateSegment = { seg -> "ZH:$seg" },
        )
        val lines = out.split('\n')
        assertEquals("**ZH:Inspecting tests**", lines[0])
        assertEquals("- ZH:Checking `ChatStore.kt` for race conditions.", lines[1])
        assertEquals("```kotlin", lines[2])
        assertEquals("val keepOriginal = true", lines[3])
        assertEquals("```", lines[4])
        assertEquals("1. ZH:Running verification suite.", lines[5])
    }

    @Test
    fun firstEnableDownloadsLanguagePackAndTranslatesThought() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val scope = TestScope(dispatcher)
        val backend = FakeBackend(TranslationAvailability.DownloadRequired)
        val translator = ThoughtTranslator(scope, backend)

        translator.configure(enabled = false, savedTargetLang = "ja")
        assertFalse(translator.enabled)
        assertTrue(backend.downloadedTargets.isEmpty())

        // Enabling for the first time downloads the en -> ja language pack automatically.
        translator.setEnabled(true)
        scope.advanceUntilIdle()
        assertEquals(listOf("ja"), backend.downloadedTargets)
        assertEquals(TranslationAvailability.Installed, translator.state.value.availability)

        val item = MessageItem(MessageItem.Role.Thought, "Checking the layout constraints.\n\nStill typing next line", null)
        var ticks = 0
        translator.translateCompletedParagraphsIfNeeded(item) { ticks++ }
        scope.advanceUntilIdle()

        assertEquals("[ja] Checking the layout constraints.\n\nStill typing next line", item.displayedThoughtText(translate = true))
        assertTrue(ticks >= 1)

        // Finalizing translates the full block while reusing the cached first line.
        val beforeCalls = backend.translatedSegments.size
        translator.translateIfNeeded(item, live = false) { ticks++ }
        scope.advanceUntilIdle()
        assertEquals(beforeCalls + 1, backend.translatedSegments.size)
        assertEquals(
            "[ja] Checking the layout constraints.\n\n[ja] Still typing next line",
            item.displayedThoughtText(translate = true),
        )
    }

    @Test
    fun geminiModelGatingMatchesIosRules() {
        assertTrue(ChatStore.isGeminiModel("agy", "gemini-3-pro", "Gemini 3 Pro"))
        assertTrue(ChatStore.isGeminiModel("agy", null, null))
        assertFalse(ChatStore.isGeminiModel("claude", "claude-sonnet-4", "Claude Sonnet 4"))
        assertFalse(ChatStore.isGeminiModel("codex", "gpt-5", "GPT-5"))
        assertFalse(ChatStore.isGeminiModel("agy", "claude-opus-4", "Claude Opus 4"))
    }
}
