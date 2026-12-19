package dev.leash.personal.core

import kotlinx.serialization.Serializable

/**
 * What survives a restart. Serializable so a platform without a preferences store (the desktop's settings.json) writes the
 * whole thing and never drops a field added later.
 * The token is a secret: it lives in the app's private storage and is excluded from backups.
 */
@Serializable
data class Settings(
    val host: String = "",
    val port: Int = LeashLink.DEFAULT_PORT,
    val token: String = "",
    val bridgeName: String = "",
    /** Debug builds: talk to the scripted demo bridge instead of the bridge. */
    val useDemo: Boolean = false,
    /** What was typed but not sent in each conversation, by session id. */
    val drafts: Map<String, String> = emptyMap(),
    /** The one-time confirmations of the approve-everything modes (Antigravity's Turbo, Claude Code's Bypass permissions). */
    val turboConfirmed: Boolean = false,
    val bypassConfirmed: Boolean = false,
    /** Keep the connection alive in the background while a turn works (foreground service, ongoing notification). */
    val keepAlive: Boolean = true,
    /** The notification permission was asked for (once, at the first turn). */
    val notificationsAsked: Boolean = false,
    /** Feel & Ritual preferences synced with iOS Settings. */
    val hapticsEnabled: Boolean = true,
    val ignitionEnabled: Boolean = true,
    /** On-device ML Kit translation for Gemini thoughts (English -> target language). */
    val translateThoughts: Boolean = false,
    val translateTargetLang: String = "",
    /** Last selected agent in New Conversation. */
    val lastNewAgent: String = "agy",
    /** Persisted Chats list filter ("all" or agent id) and open folder ids (newline-separated). */
    val agentFilter: String = "all",
    val expandedFolders: String? = null,
    /** Team preferences (matching iOS RootView/SettingsView/TeamModel). */
    val teamTabs: Boolean = false,
    val showThreadSessions: Boolean = false,
    val teamSampleBoard: Boolean = false,
    val teamCustomRoles: Map<String, String> = emptyMap(),
    /** Real-time Gemini Live voice input preferences (API key kept in private app storage). */
    val voiceApiKey: String = "",
    val voiceMode: String = "smart",
    val voiceLocale: String = "auto",
    val voiceCustomVocabulary: String = "",
)

interface SettingsStore {
    suspend fun load(): Settings
    suspend fun save(settings: Settings)
}

class InMemorySettingsStore(var value: Settings = Settings()) : SettingsStore {
    var saves = 0
    override suspend fun load() = value
    override suspend fun save(settings: Settings) { value = settings; saves++ }
}
