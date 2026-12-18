package dev.leash.personal.core

import android.content.Context
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.intPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import kotlinx.coroutines.flow.first
import kotlinx.serialization.json.JsonElement

private val Context.leashStore by preferencesDataStore(name = "leash")

/** Preferences DataStore under the app's private files dir (data extraction rules exclude it from backup and transfer). */
class DataStoreSettings(private val context: Context) : SettingsStore {
    private object K {
        val host = stringPreferencesKey("host")
        val port = intPreferencesKey("port")
        val token = stringPreferencesKey("token")
        val bridgeName = stringPreferencesKey("bridgeName")
        val useDemo = booleanPreferencesKey("useDemo")
        val drafts = stringPreferencesKey("drafts")
        val turboConfirmed = booleanPreferencesKey("turboConfirmed")
        val bypassConfirmed = booleanPreferencesKey("bypassConfirmed")
        val keepAlive = booleanPreferencesKey("keepAlive")
        val notificationsAsked = booleanPreferencesKey("notificationsAsked")
        val hapticsEnabled = booleanPreferencesKey("hapticsEnabled")
        val ignitionEnabled = booleanPreferencesKey("ignitionEnabled")
        val translateThoughts = booleanPreferencesKey("translateThoughts")
        val translateTargetLang = stringPreferencesKey("translateTargetLang")
        val lastNewAgent = stringPreferencesKey("lastNewAgent")
        val agentFilter = stringPreferencesKey("agentFilter")
        val expandedFolders = stringPreferencesKey("expandedFolders")
        val teamTabs = booleanPreferencesKey("teamTabs")
        val showThreadSessions = booleanPreferencesKey("showThreadSessions")
        val teamSampleBoard = booleanPreferencesKey("teamSampleBoard")
        val teamCustomRoles = stringPreferencesKey("teamCustomRoles")
        val voiceApiKey = stringPreferencesKey("voiceApiKey")
        val voiceMode = stringPreferencesKey("voiceMode")
        val voiceLocale = stringPreferencesKey("voiceLocale")
        val voiceCustomVocabulary = stringPreferencesKey("voiceCustomVocabulary")
    }

    override suspend fun load(): Settings {
        val p: Preferences = context.leashStore.data.first()
        return Settings(
            host = p[K.host] ?: "",
            port = p[K.port] ?: LeashLink.DEFAULT_PORT,
            token = p[K.token] ?: "",
            bridgeName = p[K.bridgeName] ?: "",
            useDemo = p[K.useDemo] ?: false,
            drafts = decode(p[K.drafts]).obj?.mapNotNull { (k, v) -> v.string?.let { k to it } }?.toMap() ?: emptyMap(),
            turboConfirmed = p[K.turboConfirmed] ?: false,
            bypassConfirmed = p[K.bypassConfirmed] ?: false,
            keepAlive = p[K.keepAlive] ?: true,
            notificationsAsked = p[K.notificationsAsked] ?: false,
            hapticsEnabled = p[K.hapticsEnabled] ?: true,
            ignitionEnabled = p[K.ignitionEnabled] ?: true,
            translateThoughts = p[K.translateThoughts] ?: false,
            translateTargetLang = p[K.translateTargetLang] ?: "",
            lastNewAgent = p[K.lastNewAgent] ?: "agy",
            agentFilter = p[K.agentFilter] ?: "all",
            expandedFolders = p[K.expandedFolders],
            teamTabs = p[K.teamTabs] ?: false,
            showThreadSessions = p[K.showThreadSessions] ?: false,
            teamSampleBoard = p[K.teamSampleBoard] ?: false,
            teamCustomRoles = decode(p[K.teamCustomRoles]).obj?.mapNotNull { (k, v) -> v.string?.let { k to it } }?.toMap() ?: emptyMap(),
            voiceApiKey = p[K.voiceApiKey] ?: "",
            voiceMode = p[K.voiceMode] ?: "smart",
            voiceLocale = p[K.voiceLocale] ?: "auto",
            voiceCustomVocabulary = p[K.voiceCustomVocabulary] ?: "",
        )
    }

    override suspend fun save(settings: Settings) {
        context.leashStore.edit { p ->
            p[K.host] = settings.host
            p[K.port] = settings.port
            p[K.token] = settings.token
            p[K.bridgeName] = settings.bridgeName
            p[K.useDemo] = settings.useDemo
            p[K.drafts] = j(settings.drafts).encoded()
            p[K.turboConfirmed] = settings.turboConfirmed
            p[K.bypassConfirmed] = settings.bypassConfirmed
            p[K.keepAlive] = settings.keepAlive
            p[K.notificationsAsked] = settings.notificationsAsked
            p[K.hapticsEnabled] = settings.hapticsEnabled
            p[K.ignitionEnabled] = settings.ignitionEnabled
            p[K.translateThoughts] = settings.translateThoughts
            p[K.translateTargetLang] = settings.translateTargetLang
            p[K.lastNewAgent] = settings.lastNewAgent
            p[K.agentFilter] = settings.agentFilter
            val exp = settings.expandedFolders
            if (exp == null) p.remove(K.expandedFolders) else p[K.expandedFolders] = exp
            p[K.teamTabs] = settings.teamTabs
            p[K.showThreadSessions] = settings.showThreadSessions
            p[K.teamSampleBoard] = settings.teamSampleBoard
            p[K.teamCustomRoles] = j(settings.teamCustomRoles).encoded()
            p[K.voiceApiKey] = settings.voiceApiKey
            p[K.voiceMode] = settings.voiceMode
            p[K.voiceLocale] = settings.voiceLocale
            p[K.voiceCustomVocabulary] = settings.voiceCustomVocabulary
        }
    }

    private fun decode(s: String?): JsonElement? = s?.let { runCatching { parseJson(it) }.getOrNull() }
}
