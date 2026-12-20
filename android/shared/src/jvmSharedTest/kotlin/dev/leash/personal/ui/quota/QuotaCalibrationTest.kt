package dev.leash.personal.ui.quota

import dev.leash.personal.core.QuotaForecastEngine
import dev.leash.personal.core.protocol.QuotaCapSource
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class QuotaCalibrationTest {
    @Test fun stepGrowsWithTheValue() {
        assertEquals(1.0, QuotaCalibration.step(12.0), 0.0)
        assertEquals(5.0, QuotaCalibration.step(20.0), 0.0)
        assertEquals(10.0, QuotaCalibration.step(150.0), 0.0)
    }

    @Test fun snapIsWholeDollarsOrFives() {
        assertEquals(37.0, QuotaCalibration.snap(36.6f, 150f), 0.0)
        assertEquals(240.0, QuotaCalibration.snap(238.0f, 600f), 0.0)
    }

    @Test fun inputTextKeepsOneDecimalUnderAHundred() {
        assertEquals("35", QuotaCalibration.inputText(35.0))
        assertEquals("12.5", QuotaCalibration.inputText(12.5))
        assertEquals("150", QuotaCalibration.inputText(149.6))
    }

    @Test fun parseInputKeepsDigitsAndAPoint() {
        assertEquals("12.5" to 12.5, QuotaCalibration.parseInput("$12.5"))
        assertEquals("" to null, QuotaCalibration.parseInput("abc"))
        assertNull(QuotaCalibration.parseInput("0").second)
        assertEquals("12345678", QuotaCalibration.parseInput("1234567890").first)
    }

    @Test fun clampStaysInsideTheSlider() {
        val w = QuotaForecastEngine.evaluateWindow(
            key = "agy:gemini:5h", agent = "agy", agentLabel = "Antigravity", poolId = "gemini", poolLabel = "Gemini", planTier = null,
            window = "5h", hasLiveQuota = true, remainingFraction = 0.5, resetAtMs = null, telemetry = null, baselineCapUsd = 20.0,
            draft = null, nowMs = 0,
        )
        assertEquals(QuotaCapSource.Baseline, w.capSource)
        assertEquals(2.0, QuotaCalibration.clamp(0.5, w), 0.0)
        assertEquals(150.0, QuotaCalibration.clamp(900.0, w), 0.0)
    }
}
