package dev.leash.personal.core

/** Debug builds without the Tailnet AAR: the scripted node from :shared ([DemoTailnetNode]). */
object DemoTailnet {
    fun create(): TailnetNode? = DemoTailnetNode()
}
