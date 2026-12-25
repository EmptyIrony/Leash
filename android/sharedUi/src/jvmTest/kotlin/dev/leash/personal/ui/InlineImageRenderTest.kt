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
import dev.leash.personal.ui.markdown.imageFitDp
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.image_load_failed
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
                            reason = "Not connected to the bridge",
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
        fun readStrings(locale: Locale): Pair<String, String> {
            val saved = Locale.getDefault()
            Locale.setDefault(locale)
            try {
                var loadingNamed = ""
                var failed = ""
                val scene = ImageComposeScene(width = 100, height = 40, density = Density(1f)) {
                    LeashDesignTheme(dark = false) {
                        loadingNamed = stringResource(Res.string.image_loading_named, "qr.png")
                        failed = stringResource(Res.string.image_load_failed)
                    }
                }
                try {
                    scene.render()
                } finally {
                    scene.close()
                }
                return loadingNamed to failed
            } finally {
                Locale.setDefault(saved)
            }
        }

        assertEquals("Loading image qr.png" to "Couldn't load image", readStrings(Locale.US))
        assertEquals("正在载入图片 qr.png" to "图片加载失败", readStrings(Locale.SIMPLIFIED_CHINESE))
    }
}
