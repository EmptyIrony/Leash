package dev.leash.personal.ui.design

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** Pure multiplatform tests for shared design palette and squircle geometry in `commonTest`. */
class SharedDesignTest {
    @Test
    fun paletteColorsCarryExpectedRgbAndAlphaValues() {
        assertEquals(0xF4F5FAL, LeashPalette.bgBase.light)
        assertEquals(0x07080DL, LeashPalette.bgBase.dark)
        assertEquals(0.85f, LeashPalette.bgRaised.darkAlpha)
        assertEquals(0.08f, LeashPalette.hairline.lightAlpha)
        assertEquals(0.08f, LeashPalette.hairline.darkAlpha)
    }

    @Test
    fun squircleOutlineProducesClosedGeometry() {
        val segments = SquircleGeometry.outline(120f, 64f, 16f, 16f, 16f, 16f, smoothing = 0.6f)
        assertTrue(segments.first() is SquircleGeometry.Segment.MoveTo)
        assertTrue(segments.last() is SquircleGeometry.Segment.Close)
        assertTrue(segments.any { it is SquircleGeometry.Segment.CubicTo })
        assertTrue(segments.any { it is SquircleGeometry.Segment.ArcTo })
    }
}
