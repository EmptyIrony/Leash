package dev.leash.personal.ui.markdown

import androidx.compose.ui.graphics.ImageBitmap
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

class InlineImagesLimitTest {
    @Test fun picturesStayWithinTheirMemoryAndSizesAreForgottenInTheEnd() {
        fun key(i: Int) = InlineImages.key("claude", "limits", "shot$i.png")
        // 1 MB each, 48 fit
        repeat(60) { InlineImages.put(key(it), InlineImages.Entry(ImageBitmap(512, 512), null, "shot.png", 0)) }
        assertNull(InlineImages.get(key(0)))
        assertNotNull(InlineImages.get(key(59)))
        assertNotNull(InlineImages.knownSize(key(0)))   // a row scrolled back to keeps its height
        repeat(InlineImages.MAX_REMEMBERED) { InlineImages.putSize(key(100 + it), ImageDimensions(1, 1)) }
        assertNull(InlineImages.knownSize(key(0)))
    }
}
