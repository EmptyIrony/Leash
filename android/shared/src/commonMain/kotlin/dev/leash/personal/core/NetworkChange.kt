package dev.leash.personal.core

/**
 * Decides from the device's default-network callbacks whether there is a reason to doubt the bridge connection
 * ([BridgeLink.networkChanged]): the first network seen is nothing new (the connection is made at launch), another network or
 * the same one coming back after a loss is. The old socket is often dead then without having noticed.
 */
class NetworkChange {
    private var current: Any? = null
    private var lost = false

    /** The default network is [network] now; true when that is a change for the connection. */
    fun available(network: Any): Boolean {
        val changed = current != null && (current != network || lost)
        current = network
        lost = false
        return changed
    }

    fun lost(network: Any) { if (network == current) lost = true }
}
