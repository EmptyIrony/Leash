package dev.leash.personal.desktop.notify

import com.sun.jna.platform.win32.Advapi32Util
import com.sun.jna.platform.win32.WinReg
import com.sun.jna.ptr.IntByReference
import java.nio.file.Path
import kotlin.io.path.absolutePathString

/** How Windows knows the app that shows toasts: its id, its name and icon on them, and the class that hears clicks. */
internal data class ToastIdentity(val aumid: String, val activator: String, val name: String, val icon: Path) {
    val registryKey: String get() = "Software\\Classes\\AppUserModelId\\$aumid"

    companion object {
        /** Both are for good: Windows files the user's notification settings and the toasts in Action Center under the id. */
        const val LEASH_AUMID = "dev.leash.personal.desktop"
        const val LEASH_ACTIVATOR = "{5684DD03-171D-40A1-A334-C502C6F63677}"
    }
}

/**
 * Toasts through Windows.UI.Notifications for an app without a package. Its [identity] is written to the user's registry
 * (HKCU, no administrator needed) each time, so a moved icon corrects itself; nothing removes that key, and without the app
 * it means nothing. Make it and call it on one thread, which stays in COM's multithreaded apartment.
 */
internal class WindowsToasts(private val identity: ToastIdentity, onClick: (String) -> Unit) : NativeToasts, AutoCloseable {
    private val activator: ToastActivator
    private val notifier: ComRef
    private val factory: ComRef
    private val history: ComRef
    private val historyList: ComRef

    init {
        WinRt.joinApartment()
        // before the first toast: Windows reads the name and icon when it first meets the id
        Advapi32Util.registryCreateKey(WinReg.HKEY_CURRENT_USER, identity.registryKey)
        for ((name, value) in listOf("DisplayName" to identity.name, "IconUri" to identity.icon.absolutePathString(), "CustomActivator" to identity.activator)) {
            Advapi32Util.registrySetStringValue(WinReg.HKEY_CURRENT_USER, identity.registryKey, name, value)
        }
        activator = ToastActivator(guid(identity.activator), onClick)
        notifier = WinRt.factory(MANAGER, IToastNotificationManagerStatics).use { statics ->
            WinRt.string(identity.aumid) { statics.get("CreateToastNotifierWithId", 7, it) }
        }
        factory = WinRt.factory("Windows.UI.Notifications.ToastNotification", IToastNotificationFactory)
        history = WinRt.factory(MANAGER, IToastNotificationManagerStatics2).use { it.get("get_History", 6) }
        historyList = history.query(IToastNotificationHistory2)
    }

    override fun setting(): ToastSetting {
        val out = IntByReference(0)
        // Windows knows no settings of an app that has shown nothing yet: nothing is switched off
        unlessGone { notifier.call("get_Setting", 8, out) }
        return when (out.value) {
            0 -> ToastSetting.Enabled
            1, 2 -> ToastSetting.OffByUser   // for this application, for this user
            else -> ToastSetting.Unavailable   // by group policy, by manifest
        }
    }

    override fun show(toast: ToastContent) = toastOf(toast).use { notifier.call("Show", 6, it.pointer) }

    private fun toastOf(toast: ToastContent): ComRef = WinRt.activate("Windows.Data.Xml.Dom.XmlDocument").use { document ->
        document.query(IXmlDocumentIO).use { io -> WinRt.string(toast.xml()) { io.call("LoadXml", 6, it) } }
        val made = document.query(IXmlDocument).use { factory.get("CreateToastNotification", 6, it.pointer) }
        made.query(IToastNotification2).use { named ->
            WinRt.string(toast.tag) { named.call("put_Tag", 6, it) }
            WinRt.string(toast.group.id) { named.call("put_Group", 8, it) }
        }
        made
    }

    override fun remove(group: ToastGroup, tag: String) = unlessGone {
        WinRt.string(identity.aumid) { app ->
            WinRt.string(group.id) { g -> WinRt.string(tag) { t -> history.call("RemoveGroupedTagWithId", 8, t, g, app) } }
        }
    }

    override fun tags(group: ToastGroup): List<String> =
        // an IVectorView: GetAt is 6, get_Size is 7
        WinRt.string(identity.aumid) { historyList.get("GetHistoryWithId", 7, it) }.use { list ->
            val size = IntByReference().also { list.call("get_Size", 7, it) }.value
            (0 until size).mapNotNull { i ->
                list.get("GetAt", 6, i).use { toast ->
                    toast.query(IToastNotification2).use { named ->
                        if (WinRt.text("get_Group", named, 9) == group.id) WinRt.text("get_Tag", named, 7) else null
                    }
                }
            }
        }

    override fun clear() = unlessGone { WinRt.string(identity.aumid) { history.call("ClearWithId", 12, it) } }

    override fun close() {
        listOf(historyList, history, factory, notifier).forEach(ComRef::close)
        activator.close()
    }

    /** Asking about something Windows does not have (any more) is no failure: the user may have swept it away. */
    private inline fun unlessGone(block: () -> Unit) {
        try {
            block()
        } catch (e: HResultException) {
            if (e.code != ELEMENT_NOT_FOUND) throw e
        }
    }

    private companion object {
        const val MANAGER = "Windows.UI.Notifications.ToastNotificationManager"
        const val ELEMENT_NOT_FOUND = 0x80070490.toInt()
        val IToastNotificationManagerStatics = guid("{50AC103F-D235-4598-BBEF-98FE4D1A3AD4}")
        val IToastNotificationManagerStatics2 = guid("{7AB93C52-0E48-4750-BA9D-1A4113981847}")
        val IToastNotificationFactory = guid("{04124B20-82C6-4229-B109-FD9ED4662B53}")
        val IToastNotification2 = guid("{9DFB9FD1-143A-490E-90BF-B9FBA7132DE7}")
        val IToastNotificationHistory2 = guid("{3BC3D253-2F31-4092-9129-8AD5ABF067DA}")
        val IXmlDocument = guid("{F7F3A506-1E87-42D6-BCFB-B8C809FA5494}")
        val IXmlDocumentIO = guid("{6CD0E74E-EE65-4489-9EBF-CA43E87BA637}")
    }
}
