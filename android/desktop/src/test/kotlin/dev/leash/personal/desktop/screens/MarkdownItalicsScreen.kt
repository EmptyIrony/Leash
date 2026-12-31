package dev.leash.personal.desktop.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.MessageItem
import dev.leash.personal.ui.chat.ThoughtRow
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.components.Hairline
import dev.leash.personal.ui.design.components.StepKind
import dev.leash.personal.ui.design.components.StepRow
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.markdown.MarkdownView

/** Off-screen verification for script-aware italics: CJK upright, Latin real italic, inline code upright, thought rows. */
@Composable
internal fun MarkdownItalicsScreen() {
    val c = Leash.colors
    val zhThought = remember {
        MessageItem(
            MessageItem.Role.Thought,
            "先检查 `MarkdownView.kt` 的斜体实现，确认中文思考行与括号 (含 `192.168.1.6`) 保持正体，and English stays italic。",
            null,
        )
    }
    val enThought = remember {
        MessageItem(
            MessageItem.Role.Thought,
            "Checking Skia italic rendering for English thoughts with `rememberInline` code spans (v2.0).",
            null,
        )
    }

    Column(
        Modifier
            .fillMaxSize()
            .background(c.bgBase)
            .padding(32.dp),
        verticalArrangement = Arrangement.spacedBy(18.dp),
    ) {
        Text("Markdown & Thought Italics", style = Leash.type.title3, color = c.textPrimary)

        Column(
            Modifier
                .fillMaxWidth()
                .clip(LeashShapes.card)
                .background(c.bgRaised)
                .border(1.dp, c.hairline, LeashShapes.card)
                .padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Text("Markdown italics (mixed CJK, inline code, Latin, brackets, bold+italic)", style = Leash.type.caption.semibold(), color = c.textTertiary)
            MarkdownView(
                text = """
                    *(顺手提醒两个底座待办：路由器里把 `52:54:00:00:00:01` 静态分配到 `192.168.1.6`, then restart the host。)*

                    *纯中文斜体段落：汉字、全角（括号）与「引号」、以及 ASCII (括号) 和 "引号" 都保持正体，不合成倾斜。*

                    *Pure English italic paragraph keeps the font's real slant (with 123, "quotes", and don't).*

                    ***粗斜体混合 bold italic*** · *[链接 link](https://example.com)* · *~~删除 strike~~* · *English (中文) & 中文 (English)*
                """.trimIndent(),
                onOpenFile = {},
            )
        }

        Column(
            Modifier
                .fillMaxWidth()
                .clip(LeashShapes.card)
                .background(c.bgRaised)
                .border(1.dp, c.hairline, LeashShapes.card)
                .padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text("Live ThoughtRow (Chinese + mixed, English)", style = Leash.type.caption.semibold(), color = c.textTertiary)
            ThoughtRow(item = zhThought, live = false)
            ThoughtRow(item = enThought, live = false)
            Hairline()
            Text("StepRow (StepKind.Thought)", style = Leash.type.caption.semibold(), color = c.textTertiary)
            StepRow(
                icon = LeashIcons.think,
                title = "先核对桌面端渲染结果（中文正体），再验证 English italic 与全部单元测试。",
                kind = StepKind.Thought,
            )
            StepRow(
                icon = LeashIcons.think,
                title = "The parser accepts anything; tighten the callers before tightening it.",
                kind = StepKind.Thought,
            )
        }
    }
}
