package com.sota.hexdecensor

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ApplicationInfo
import android.util.Log
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.InetSocketAddress
import java.net.Socket

/**
 * SingBoxBridge — Flutter MethodChannel handler.
 *
 * Translates Dart calls into in-process HexVpnService commands and streams
 * status updates back to Flutter via EventChannel.
 */
class SingBoxBridge(private val activity: MainActivity) {

    companion object {
        private const val TAG = "SingBoxBridge"
    }

    // Holds a pending MethodChannel.Result during VPN permission flow
    internal var pendingResult: MethodChannel.Result? = null

    @Volatile
    private var currentLatencyMs = -1

    private val coroutineScope = CoroutineScope(Dispatchers.IO + SupervisorJob())
    private var registeredReceiver: BroadcastReceiver? = null
    private var activeEventSink: EventChannel.EventSink? = null

    // ── EventChannel stream handler ──────────────────────────────────────────

    val eventStreamHandler = object : EventChannel.StreamHandler {
        override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
            activeEventSink = events
            unregisterStatusReceiver()

            val receiver = object : BroadcastReceiver() {
                override fun onReceive(context: Context, intent: Intent) {
                    val status = intent.getStringExtra(HexVpnService.EXTRA_STATUS) ?: "stopped"
                    val error = intent.getStringExtra(HexVpnService.EXTRA_ERROR)
                    if (status == "stopped") {
                        currentLatencyMs = -1
                    }
                    if (isDebuggable()) {
                        Log.i(TAG, "status=$status error=${error ?: ""}")
                    }
                    val map = snapshotToMap(VpnRuntimeState.currentSnapshot())
                    val sink = activeEventSink ?: return
                    activity.runOnUiThread { sink.success(map) }
                }
            }
            val filter = IntentFilter(HexVpnService.BROADCAST_STATUS)
            ContextCompat.registerReceiver(
                activity,
                receiver,
                filter,
                ContextCompat.RECEIVER_NOT_EXPORTED,
            )
            registeredReceiver = receiver

            val snapshot = getStatusMap()
            activity.runOnUiThread { activeEventSink?.success(snapshot) }
        }

        override fun onCancel(arguments: Any?) {
            unregisterStatusReceiver()
            activeEventSink = null
        }
    }

    // ── MethodChannel handlers ───────────────────────────────────────────────

    fun startService(
        sessionId: String,
        configJson: String,
        splitMode: String,
        packageNames: List<String>,
        privateDnsServer: String?,
        privateDnsHostname: String?,
        notificationRegion: String?,
        connectionMode: String,
        offlineDeblockSettings: String?,
        offlineDeblockRuntimeBundle: String?,
        result: MethodChannel.Result?,
    ) {
        try {
            val (server, protocol) = if (connectionMode == "offline_deblock") {
                "local" to "offline_deblock"
            } else {
                extractTargetFromConfig(configJson)
            }

            VpnRuntimeState.updateSnapshot { prev ->
                prev.copy(
                    status = "connecting",
                    sessionId = sessionId,
                    mode = connectionMode,
                    server = server,
                    protocol = protocol,
                    region = notificationRegion?.trim().orEmpty(),
                    error = "",
                    errorCode = "",
                    stage = "start",
                )
            }

            cacheQuickToggleStartPayload(
                configJson = configJson,
                splitMode = splitMode,
                packageNames = packageNames,
                privateDnsServer = privateDnsServer,
                privateDnsHostname = privateDnsHostname,
                notificationRegion = notificationRegion,
                connectionMode = connectionMode,
                offlineDeblockSettings = offlineDeblockSettings,
                offlineDeblockRuntimeBundle = offlineDeblockRuntimeBundle,
            )

            val payload = VpnStartPayload(
                sessionId = sessionId,
                configJson = configJson,
                splitMode = splitMode,
                packageNames = packageNames,
                privateDnsServer = privateDnsServer,
                privateDnsHostname = privateDnsHostname,
                notificationRegion = notificationRegion,
                connectionMode = connectionMode,
                offlineDeblockSettings = offlineDeblockSettings,
                offlineDeblockRuntimeBundle = offlineDeblockRuntimeBundle,
            )
            VpnRuntimeState.stageStartPayload(payload)

            val intent = Intent(activity, HexVpnService::class.java).apply {
                action = HexVpnService.ACTION_START
            }
            activity.startForegroundService(intent)

            if (isDebuggable()) {
                Log.i(TAG, "startService sessionId=$sessionId server=$server protocol=$protocol")
            }
            result?.success(true)
        } catch (e: Exception) {
            Log.e(TAG, "startService failed", e)
            result?.error("START_FAILED", e.message, null)
        }
    }

    private fun cacheQuickToggleStartPayload(
        configJson: String,
        splitMode: String,
        packageNames: List<String>,
        privateDnsServer: String?,
        privateDnsHostname: String?,
        notificationRegion: String?,
        connectionMode: String,
        offlineDeblockSettings: String?,
        offlineDeblockRuntimeBundle: String?,
    ) {
        val prefs = PrefsHelper.getEncryptedPrefsOrNull(activity, HexVpnService.QUICK_TOGGLE_PREFS)
            ?: return
        prefs.edit()
            .putString(HexVpnService.QUICK_TOGGLE_CONFIG, configJson)
            .putString(HexVpnService.QUICK_TOGGLE_SPLIT_MODE, splitMode)
            .putStringSet(HexVpnService.QUICK_TOGGLE_PACKAGE_LIST, packageNames.toSet())
            .putString(HexVpnService.QUICK_TOGGLE_DNS_SERVER, privateDnsServer)
            .putString(HexVpnService.QUICK_TOGGLE_DNS_HOSTNAME, privateDnsHostname)
            .putString(HexVpnService.QUICK_TOGGLE_NOTIFICATION_REGION, notificationRegion)
            .putString(HexVpnService.QUICK_TOGGLE_CONNECTION_MODE, connectionMode)
            .putString(HexVpnService.QUICK_TOGGLE_OFFLINE_DEBLOCK_SETTINGS, offlineDeblockSettings)
            .putString(
                HexVpnService.QUICK_TOGGLE_OFFLINE_DEBLOCK_RUNTIME_BUNDLE,
                offlineDeblockRuntimeBundle,
            )
            .apply()
    }

    fun stop(result: MethodChannel.Result) {
        try {
            if (!VpnRuntimeState.isActive && VpnRuntimeState.currentService() == null) {
                VpnRuntimeState.updateSnapshot { prev ->
                    prev.copy(status = "stopped", server = "", protocol = "", error = "", errorCode = "", stage = "stopped")
                }
                result.success(true)
                return
            }
            val intent = Intent(activity, HexVpnService::class.java).apply {
                action = HexVpnService.ACTION_STOP
            }
            activity.startService(intent)
            result.success(true)
        } catch (e: Exception) {
            Log.e(TAG, "stop failed", e)
            result.error("STOP_FAILED", e.message, null)
        }
    }

    fun isRunning(): Boolean {
        if (VpnRuntimeState.isActive) return true
        val status = VpnRuntimeState.currentSnapshot().status
        return status == "connected" || status == "connecting"
    }

    fun getStatusMap(): Map<String, Any> {
        return snapshotToMap(VpnRuntimeState.currentSnapshot())
    }

    fun testLatency(server: String, port: Int, result: MethodChannel.Result) {
        coroutineScope.launch {
            val ms = measureTcpLatency(server, port)
            // Only update active connection latency if measuring the currently active server.
            val activeServer = VpnRuntimeState.currentSnapshot().server
            if (activeServer.isNotEmpty() && activeServer.equals(server, ignoreCase = true)) {
                currentLatencyMs = ms
            }
            withContext(Dispatchers.Main) {
                try {
                    result.success(ms)
                } catch (_: Exception) {
                }
            }
        }
    }

    fun dispose() {
        unregisterStatusReceiver()
        activeEventSink = null
        pendingResult = null
        coroutineScope.cancel()
    }

    // ── Helpers ──────────────────────────────────────────────────────────────

    private fun unregisterStatusReceiver() {
        registeredReceiver?.let {
            try {
                activity.unregisterReceiver(it)
            } catch (_: Exception) {
            }
        }
        registeredReceiver = null
    }

    private fun snapshotToMap(snap: VpnStatusSnapshot): Map<String, Any> {
        val effectiveStatus = if (snap.status == "stopped" && VpnRuntimeState.isActive) {
            "connected"
        } else {
            snap.status
        }
        return mapOf(
            "status" to effectiveStatus,
            "server" to snap.server,
            "protocol" to snap.protocol,
            "mode" to snap.mode,
            "sessionId" to snap.sessionId,
            "latencyMs" to currentLatencyMs,
            "error" to snap.error,
            "errorCode" to snap.errorCode,
            "stage" to snap.stage,
            "networkEventId" to snap.networkEventId,
            "networkInterface" to snap.networkInterface,
            "networkTransport" to snap.networkTransport,
        )
    }

    private fun measureTcpLatency(host: String, port: Int): Int {
        return try {
            if (host.isBlank() || port !in 1..65535) return -1
            val start = System.currentTimeMillis()
            Socket().use { socket ->
                // When VPN is active, protect the probe socket so RTT is measured
                // directly against the proxy server rather than looping through TUN.
                VpnRuntimeState.currentService()?.protect(socket)
                socket.connect(InetSocketAddress(host, port), 5000)
                (System.currentTimeMillis() - start).toInt()
            }
        } catch (_: Exception) {
            -1
        }
    }

    private fun extractTargetFromConfig(configJson: String): Pair<String, String> {
        return try {
            val root = JSONObject(configJson)
            val outbounds = root.optJSONArray("outbounds")
            if (outbounds != null) {
                for (i in 0 until outbounds.length()) {
                    val outbound = outbounds.optJSONObject(i) ?: continue
                    val tag = outbound.optString("tag")
                    if (tag == "proxy" || tag == "proxy-1") {
                        val server = outbound.optString("server", "")
                        val type = outbound.optString("type", "")
                        if (server.isNotEmpty() || type.isNotEmpty()) {
                            return server to type
                        }
                    }
                }
            }
            val endpoints = root.optJSONArray("endpoints")
            if (endpoints != null) {
                for (i in 0 until endpoints.length()) {
                    val endpoint = endpoints.optJSONObject(i) ?: continue
                    val tag = endpoint.optString("tag")
                    if (tag == "proxy" || tag == "proxy-1") {
                        val peers = endpoint.optJSONArray("peers")
                        val firstPeer = peers?.optJSONObject(0)
                        val server = firstPeer?.optString("address", "") ?: ""
                        return server to endpoint.optString("type", "wireguard")
                    }
                }
            }
            "" to ""
        } catch (e: Exception) {
            Log.w(TAG, "Unable to parse outbound target from config", e)
            "" to ""
        }
    }

    private fun isDebuggable(): Boolean {
        return (activity.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
    }
}
