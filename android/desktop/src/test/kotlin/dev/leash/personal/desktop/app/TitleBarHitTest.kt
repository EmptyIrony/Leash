package dev.leash.personal.desktop.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** What Windows hears about a point of the window without a caption: edges, buttons, the drag area, at several scalings. */
class TitleBarHitTest {
    private val scalings = listOf(1.0, 1.25, 1.5, 2.0)

    /** A window at [left], [top] with an 1100 x 860 content, a top row of 46 with a control and the three buttons. */
    private class Scene(val scale: Double, left: Int = 100, top: Int = 50, maximized: Boolean = false, resizable: Boolean = true) {
        fun px(dp: Double) = (dp * scale).toInt()
        val edge = px(8.0)
        val width = px(1100.0)
        private val height = px(860.0)
        val client = PxRect(left, top, left + width, top + height)
        private val outer = if (maximized) PxRect(left - edge, top - edge, left + width + edge, top + height + edge)
        else PxRect(left - edge, top, left + width + edge, top + height + edge)
        val frame = WindowFrame(outer, client, maximized, resizable)
        val button = px(46.0)
        val row = px(46.0)
        val control = PxRect(px(10.0), px(9.0), px(38.0), px(37.0))
        val regions = TitleBarRegions(
            areas = listOf(PxRect(0, 0, width, row)),
            controls = listOf(control),
            buttons = WindowButton.entries.associateWith { b ->
                val right = width - (2 - b.ordinal) * button
                PxRect(right - button, 0, right, row)
            },
        )

        /** The part at a point of the content. */
        fun at(x: Int, y: Int, popup: Boolean = false) = windowPartAt(client.left + x, client.top + y, frame, regions, popup)
    }

    private fun each(maximized: Boolean = false, check: Scene.() -> Unit) = scalings.forEach { Scene(it, maximized = maximized).check() }

    @Test fun emptySpaceInTheTopRowDrags() = each {
        assertEquals(WindowPart.Caption, at(width / 2, row / 2))
        assertEquals(WindowPart.Caption, at(control.right, row / 2))
        assertEquals(WindowPart.Caption, at(width - 3 * button - 1, row - 1))
        assertEquals(WindowPart.Client, at(width / 2, row))
    }

    @Test fun controlsKeepTheirClicks() = each {
        assertEquals(WindowPart.Client, at(control.left, control.top))
        assertEquals(WindowPart.Client, at(control.right - 1, control.bottom - 1))
        // a 28 dp button in the row begins below the resize edge
        assertEquals(WindowPart.Client, at(control.left + 5, edge + px(1.0)))
    }

    @Test fun theButtonsReachTheCorner() {
        each {
            assertEquals(WindowPart.Close, at(width - 1, row - 1))
            assertEquals(WindowPart.Close, at(width - button, row / 2))
            assertEquals(WindowPart.Maximize, at(width - button - 1, row / 2))
            assertEquals(WindowPart.Minimize, at(width - 3 * button, row / 2))
        }
        // thrown into the corner of the screen, the pointer is on Close
        each(maximized = true) {
            assertEquals(WindowPart.Close, at(width - 1, 0))
            assertEquals(WindowPart.Maximize, at(width - button - 1, 0))
        }
    }

    @Test fun everyEdgeAndCornerResizes() = each {
        val h = client.bottom - client.top
        assertEquals(WindowPart.Top, at(width / 2, 0))
        assertEquals(WindowPart.Top, at(width / 2, edge - 1))
        assertEquals(WindowPart.Caption, at(width / 2, edge))
        assertEquals(WindowPart.Left, at(-1, h / 2))
        assertEquals(WindowPart.Left, at(-edge, h / 2))
        assertEquals(WindowPart.Right, at(width, h / 2))
        assertEquals(WindowPart.Bottom, at(width / 2, h))
        assertEquals(WindowPart.TopLeft, at(-1, 0))
        assertEquals(WindowPart.TopLeft, at(0, 0))
        assertEquals(WindowPart.TopLeft, at(-1, 2 * edge - 1))
        assertEquals(WindowPart.TopRight, at(width, 0))
        assertEquals(WindowPart.TopRight, at(width - 1, 0))
        assertEquals(WindowPart.BottomLeft, at(-1, h))
        assertEquals(WindowPart.BottomRight, at(width, h))
        // the content itself is never an edge, apart from its top
        assertEquals(WindowPart.Client, at(0, h / 2))
        assertEquals(WindowPart.Client, at(width - 1, h - 1))
    }

    @Test fun theEdgeOverTheButtonsIsThinner() = each {
        val x = width - button - button / 2
        assertEquals(WindowPart.Top, at(x, edge / 2 - 1))
        assertEquals(WindowPart.Maximize, at(x, edge / 2))
    }

    @Test fun aMaximizedWindowHasNoEdges() = each(maximized = true) {
        assertEquals(WindowPart.Caption, at(width / 2, 0))
        assertEquals(WindowPart.Caption, at(0, 0))
        assertEquals(WindowPart.Client, at(0, client.bottom - client.top - 1))
    }

    @Test fun aWindowOfFixedSizeHasNoEdges() {
        val s = Scene(1.0, resizable = false)
        assertEquals(WindowPart.Caption, s.at(s.width / 2, 0))
        assertEquals(WindowPart.Client, s.at(-1, 400))
    }

    @Test fun anOpenMenuTakesTheDragAreaButNotTheButtons() = each {
        assertEquals(WindowPart.Client, at(width / 2, row / 2, popup = true))
        assertEquals(WindowPart.Close, at(width - 1, row - 1, popup = true))
        assertEquals(WindowPart.Top, at(width / 2, 0, popup = true))
    }

    @Test fun aScreenLeftOfTheMainOneHasNegativePlaces() {
        val s = Scene(1.5, left = -2560, top = -300)
        assertEquals(WindowPart.Caption, s.at(s.width / 2, s.row / 2))
        assertEquals(WindowPart.Close, s.at(s.width - 1, s.row - 1))
    }

    @Test fun withoutATopRowNothingIsTaken() {
        val s = Scene(1.0)
        assertEquals(WindowPart.Client, windowPartAt(s.client.left + 500, s.client.top + 20, s.frame, TitleBarRegions()))
    }

    @Test fun theContentTakesTheCaptionsRoom() {
        // a window of 1100 x 860 at 100 %: frame 8, caption 31
        val content = contentBounds(PxRect(100, 50, 1216, 918), PxRect(108, 81, 1208, 910), maximized = false, hiddenTaskbar = null)
        assertEquals(PxRect(108, 50, 1208, 910), content)
    }

    @Test fun maximizedTheContentIsExactlyTheWorkArea() {
        // it hangs over a 2560 x 1440 screen with a 48 px taskbar by its frame of 8 on every side
        val content = contentBounds(PxRect(-8, -8, 2568, 1400), PxRect(0, 23, 2560, 1392), maximized = true, hiddenTaskbar = null)
        assertEquals(PxRect(0, 0, 2560, 1392), content)
    }

    @Test fun aHiddenTaskbarKeepsAStripToComeBackFrom() {
        val outer = PxRect(-8, -8, 2568, 1448)
        val standard = PxRect(0, 23, 2560, 1440)
        fun at(edge: ScreenEdge) = contentBounds(outer, standard, maximized = true, hiddenTaskbar = edge)
        assertEquals(PxRect(0, 0, 2560, 1438), at(ScreenEdge.Bottom))
        assertEquals(PxRect(0, 2, 2560, 1440), at(ScreenEdge.Top))
        assertEquals(PxRect(2, 0, 2560, 1440), at(ScreenEdge.Left))
        assertEquals(PxRect(0, 0, 2558, 1440), at(ScreenEdge.Right))
        // not maximized, it does not matter
        assertEquals(PxRect(0, 50, 1000, 900), contentBounds(PxRect(-8, 50, 1008, 908), PxRect(0, 81, 1000, 900), maximized = false, hiddenTaskbar = ScreenEdge.Bottom))
    }

    @Test fun windowsNumbersLeadBackToTheButtons() {
        WindowButton.entries.forEach { assertEquals(it, WindowPart.of(WindowPart.of(it).code)?.button) }
        assertNull(WindowPart.of(WindowPart.Caption.code)?.button)
        assertNull(WindowPart.of(0))
    }
}
