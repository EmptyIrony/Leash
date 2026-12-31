package dev.leash.personal.core

import dev.leash.personal.core.protocol.BrowseParams
import dev.leash.personal.core.protocol.BrowseResult
import dev.leash.personal.core.protocol.FileText
import dev.leash.personal.core.protocol.ReadFileParams
import dev.leash.personal.core.protocol.QuotaParams
import dev.leash.personal.core.protocol.decodeResult
import dev.leash.personal.core.protocol.QuotaBudgetMode
import dev.leash.personal.core.protocol.QuotaResult
import dev.leash.personal.core.protocol.UsageBudgetParams
import dev.leash.personal.core.protocol.UsagePeriod
import dev.leash.personal.core.protocol.UsageQueryParams
import dev.leash.personal.core.protocol.UsageReport
import dev.leash.personal.core.protocol.decodeProtocol
import dev.leash.personal.core.protocol.toProtocolJson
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
        val r = link.call("bridge/quota", QuotaParams(force, agent).toProtocolJson(), 75_000)
        val result = decodeProtocol<QuotaResult>(r, "bridge/quota result") ?: QuotaResult()
        result.quota?.let { q -> set { copy(quotas = quotas + (agent to q)) } }
        val err = result.error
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
        val r = link.call("bridge/usage", UsageQueryParams(period, agent).toProtocolJson(), 30_000)
        val report = decodeProtocol<UsageReport>(r, "usage report")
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
    val params = when (adjustment) {
        QuotaBudgetAdjustment.Auto -> UsageBudgetParams(key, QuotaBudgetMode.Auto)
        is QuotaBudgetAdjustment.Custom -> UsageBudgetParams(key, QuotaBudgetMode.Custom, adjustment.usd)
    }
    try {
        link.call("bridge/usageBudget", params.toProtocolJson(), 15_000)
        set { copy(quotaBudgetDrafts = quotaBudgetDrafts - key, usageVersion = usageVersion + 1) }
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        set { copy(usageError = e.toProblem()) }
    }
}

internal suspend fun AppModel.browseImpl(path: String?, agent: String, sessionId: String? = null): BrowseResult =
    decodeResult(link.call("bridge/browse", BrowseParams(path = path, sessionId = sessionId, agent = agent).toProtocolJson()), "bridge/browse result")

internal suspend fun AppModel.readFileImpl(path: String, agent: String, sessionId: String?): Triple<String?, Boolean, Boolean> {
    val r = decodeResult<FileText>(link.call("bridge/readFile", ReadFileParams(path = path, sessionId = sessionId, agent = agent).toProtocolJson(), 60_000), "bridge/readFile result")
    return Triple(r.text, r.truncated, r.binary)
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
