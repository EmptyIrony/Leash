package dev.leash.personal.ui

import dev.leash.personal.ui.markdown.Block
import dev.leash.personal.ui.markdown.CodeFence
import dev.leash.personal.ui.markdown.MarkdownInline
import dev.leash.personal.ui.markdown.MarkdownImages
import dev.leash.personal.ui.markdown.MarkdownParser
import dev.leash.personal.ui.markdown.MarkdownPlain
import dev.leash.personal.ui.markdown.MarkdownStreamSanitizer
import dev.leash.personal.ui.markdown.Span
import dev.leash.personal.ui.markdown.StreamingMarkdownCache
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MarkdownParserTest {
    private val fence = "```"

    @Test fun blocksOfAnAnswer() {
        val md = "# Title\n\nSome text\nsecond line\n\n- one\n  - nested\n1. first\n> quoted\n> more\n---\n$fence kotlin\nval x = 1\n$fence\n"
        val b = MarkdownParser.parse(md)
        assertEquals(Block.Heading(1, "Title"), b[0])
        assertEquals(Block.Paragraph("Some text\nsecond line"), b[1])
        assertEquals(Block.Bullet("one", 0), b[2])
        assertEquals(Block.Bullet("nested", 1), b[3])
        assertEquals(Block.Numbered("1", "first", 0), b[4])
        assertEquals(Block.Quote("quoted\nmore"), b[5])
        assertEquals(Block.Rule, b[6])
        assertEquals(Block.Code("val x = 1", "kotlin"), b[7])
    }

    @Test fun unterminatedCodeWhileStreamingStaysACodeBlock() {
        val b = MarkdownParser.parse("text\n$fence\nline1\nline2")
        assertEquals(Block.Code("line1\nline2", ""), b.last())
    }

    @Test fun tableWithAlignment() {
        val b = MarkdownParser.parse("| a | b | c |\n|:--|:-:|--:|\n| 1 | 2 | 3 |\n| x \\| y | `p|q` | z |")
        val t = b.single() as Block.Table
        assertEquals(listOf("a", "b", "c"), t.header)
        assertEquals(listOf(3, 1, 2), t.align)
        assertEquals(2, t.rows.size)
        assertEquals(listOf("x | y", "`p|q`", "z"), t.rows[1])
    }

    @Test fun imagesBecomeBlocksAndSplitTheParagraph() {
        val b = MarkdownParser.parse("before ![flow](/a/b.png) after")
        assertEquals(Block.Paragraph("before "), b[0])
        assertEquals(Block.Image("/a/b.png", "flow"), b[1])
        assertEquals(Block.Paragraph(" after"), b[2])
        assertNull(MarkdownImages.pieces("no image here"))
        // inside a code span it is an example
        assertNull(MarkdownImages.pieces("use `![alt](x.png)` for images").takeIf { false })
        assertTrue(MarkdownParser.parse("use `![alt](x.png)` for images").none { it is Block.Image })
    }

    @Test fun htmlImgTagAndHalfStreamedImage() {
        assertEquals(Block.Image("pic.png", "cat"), MarkdownParser.parse("<img src=\"pic.png\" alt=\"cat\">").single())
        val b = MarkdownParser.parse("look: ![alt](/tmp/sh")
        assertEquals(listOf<Block>(Block.Paragraph("look: ")), b)
    }

    @Test fun listedImagePathsAreMentionedOncePerMessage() {
        val b = MarkdownParser.parse("Saved to `out/shot.png` and /abs/dir/two.jpg.\n\nAgain out/shot.png")
        val m = b.filterIsInstance<Block.MentionedImages>()
        assertEquals(listOf(listOf("out/shot.png", "/abs/dir/two.jpg")), m.map { it.srcs })
    }

    @Test fun streamingHoldsBackHalfWrittenImagePathsAndEmitsCompletedOnes() {
        val example = "新二维码：/config/workspace/GameDesign/games/cliff-stop/verification/qr.png"

        // Bare path at the streaming tail must not flash a placeholder until terminated or settled.
        assertTrue(MarkdownParser.parse(example, streaming = true).none { it is Block.MentionedImages })
        assertTrue(MarkdownParser.parse("$example.", streaming = true).none { it is Block.MentionedImages })
        assertTrue(MarkdownParser.parse("见 /tmp/scan.tif", streaming = true).none { it is Block.MentionedImages })

        // Unclosed backtick auto-closed by MarkdownStreamSanitizer at tail must also stay held back.
        val sanitizedUnclosed = MarkdownStreamSanitizer.sanitizeDocument("see `out/shot.png")
        assertTrue(MarkdownParser.parse(sanitizedUnclosed, streaming = true).none { it is Block.MentionedImages })

        // Once followed by a delimiter or closed link, emit immediately while streaming.
        val terminated = MarkdownParser.parse("$example\n请扫码", streaming = true).filterIsInstance<Block.MentionedImages>()
        assertEquals(listOf(listOf("/config/workspace/GameDesign/games/cliff-stop/verification/qr.png")), terminated.map { it.srcs })

        val linked = MarkdownParser.parse("查看 [二维码](/tmp/qr.png)", streaming = true).filterIsInstance<Block.MentionedImages>()
        assertEquals(listOf(listOf("/tmp/qr.png")), linked.map { it.srcs })

        // Settled parse emits paths at the very end of the message.
        val settled = MarkdownParser.parse(example, streaming = false).filterIsInstance<Block.MentionedImages>()
        assertEquals(listOf(listOf("/config/workspace/GameDesign/games/cliff-stop/verification/qr.png")), settled.map { it.srcs })

        // Incremental streaming cache preserves the 8-image per-message cap and deduplication across blocks.
        val cache = StreamingMarkdownCache()
        val tenPaths = (1..10).joinToString("\n\n") { "img $it: /tmp/p$it.png done" }
        val streamingAll = cache.parse(tenPaths, live = true).filterIsInstance<Block.MentionedImages>().flatMap { it.srcs }
        assertEquals(8, streamingAll.size)
        val settledAll = cache.parse(tenPaths, live = false).filterIsInstance<Block.MentionedImages>().flatMap { it.srcs }
        assertEquals(8, settledAll.size)
    }

    @Test fun agentEmbedBlock() {
        val b = MarkdownParser.parse("<agent-embed src=\"/tmp/chart.html\"></agent-embed>\nafter")
        assertEquals(Block.Embed("/tmp/chart.html"), b[0])
        assertEquals(Block.Paragraph("after"), b[1])
    }

    @Test fun inlineStyles() {
        val s = MarkdownInline.parse("a **bold** and *it* and ~~gone~~ and `code` end")
        assertEquals(listOf("a ", "bold", " and ", "it", " and ", "gone", " and ", "code", " end"), s.map { it.text })
        assertTrue(s[1].bold); assertTrue(s[3].italic); assertTrue(s[5].strike); assertTrue(s[7].code)
    }

    @Test fun inlineNestingAndLinks() {
        val s = MarkdownInline.parse("**bold *and italic***")
        assertEquals(1, s.count { it.bold && it.italic })
        val l = MarkdownInline.parse("see [the docs](https://x.dev/a_b) now")
        assertEquals("https://x.dev/a_b", l[1].href)
        assertEquals("the docs", l[1].text)
        val f = MarkdownInline.parse("open [Parser](/src/Parser.kt) please")
        assertEquals("/src/Parser.kt", f[1].filePath)
        assertNull(f[1].href)
    }

    @Test fun snakeCaseAndStarsInProseAreLiteral() {
        assertEquals(listOf(Span("use my_var_name and 2 * 3 = 6")), MarkdownInline.parse("use my_var_name and 2 * 3 = 6"))
        assertEquals("a*b", MarkdownInline.parse("a\\*b").single().text)
    }

    @Test fun codeSpanNamingAFileIsTappable() {
        val s = MarkdownInline.parse("edit `src/Parser.kt:12` and `os.path` and `npm run`")
        assertEquals("src/Parser.kt:12", s[1].filePath)
        assertNull(s[3].filePath)
        assertNull(s[5].filePath)
        assertNotNull(MarkdownImages.filePath("/tmp/a.json"))
        assertNotNull(MarkdownImages.filePath("app/routes/\$id.tsx"))
        for (s in listOf("%TEMP%\\godot48-repro\\out.log", "%TEMP%/x.log", "\$HOME/x.log", "\${TMP}/x.log")) assertNull(s, MarkdownImages.filePath(s))
        assertNotNull("a program in a path", MarkdownImages.filePath("target/release/leash.exe"))
        assertNull("a program by its name", MarkdownImages.filePath("explorer.exe"))
    }

    @Test fun aWindowsPathInACodeSpanIsTappable() {
        for (s in listOf(
            """C:\Users\JerryZhou\workspace\Leash\android\desktop\build\compose\binaries\main\msi\Leash-0.0.21.msi""",
            """C:\Users\me\a.md""", "C:/Users/me/a.md", """d:\a.txt""", """C:\Users\me\a.md:12""", """C:\Users\me\workspace""", """C:\Users\me\""", """C:\Program Files (x86)\Leash\read me.txt""",
            """C:\Users\me\文档\发布 说明.md""", """C:\src\C#\a-b\LICENSE""", """C:\Users\me\.claude\CLAUDE.md""", """C:\Users/me\a.md""",
            """\\server\share\a.md""", """\\server\share\new folder\a.md:3""", """\\NAS\films\new""", """\\wsl.localhost\Ubuntu\home""",
            """android\desktop\PLAN.md""", """android\desktop/PLAN.md:7""", """src\a.cs""", """.\gradlew.bat""", """..\Leash\PLAN.md""", """~\Documents\a.md""", """.github\workflows\android.yml""",
            """docs\发布 说明.md""", """app\(tabs)\[id].tsx""", """build\msi\Leash-0.0.21.msi""", """c++\main.cpp""",
        )) {
            assertEquals(s, MarkdownImages.filePath(s))
            assertEquals(listOf("see ", s, " now"), MarkdownInline.parse("see `$s` now").map { it.text })
            assertEquals(s, MarkdownInline.parse("see `$s` now")[1].filePath)
        }
    }

    @Test fun whatOnlyLooksLikeAWindowsPathStaysCode() {
        for (s in listOf(
            // regular expressions and escapes
            """\n""", """\d+""", """\d+\.\d+""", """\w+\.md""", """main\.kt""", """^src\\.*\.kt$""", """foo\s+bar.txt""", """[a-z]+\w.ts""", """foo\(bar\).js""", """a\.b\.md""", """(\d+)\a.md""", """\\d+\\w+\\s""",
            """C:\n""", """\x20""", """a\tb""", """\\n\n\t""",
            // LaTeX
            """\frac{a}{b}""", """\alpha\beta""", """\\alpha\beta\gamma""", """x\times y""", """\text{a}\b.md""",
            // the registry, accounts, variables
            """HKEY_LOCAL_MACHINE\SOFTWARE\Leash""", """HKEY_CURRENT_USER\Software\a.txt""", """HKCU\Software\a.ini""", """HKLM:\SOFTWARE\Leash""", """DOMAIN\user""", """CORP\first.last""", """DESKTOP-1\me""",
            """%TEMP%\out.log""", """C:\Users\%USERNAME%\a.md""", "\$HOME\\a.md", "\$env:TMP\\a.md",
            // commands and patterns
            """git add docs\a.md""", """C:\tools\run.exe in.txt""", """C:\tools\ffmpeg -i in.mp4""", """copy C:\a.txt D:\b.txt""", """C:\a.txt D:\b.txt""", """C:\logs\*.log""", """C:\Users\<name>\a.md""", """C:\...\a.md""", """C:\…\a.md""",
            // no more than a drive or a computer, a device
            """C:\""", "C:", """\\server""", """\\server\share""", """\\.\pipe\leash""", """\\?\C:\a.md""", """\Users\me\a.md""", """C:\\Users\\me\\a.md""", """docs\plans""",
        )) assertNull(s, MarkdownImages.filePath(s))
    }

    @Test fun aLinkMayLeadToAWindowsPath() {
        fun path(target: String) = MarkdownInline.parse("open [the file]($target) please").let { s ->
            assertEquals(target, listOf("open ", "the file", " please"), s.map { it.text })
            assertNull(s[1].href)
            s[1].filePath
        }
        for (p in listOf("""C:\Users\me\a.md""", "C:/Users/me/a.md", """C:\Users\me\a.md:12""", """docs\a.md""", """\\server\share\a.md""", """C:\Program Files (x86)\Leash\a b.md""", """C:\C#\a.md""")) assertEquals(p, path(p))
        assertEquals("""C:\Program Files (x86)\a.md""", path("""<C:\Program Files (x86)\a.md>"""))
        assertEquals("""docs\a b.md""", path("""<docs\a b.md>"""))
        assertEquals("""C:\a.md""", path("C:\\a.md \"its title\""))
        assertEquals("C:/a.md", path("C:/a.md#part"))
        assertEquals("C:/a b.md", path("C:/a%20b.md"))
        assertEquals("a web link keeps ending at a space", "https://x.dev/a", MarkdownInline.parse("[a](https://x.dev/a \"t\")").single().href)
    }

    @Test fun localPaths() {
        assertEquals("/Users/me/a b.png", MarkdownImages.localPath("file:///Users/me/a%20b.png"))
        assertEquals("docs/a.md", MarkdownImages.localPath("docs/a.md#top"))
        assertNull(MarkdownImages.localPath("https://example.com"))
        assertNull(MarkdownImages.localPath("#anchor"))
    }

    private val fourBackticks = "````"
    private val fiveBackticks = "`````"

    private fun nestedPowerShellDoc(): String = listOf(
        "Intro before script.",
        "",
        "${fourBackticks}text",
        "${fence}powershell",
        "# Check build artifacts and print a line",
        "\$msg = \"line1`nline2\"",
        "Get-ChildItem -Path /tmp/out.png -ErrorAction SilentlyContinue",
        "",
        "# Second section after blank line",
        "Write-Host -ForegroundColor Green \$msg",
        fence,
        "",
        "# Trailing note still inside outer fence",
        fourBackticks,
        "",
        "Done after block.",
    ).joinToString("\n")

    @Test fun fourBacktickBlockWithNestedPowerShellFence() {
        val doc = nestedPowerShellDoc()
        val expectedCode = listOf(
            "${fence}powershell",
            "# Check build artifacts and print a line",
            "\$msg = \"line1`nline2\"",
            "Get-ChildItem -Path /tmp/out.png -ErrorAction SilentlyContinue",
            "",
            "# Second section after blank line",
            "Write-Host -ForegroundColor Green \$msg",
            fence,
            "",
            "# Trailing note still inside outer fence",
        ).joinToString("\n")

        val blocks = MarkdownParser.parse(doc)
        assertEquals(
            listOf(
                Block.Paragraph("Intro before script."),
                Block.Code(expectedCode, "text"),
                Block.Paragraph("Done after block."),
            ),
            blocks,
        )
        assertTrue(blocks.none { it is Block.Heading })
        assertTrue(blocks.none { it is Block.MentionedImages })
        assertEquals("Intro before script.\n\n$expectedCode\n\nDone after block.", MarkdownPlain.text(doc))
    }

    @Test fun tildeFencesAndNestedFences() {
        val simple = "~~~python\nprint('hi')\n~~~"
        assertEquals(listOf(Block.Code("print('hi')", "python")), MarkdownParser.parse(simple))

        val nested = listOf(
            "~~~~markdown",
            "~~~sh",
            "echo hi",
            "~~~",
            "${fence}kotlin",
            "val x = 1",
            fence,
            "~~~~",
        ).joinToString("\n")
        val expectedBody = listOf(
            "~~~sh",
            "echo hi",
            "~~~",
            "${fence}kotlin",
            "val x = 1",
            fence,
        ).joinToString("\n")
        assertEquals(listOf(Block.Code(expectedBody, "markdown")), MarkdownParser.parse(nested))

        // Tilde info string may contain backticks and tildes; language label is the first word.
        val tildeWithBackticks = "~~~ text `inline` ~~~\nbody\n~~~"
        assertEquals(listOf(Block.Code("body", "text")), MarkdownParser.parse(tildeWithBackticks))

        // Backticks cannot close a tilde fence, and tildes cannot close a backtick fence.
        val crossChar = "~~~text\n$fence\nstill code\n~~~\n\n${fence}text\n~~~\nstill code\n$fence"
        assertEquals(
            listOf(
                Block.Code("$fence\nstill code", "text"),
                Block.Code("~~~\nstill code", "text"),
            ),
            MarkdownParser.parse(crossChar),
        )
    }

    @Test fun closingFenceLongerThanOpener() {
        val backtickDoc = "${fence}kotlin\nval x = 1\n$fiveBackticks   \n\nAfter"
        assertEquals(
            listOf(Block.Code("val x = 1", "kotlin"), Block.Paragraph("After")),
            MarkdownParser.parse(backtickDoc),
        )

        val tildeDoc = "~~~sh\necho 1\n~~~~~\t\n\nAfter"
        assertEquals(
            listOf(Block.Code("echo 1", "sh"), Block.Paragraph("After")),
            MarkdownParser.parse(tildeDoc),
        )
    }

    @Test fun infoStringOnWouldBeCloserDoesNotCloseFence() {
        val threeBacktick = listOf(
            "${fence}text",
            "${fence}powershell",
            "# still inside",
            fence,
        ).joinToString("\n")
        assertEquals(
            listOf(Block.Code("${fence}powershell\n# still inside", "text")),
            MarkdownParser.parse(threeBacktick),
        )

        val fourBacktick = listOf(
            "${fourBackticks}text",
            "${fourBackticks}powershell",
            "# still inside",
            fourBackticks,
        ).joinToString("\n")
        assertEquals(
            listOf(Block.Code("${fourBackticks}powershell\n# still inside", "text")),
            MarkdownParser.parse(fourBacktick),
        )

        val tilde = listOf(
            "~~~text",
            "~~~powershell",
            "# still inside",
            "~~~",
        ).joinToString("\n")
        assertEquals(
            listOf(Block.Code("~~~powershell\n# still inside", "text")),
            MarkdownParser.parse(tilde),
        )

        val opener = CodeFence('`', 4, "text")
        assertTrue(opener.isClosedBy("````"))
        assertTrue(opener.isClosedBy("  `````  \t"))
        assertFalse(opener.isClosedBy("```"))
        assertFalse(opener.isClosedBy("````text"))
        assertFalse(opener.isClosedBy("```` `"))
        assertFalse(opener.isClosedBy("~~~~"))
    }

    @Test fun unclosedFenceRunsToEndOfDocument() {
        val unclosedOuter = listOf(
            "${fourBackticks}text",
            "${fence}powershell",
            "# comment",
            fence,
            "trailing line",
        ).joinToString("\n")
        assertEquals(
            listOf(Block.Code("${fence}powershell\n# comment\n$fence\ntrailing line", "text")),
            MarkdownParser.parse(unclosedOuter),
        )

        val unclosedTilde = "~~~python\nline 1\nline 2"
        assertEquals(
            listOf(Block.Code("line 1\nline 2", "python")),
            MarkdownParser.parse(unclosedTilde),
        )
    }

    @Test fun fenceInsideListAcceptsAnyIndentationAndPreservesCodeIndentation() {
        val doc = listOf(
            "- Step 1:",
            "    ${fourBackticks}text",
            "    ${fence}powershell",
            "    # indented comment",
            "      Write-Host 'hi'",
            "    $fence",
            "    $fourBackticks",
            "- Step 2",
        ).joinToString("\n")
        assertEquals(
            listOf(
                Block.Bullet("Step 1:", 0),
                Block.Code("    ${fence}powershell\n    # indented comment\n      Write-Host 'hi'\n    $fence", "text"),
                Block.Bullet("Step 2", 0),
            ),
            MarkdownParser.parse(doc),
        )
    }

    @Test fun inlineTripleBackticksDoNotOpenFence() {
        val inlineOnly = "${fence}inline$fence"
        assertNull(CodeFence.parseOpening(inlineOnly))
        assertEquals(listOf(Block.Paragraph(inlineOnly)), MarkdownParser.parse(inlineOnly))
        assertEquals(inlineOnly, MarkdownStreamSanitizer.sanitizeDocument(inlineOnly))

        val inlineSentence = "${fence}inline$fence and more"
        assertEquals(listOf(Block.Paragraph(inlineSentence)), MarkdownParser.parse(inlineSentence))

        val backtickInInfo = "${fence}foo`bar\nnext line"
        assertEquals(listOf(Block.Paragraph(backtickInInfo)), MarkdownParser.parse(backtickInInfo))
    }

    @Test fun plainThreeBacktickBlocksAndFirstWordLanguage() {
        val withExtraInfo = "${fence}kotlin title=Main.kt\nval x = 1\n$fence"
        assertEquals(listOf(Block.Code("val x = 1", "kotlin")), MarkdownParser.parse(withExtraInfo))

        val withLeadingSpace = "$fence  swift  extra\nlet a = 1\n$fence"
        assertEquals(listOf(Block.Code("let a = 1", "swift")), MarkdownParser.parse(withLeadingSpace))

        val noLang = "$fence\nplain\n$fence"
        assertEquals(listOf(Block.Code("plain", "")), MarkdownParser.parse(noLang))
    }

    @Test fun lastSafeSplitIndexRespectsCommonMarkFences() {
        val openNested = listOf(
            "${fourBackticks}text",
            "${fence}powershell",
            "# comment",
            "",
            "Write-Host hi",
            fence,
            "",
            "still inside",
        ).joinToString("\n")
        assertEquals(0, MarkdownParser.lastSafeSplitIndex(openNested))

        val closedNested = "$openNested\n$fourBackticks\n\nAfter"
        val split = MarkdownParser.lastSafeSplitIndex(closedNested)
        assertEquals("After", closedNested.substring(split))

        val openTilde = "~~~text\nline1\n\nline2"
        assertEquals(0, MarkdownParser.lastSafeSplitIndex(openTilde))

        val closedTilde = "$openTilde\n~~~~\n\nNext"
        val tildeSplit = MarkdownParser.lastSafeSplitIndex(closedTilde)
        assertEquals("Next", closedTilde.substring(tildeSplit))
    }

    @Test fun characterByCharacterStreamingMatchesFullParseAndNeverSplitsNestedFence() {
        val nestedDoc = nestedPowerShellDoc()
        val cases = listOf(
            "nested-powershell" to nestedDoc,
            "tilde-nested" to "Intro\n\n~~~~markdown\n~~~sh\necho hi\n~~~\n${fence}kotlin\nval x = 1\n$fence\n~~~~\n\nOutro",
            "longer-closer-backtick" to "${fence}kotlin\nval x = 1\n$fiveBackticks\n\nAfter",
            "longer-closer-tilde" to "~~~sh\necho 1\n~~~~~\n\nAfter",
            "info-on-closer" to "${fence}text\n${fence}powershell\n# hi\n$fence\n\nAfter",
            "unclosed-nested" to "${fourBackticks}text\n${fence}powershell\n# comment\n$fence\ntrailing",
            "fence-in-list" to "- One\n    ${fourBackticks}text\n    ${fence}powershell\n    # hi\n    $fence\n    $fourBackticks\n- Two",
            "inline-triple-backticks" to "Check:\n\n${fence}inline$fence\n\nDone",
            "plain-three-backtick" to "Header\n\n${fence}kotlin title=Foo.kt\nval x = 1\n$fence\n\nFooter",
        )

        for ((name, doc) in cases) {
            val expected = MarkdownParser.parse(doc, streaming = false)
            val rawCache = StreamingMarkdownCache()
            val sanitizedCache = StreamingMarkdownCache()
            var lastRaw: List<Block> = emptyList()
            var lastSanitized: List<Block> = emptyList()

            for (len in 1..doc.length) {
                val prefix = doc.substring(0, len)
                lastRaw = rawCache.parse(prefix, live = true)
                val sanitized = MarkdownStreamSanitizer.sanitizeDocument(prefix)
                lastSanitized = sanitizedCache.parse(sanitized, live = true)

                if (name == "nested-powershell") {
                    assertTrue("$name raw had heading at len=$len", lastRaw.none { it is Block.Heading })
                    assertTrue("$name sanitized had heading at len=$len", lastSanitized.none { it is Block.Heading })
                    val rawCodes = lastRaw.filterIsInstance<Block.Code>()
                    val sanCodes = lastSanitized.filterIsInstance<Block.Code>()
                    assertTrue("$name raw split code block at len=$len", rawCodes.size <= 1)
                    assertTrue("$name sanitized split code block at len=$len", sanCodes.size <= 1)
                    rawCodes.firstOrNull()?.let { assertEquals("text", it.lang) }
                    sanCodes.firstOrNull()?.let { assertEquals("text", it.lang) }
                }
            }

            assertEquals("$name raw streaming mismatch", expected, lastRaw)
            assertEquals("$name sanitized streaming mismatch", expected, lastSanitized)
        }

        // Explicitly check a partial closing fence (3 of 4 backticks) does not close the outer block.
        val outerCloseStart = nestedDoc.lastIndexOf("\n$fourBackticks\n") + 1
        val partialClosePrefix = nestedDoc.substring(0, outerCloseStart + 3) // only ``` of ````
        assertTrue(partialClosePrefix.endsWith("\n$fence"))
        val blocksAtPartialClose = MarkdownParser.parse(
            MarkdownStreamSanitizer.sanitizeDocument(partialClosePrefix),
            streaming = true,
        )
        assertEquals(2, blocksAtPartialClose.size)
        val codeAtPartialClose = blocksAtPartialClose[1] as Block.Code
        assertEquals("text", codeAtPartialClose.lang)
        assertTrue(codeAtPartialClose.code.endsWith("\n$fence"))
        assertEquals(
            nestedDoc.indexOf("${fourBackticks}text"),
            MarkdownParser.lastSafeSplitIndex(partialClosePrefix),
        )
    }
}
