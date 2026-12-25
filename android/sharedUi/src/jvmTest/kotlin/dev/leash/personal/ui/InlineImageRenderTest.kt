package dev.leash.personal.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import dev.leash.personal.ui.design.LeashDesignTheme
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.markdown.ImageFailureTile
import dev.leash.personal.ui.markdown.ImageLoadingBox
import dev.leash.personal.ui.markdown.ImagePlaceholderHeight
import dev.leash.personal.ui.markdown.ImagePlaceholderMaxWidth
import dev.leash.personal.ui.markdown.InlineImageRetryReason
import dev.leash.personal.ui.markdown.imageFitDp
import dev.leash.personal.ui.markdown.localizedText
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.image_loading_named
import java.util.Locale
import org.jetbrains.compose.resources.stringResource
import org.jetbrains.skia.Bitmap
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalComposeUiApi::class)
class InlineImageRenderTest {

    private fun renderNonBlankPixels(dark: Boolean, reduceMotion: Boolean, phase: Float?): Int {
        val scene = ImageComposeScene(width = 393, height = 420, density = Density(1f)) {
            LeashDesignTheme(dark = dark) {
                CompositionLocalProvider(LocalReduceMotion provides reduceMotion) {
                    Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        ImageLoadingBox(
                            modifier = Modifier.widthIn(max = ImagePlaceholderMaxWidth).fillMaxWidth().height(ImagePlaceholderHeight),
                            fileName = "qr.png",
                            fixedPhase = phase,
                        )
                        ImageFailureTile(
                            fileName = "qr.png",
                            reason = InlineImageRetryReason.NotConnected,
                            retry = {},
                            modifier = Modifier.imageFitDp(600, 600),
                        )
                    }
                }
            }
        }
        try {
            val bmp = Bitmap.makeFromImage(scene.render())
            var nonZero = 0
            for (y in 0 until bmp.height) {
                for (x in 0 until bmp.width) {
                    if ((bmp.getColor(x, y) ushr 24) > 0) nonZero++
                }
            }
            return nonZero
        } finally {
            scene.close()
        }
    }

    @Test fun skeletonAndFailureTilesRenderInLightDarkAndReduceMotion() {
        assertTrue(renderNonBlankPixels(dark = false, reduceMotion = false, phase = 0.36f) > 10_000)
        assertTrue(renderNonBlankPixels(dark = true, reduceMotion = false, phase = 0.62f) > 10_000)
        assertTrue(renderNonBlankPixels(dark = true, reduceMotion = true, phase = null) > 10_000)
    }

    @Test fun newStringsResolveInEnglishAndSimplifiedChinese() {
        fun readStrings(locale: Locale): List<String> {
            val saved = Locale.getDefault()
            Locale.setDefault(locale)
            try {
                var out = emptyList<String>()
                val scene = ImageComposeScene(width = 100, height = 40, density = Density(1f)) {
                    LeashDesignTheme(dark = false) {
                        out = listOf(
                            stringResource(Res.string.image_loading_named, "qr.png"),
                            InlineImageRetryReason.NotConnected.localizedText(),
                            InlineImageRetryReason.TimedOut.localizedText(),
                            InlineImageRetryReason.Failed.localizedText(),
                        )
                    }
                }
                try {
                    scene.render()
                } finally {
                    scene.close()
                }
                return out
            } finally {
                Locale.setDefault(saved)
            }
        }

        assertEquals(
            listOf("Loading image qr.png", "Not connected", "Timed out", "Couldn't load image"),
            readStrings(Locale.US),
        )
        assertEquals(
            listOf("正在载入图片 qr.png", "没连上 bridge", "加载超时", "图片加载失败"),
            readStrings(Locale.SIMPLIFIED_CHINESE),
        )
    }
}
