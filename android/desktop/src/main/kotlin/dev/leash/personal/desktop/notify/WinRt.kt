package dev.leash.personal.desktop.notify

import com.sun.jna.Callback
import com.sun.jna.CallbackReference
import com.sun.jna.Function
import com.sun.jna.Memory
import com.sun.jna.Native
import com.sun.jna.Pointer
import com.sun.jna.WString
import com.sun.jna.platform.win32.Guid
import com.sun.jna.ptr.IntByReference
import com.sun.jna.ptr.PointerByReference
import com.sun.jna.win32.StdCallLibrary

// The little of COM and the Windows Runtime that toasts need, through JNA.

internal class HResultException(what: String, val code: Int) : Exception("$what: 0x%08X".format(code))

internal fun check(what: String, hresult: Int) {
    if (hresult < 0) throw HResultException(what, hresult)
}

/** A reference this side owns: [close] releases it. Methods are called by their place in the interface's table. */
internal class ComRef(val pointer: Pointer) : AutoCloseable {
    fun call(what: String, slot: Int, vararg args: Any?) = check(what, invoke(slot, *args))

    /** A method whose last parameter hands back an interface. */
    fun get(what: String, slot: Int, vararg args: Any?): ComRef {
        val out = PointerByReference()
        call(what, slot, *args, out)
        return ComRef(out.value ?: throw HResultException(what, E_POINTER))
    }

    fun query(iid: Guid.GUID): ComRef = get("QueryInterface", 0, iid.pointer)

    override fun close() {
        invoke(2)
    }

    private fun invoke(slot: Int, vararg args: Any?): Int =
        Function.getFunction(pointer.getPointer(0).getPointer(slot.toLong() * Native.POINTER_SIZE), Function.ALT_CONVENTION)
            .invokeInt(arrayOf(pointer, *args))

    private companion object {
        const val E_POINTER = 0x80004003.toInt()
    }
}

/** An IID or CLSID with its memory filled in, ready to be passed by pointer. */
internal fun guid(text: String) = Guid.GUID(text).apply { write() }

internal object WinRt {
    /** The calling thread joins the multithreaded apartment (for good: it must outlive every reference). */
    fun joinApartment() = check("RoInitialize", Combase.INSTANCE.RoInitialize(RO_INIT_MULTITHREADED))

    fun factory(className: String, iid: Guid.GUID): ComRef = string(className) { name ->
        val out = PointerByReference()
        check("RoGetActivationFactory $className", Combase.INSTANCE.RoGetActivationFactory(name, iid.pointer, out))
        ComRef(out.value)
    }

    fun activate(className: String): ComRef = string(className) { name ->
        val out = PointerByReference()
        check("RoActivateInstance $className", Combase.INSTANCE.RoActivateInstance(name, out))
        ComRef(out.value)
    }

    /** [text] as an HSTRING while [block] runs. */
    fun <T> string(text: String, block: (Pointer?) -> T): T {
        val out = PointerByReference()
        check("WindowsCreateString", Combase.INSTANCE.WindowsCreateString(WString(text), text.length, out))
        return try {
            block(out.value)
        } finally {
            Combase.INSTANCE.WindowsDeleteString(out.value)
        }
    }

    /** The text of an HSTRING property. */
    fun text(what: String, ref: ComRef, slot: Int): String {
        val out = PointerByReference()
        ref.call(what, slot, out)
        val s = out.value ?: return ""   // the empty string is no string at all
        return try {
            Combase.INSTANCE.WindowsGetStringRawBuffer(s, null).getWideString(0)
        } finally {
            Combase.INSTANCE.WindowsDeleteString(s)
        }
    }

    private const val RO_INIT_MULTITHREADED = 1
}

/**
 * A COM object implemented here: [iid] with [methods] after IUnknown's three. It lives as long as this Kotlin object is held
 * (the counts Windows keeps are not needed), so its owner must hold it for as long as Windows may call.
 */
internal class LocalComObject(private val iid: Guid.GUID, methods: List<Callback>) {
    // held: JNA drops a callback nothing refers to, and Windows would call into nowhere
    private val table: List<Callback> = listOf(
        object : QueryInterface {
            override fun invoke(self: Pointer, wanted: Pointer, out: Pointer) = query(wanted, out)
        },
        object : Count { override fun invoke(self: Pointer) = 1 },
        object : Count { override fun invoke(self: Pointer) = 1 },
    ) + methods
    private val slots = Memory(table.size.toLong() * Native.POINTER_SIZE).also { m ->
        table.forEachIndexed { i, c -> m.setPointer(i.toLong() * Native.POINTER_SIZE, CallbackReference.getFunctionPointer(c)) }
    }
    val pointer: Pointer = Memory(Native.POINTER_SIZE.toLong()).also { it.setPointer(0, slots) }

    /** QueryInterface: this object as [wanted] into [out], or the error. */
    fun query(wanted: Pointer, out: Pointer): Int {
        val id = Guid.GUID(wanted)
        val known = id == IUNKNOWN || id == iid
        out.setPointer(0, if (known) pointer else null)
        return if (known) 0 else E_NOINTERFACE
    }

    interface QueryInterface : StdCallLibrary.StdCallCallback {
        fun invoke(self: Pointer, wanted: Pointer, out: Pointer): Int
    }

    /** AddRef and Release. */
    interface Count : StdCallLibrary.StdCallCallback {
        fun invoke(self: Pointer): Int
    }

    private companion object {
        val IUNKNOWN = guid("{00000000-0000-0000-C000-000000000046}")
        const val E_NOINTERFACE = 0x80004002.toInt()
    }
}

@Suppress("FunctionName")
internal interface Combase : StdCallLibrary {
    fun RoInitialize(type: Int): Int
    fun RoGetActivationFactory(className: Pointer?, iid: Pointer, out: PointerByReference): Int
    fun RoActivateInstance(className: Pointer?, out: PointerByReference): Int
    fun WindowsCreateString(text: WString, length: Int, out: PointerByReference): Int
    fun WindowsDeleteString(string: Pointer?): Int
    fun WindowsGetStringRawBuffer(string: Pointer, length: IntByReference?): Pointer
    fun CoRegisterClassObject(clsid: Pointer, factory: Pointer, context: Int, flags: Int, cookie: IntByReference): Int
    fun CoRevokeClassObject(cookie: Int): Int

    companion object {
        val INSTANCE: Combase by lazy { Native.load("combase", Combase::class.java) }
    }
}
