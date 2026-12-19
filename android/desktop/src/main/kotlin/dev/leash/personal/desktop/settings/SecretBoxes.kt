package dev.leash.personal.desktop.settings

import com.sun.jna.platform.win32.Crypt32Util
import com.sun.jna.platform.win32.Win32Exception
import dev.leash.personal.core.SecretBox
import java.util.Base64

/**
 * The [SecretBox] for settings.json: DPAPI on Windows; elsewhere (unit tests on a non-Windows JVM) the plain box. A sealed value
 * carries its scheme as a prefix, so a value written by another box (or by another Windows user, for DPAPI) does not open and
 * the app asks to pair again instead of using garbage.
 */
fun desktopSecretBox(): SecretBox =
    if (System.getProperty("os.name").orEmpty().startsWith("Windows")) DpapiSecretBox else PlainSecretBox

/** Windows DPAPI (CryptProtectData), bound to the signed-in Windows user. */
object DpapiSecretBox : SecretBox {
    private const val PREFIX = "dpapi:"

    override fun encrypt(plain: String): String =
        PREFIX + Base64.getEncoder().encodeToString(Crypt32Util.cryptProtectData(plain.toByteArray(Charsets.UTF_8)))

    override fun decrypt(sealed: String): String? {
        if (!sealed.startsWith(PREFIX)) return null
        return try {
            String(Crypt32Util.cryptUnprotectData(Base64.getDecoder().decode(sealed.removePrefix(PREFIX))), Charsets.UTF_8)
        } catch (e: Win32Exception) {
            null
        } catch (e: IllegalArgumentException) {
            null
        }
    }
}

/** No encryption: only for JVMs without DPAPI. */
object PlainSecretBox : SecretBox {
    private const val PREFIX = "plain:"

    override fun encrypt(plain: String): String = PREFIX + plain
    override fun decrypt(sealed: String): String? = if (sealed.startsWith(PREFIX)) sealed.removePrefix(PREFIX) else null
}
