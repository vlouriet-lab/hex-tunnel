package com.sota.hexdecensor

import java.lang.ref.WeakReference
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * In-process VPN runtime state shared between HexVpnService, SingBoxBridge,
 * MainActivity, and QuickToggleTileService (all running in the main process).
 *
 * Avoids Binder Intent size limits (1 MB) and keeps config secrets out of
 * Intent extras while providing instant, thread-safe status reads.
 */
data class VpnStartPayload(
    val sessionId: String,
    val configJson: String,
    val splitMode: String,
    val packageNames: List<String>,
    val privateDnsServer: String?,
    val privateDnsHostname: String?,
    val notificationRegion: String?,
    val connectionMode: String,
    val offlineDeblockSettings: String?,
    val offlineDeblockRuntimeBundle: String?,
)

data class VpnStatusSnapshot(
    val status: String = "stopped",
    val sessionId: String = "",
    val mode: String = "tunnel",
    val server: String = "",
    val protocol: String = "",
    val region: String = "",
    val error: String = "",
    val errorCode: String = "",
    val stage: String = "",
    val networkEventId: Long = 0L,
    val networkInterface: String = "",
    val networkTransport: String = "",
)

object VpnRuntimeState {
    private val active = AtomicBoolean(false)
    private val pendingPayload = AtomicReference<VpnStartPayload?>(null)
    private val snapshot = AtomicReference(VpnStatusSnapshot())
    private val serviceRef = AtomicReference<WeakReference<HexVpnService>?>(null)

    val isActive: Boolean
        get() = active.get()

    fun setActive(value: Boolean) {
        active.set(value)
    }

    fun attachService(service: HexVpnService?) {
        serviceRef.set(if (service != null) WeakReference(service) else null)
    }

    fun currentService(): HexVpnService? = serviceRef.get()?.get()

    fun stageStartPayload(payload: VpnStartPayload) {
        pendingPayload.set(payload)
    }

    fun takeStartPayload(): VpnStartPayload? = pendingPayload.getAndSet(null)

    fun currentSnapshot(): VpnStatusSnapshot = snapshot.get()

    fun updateSnapshot(transform: (VpnStatusSnapshot) -> VpnStatusSnapshot): VpnStatusSnapshot {
        while (true) {
            val prev = snapshot.get()
            val next = transform(prev)
            if (snapshot.compareAndSet(prev, next)) {
                return next
            }
        }
    }
}
