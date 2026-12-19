package dev.leash.personal.core

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NetworkChangeTest {
    @Test fun theFirstNetworkIsNotAChange() {
        assertFalse(NetworkChange().available("wifi"))
    }

    @Test fun anotherNetworkIsAChangeAndTheSameOneAgainIsNot() {
        val n = NetworkChange()
        n.available("wifi")
        assertFalse(n.available("wifi"))
        assertTrue(n.available("cell"))
        assertTrue(n.available("wifi"))
    }

    @Test fun theSameNetworkComingBackAfterALossIsAChange() {
        val n = NetworkChange()
        n.available("wifi")
        n.lost("wifi")
        assertTrue(n.available("wifi"))
        assertFalse(n.available("wifi"))
    }

    @Test fun aLossOfSomethingElseChangesNothing() {
        val n = NetworkChange()
        n.available("cell")
        n.lost("wifi")
        assertFalse(n.available("cell"))
    }
}
