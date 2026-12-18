package dev.leash.personal.core

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.launch

internal suspend fun AppModel.refreshQuotaImpl(force: Boolean) {
    if (!s.isConnected) return
    quotaRefreshedAtMs = Clock.now()
    val ids = if (s.agents.isEmpty()) listOf("agy") else s.agents.map { it.id }
    ids.map { id -> scope.launch { refreshQuota(id, force) } }.joinAll()
}

internal suspend fun AppModel.refreshQuotaForAgentImpl(agent: String, force: Boolean) {
    try {
        val r = link.call("bridge/quota", jsonObj("force" to force, "agent" to agent), 75_000)
        QuotaInfo.parse(r["quota"])?.let { q -> set { copy(quotas = quotas + (agent to q)) } }
        val err = r["error"].string
        set { copy(quotaErrors = if (err != null) quotaErrors + (agent to Problem(err)) else quotaErrors - agent) }
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        set { copy(quotaErrors = quotaErrors + (agent to e.toProblem())) }
    }
}

internal suspend fun AppModel.refreshUsageImpl(period: UsagePeriod, agent: String?): UsageReport? {
    if (!s.isConnected) return null
    set { copy(usageLoading = true, usageError = null) }
    return try {
        val params = linkedMapOf<String, Any?>("period" to period.wire)
        if (agent != null) params["agent"] = agent
        val r = link.call("bridge/usage", j(params), 30_000)
        val report = UsageReport.parse(r)
        if (report != null && agent == null) {
            set { copy(usageReports = usageReports + (period to report), usageSupported = true, usageError = null) }
        } else if (report != null) {
            set { copy(usageSupported = true, usageError = null) }
        }
        report
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        set { copy(usageError = e.toProblem()) }
        null
    } finally {
        set { copy(usageLoading = false) }
    }
}

internal suspend fun AppModel.commitQuotaBudgetImpl(key: String, adjustment: QuotaBudgetAdjustment) {
    previewQuotaBudget(key, adjustment)
    if (!s.isConnected) return
    val params = linkedMapOf<String, Any?>("key" to key)
    when (adjustment) {
        QuotaBudgetAdjustment.Auto -> params["mode"] = "auto"
        is QuotaBudgetAdjustment.Custom -> {
            params["mode"] = "custom"
            params["usd"] = adjustment.usd
        }
    }
    try {
        link.call("bridge/usageBudget", j(params), 15_000)
        set { copy(quotaBudgetDrafts = quotaBudgetDrafts - key, usageVersion = usageVersion + 1) }
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        set { copy(usageError = e.toProblem()) }
    }
}

internal suspend fun AppModel.browseImpl(path: String?, agent: String): BrowseResult {
    val params = linkedMapOf<String, Any?>("agent" to agent)
    if (path != null) params["path"] = path
    val r = link.call("bridge/browse", j(params))
    return BrowseResult(
        r["path"].string ?: "",
        r["parent"].string,
        r["isGit"].bool ?: false,
        (r["dirs"].array ?: emptyList()).mapNotNull { it.string },
        (r["files"].array ?: emptyList()).mapNotNull { it.string },
    )
}

internal suspend fun AppModel.readFileImpl(path: String, agent: String): Triple<String?, Boolean, Boolean> {
    val r = link.call("bridge/readFile", jsonObj("path" to path, "agent" to agent), 60_000)
    return Triple(r["text"].string, r["truncated"].bool ?: false, r["binary"].bool ?: false)
}

internal suspend fun AppModel.awaitConnectionImpl(timeoutMs: Long): Boolean {
    if (!s.isConfigured) return false
    if (s.isConnected) return true
    link.ensureConnected()
    var waited = 0L
    while (waited < timeoutMs) {
        delay(100); waited += 100
        if (s.isConnected) return true
        if (s.connection is LinkState.Failed) return false
    }
    return s.isConnected
}

internal suspend fun AppModel.answerImpl(key: String, optionId: String?): RemoteOutcome {
    if (!awaitConnection()) return RemoteOutcome.BridgeUnreachable
    if (key !in s.pending) return RemoteOutcome.AlreadyAnswered
    val outcome = if (optionId != null) jsonObj("outcome" to "selected", "optionId" to optionId) else jsonObj("outcome" to "cancelled")
    return try {
        link.replyConfirmed(key, jsonObj("outcome" to outcome))
        RemoteOutcome.Done
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        val code = (e as? BridgeError)?.code
        when (code) {
            BridgeError.ALREADY_RESOLVED -> { set { copy(pending = pending - key) }; RemoteOutcome.AlreadyAnswered }
            BridgeError.CLOSED, BridgeError.TIMEOUT -> RemoteOutcome.BridgeUnreachable
            else -> RemoteOutcome.Failed
        }
    }
}
