package dev.leash.personal.desktop.settings

import com.sun.jna.platform.win32.Crypt32Util
import com.sun.jna.platform.win32.Win32Exception
import java.util.Base64

/**
 * Seals the secrets of settings.json (the bridge token, the voice API key). A sealed value carries its scheme as a prefix, so
 * a value written by another box (or another Windows user, for DPAPI) opens to "" and the app asks to pair again instead of
 * using garbage.
 */
interface SecretBox {
    fun seal(plain: String): String
    fun open(sealed: String): String

    companion object {
        /** DPAPI on Windows; elsewhere (unit tests on a non-Windows JVM) the plain box. */
        fun forThisOs(): SecretBox =
            if (System.getProperty("os.name").orEmpty().startsWith("Windows")) DpapiSecretBox else PlainSecretBox
    }
}

/** Windows DPAPI (CryptProtectData), bound to the signed-in Windows user. */
object DpapiSecretBox : SecretBox {
    private const val PREFIX = "dpapi:"

    override fun seal(plain: String): String {
        if (plain.isEmpty()) return ""
        return PREFIX + Base64.getEncoder().encodeToString(Crypt32Util.cryptProtectData(plain.toByteArray(Charsets.UTF_8)))
    }

    override fun open(sealed: String): String {
        if (!sealed.startsWith(PREFIX)) return ""
        return try {
            String(Crypt32Util.cryptUnprotectData(Base64.getDecoder().decode(sealed.removePrefix(PREFIX))), Charsets.UTF_8)
        } catch (e: Win32Exception) {
            ""
        } catch (e: IllegalArgumentException) {
            ""
        }
    }
}

/** No encryption: only for JVMs without DPAPI. */
object PlainSecretBox : SecretBox {
    private const val PREFIX = "plain:"

    override fun seal(plain: String): String = if (plain.isEmpty()) "" else PREFIX + plain
    override fun open(sealed: String): String = if (sealed.startsWith(PREFIX)) sealed.removePrefix(PREFIX) else ""
}
