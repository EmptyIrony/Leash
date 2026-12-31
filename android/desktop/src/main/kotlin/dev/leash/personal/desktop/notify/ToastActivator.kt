package dev.leash.personal.desktop.notify

import com.sun.jna.Pointer
import com.sun.jna.platform.win32.Guid
import com.sun.jna.ptr.IntByReference
import com.sun.jna.win32.StdCallLibrary

/**
 * Hears clicks on Leash's toasts (INotificationActivationCallback): Windows looks up the class named in the app's
 * registration (CustomActivator) and calls it, for a banner and for Action Center alike, also about toasts of an earlier run.
 * [onClick] gets the toast's launch text on a thread of Windows'. No program is registered for the class, so with Leash not
 * running a click finds nobody and starts nothing.
 */
internal class ToastActivator(clsid: Guid.GUID, private val onClick: (String) -> Unit) : AutoCloseable {
    private val callback = LocalComObject(
        guid("{53E31837-6600-4A81-9395-75CFFE746F94}"),
        listOf(
            object : Activate {
                override fun invoke(self: Pointer, app: Pointer?, launch: Pointer?, inputs: Pointer?, count: Int): Int {
                    runCatching { onClick(launch?.getWideString(0).orEmpty()) }
                    return 0
                }
            },
        ),
    )
    private val factory = LocalComObject(
        guid("{00000001-0000-0000-C000-000000000046}"),
        listOf(
            object : CreateInstance {
                override fun invoke(self: Pointer, outer: Pointer?, wanted: Pointer, out: Pointer): Int {
                    if (outer == null) return callback.query(wanted, out)
                    out.setPointer(0, null)
                    return CLASS_E_NOAGGREGATION
                }
            },
            object : LockServer {
                override fun invoke(self: Pointer, lock: Int) = 0
            },
        ),
    )
    private val cookie = IntByReference().also {
        check("CoRegisterClassObject", Combase.INSTANCE.CoRegisterClassObject(clsid.pointer, factory.pointer, CLSCTX_LOCAL_SERVER, REGCLS_MULTIPLEUSE, it))
    }

    override fun close() {
        Combase.INSTANCE.CoRevokeClassObject(cookie.value)
    }

    interface Activate : StdCallLibrary.StdCallCallback {
        fun invoke(self: Pointer, app: Pointer?, launch: Pointer?, inputs: Pointer?, count: Int): Int
    }

    interface CreateInstance : StdCallLibrary.StdCallCallback {
        fun invoke(self: Pointer, outer: Pointer?, wanted: Pointer, out: Pointer): Int
    }

    interface LockServer : StdCallLibrary.StdCallCallback {
        fun invoke(self: Pointer, lock: Int): Int
    }

    private companion object {
        const val CLSCTX_LOCAL_SERVER = 4
        const val REGCLS_MULTIPLEUSE = 1
        const val CLASS_E_NOAGGREGATION = 0x80040110.toInt()
    }
}
