package dev.leash.personal.core

import android.Manifest
import org.junit.Assert.assertEquals
import org.junit.Test

class AndroidManifestPermissionsTest {
    /** The manifest names these as plain strings: they must be what the platform calls them. */
    @Test fun platformNamesUsedInTheManifestAndTheLiveUpdate() {
        assertEquals("android.permission.FOREGROUND_SERVICE_SPECIAL_USE", Manifest.permission.FOREGROUND_SERVICE_SPECIAL_USE)
        assertEquals("android.permission.POST_NOTIFICATIONS", Manifest.permission.POST_NOTIFICATIONS)
    }
}
