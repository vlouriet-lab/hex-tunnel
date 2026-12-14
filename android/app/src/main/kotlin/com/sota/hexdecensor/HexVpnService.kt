package com.sota.hexdecensor

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.VpnService
import android.os.Build
import android.os.IBinder
import android.os.ParcelFileDescriptor
import android.service.quicksettings.TileService
import android.util.Log
import androidx.core.app.NotificationCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONObject
import java.net.Inet4Address
import java.net.InetAddress
import java.util.concurrent.atomic.AtomicLong

/**
 * HexVpnService — Android VpnService that manages the sing-box TUN tunnel.
 *
 * Runs in the main application process for reliable in-process state sharing
 * with SingBoxBridge and QuickToggleTileService. All start/stop/restart commands
 * are serialized via [lifecycleMutex] so rapid reconnects or routing changes
 * never race or drop commands.
 */
class HexVpnService : VpnService() {

    private enum class TunnelState {
        STOPPED,
        CONNECTING,
        CONNECTED,
        STOPPING,
    }

    companion object {
        private const val TAG = "HexVpnService"
        const val NOTIFICATION_ID = 1001
        const val CHANNEL_ID = "hex_decensor_vpn"
        const val ACTION_START = "com.sota.hexdecensor.START_VPN"
        const val ACTION_STOP = "com.sota.hexdecensor.STOP_VPN"
        const val EXTRA_CONFIG = "config_json"
        const val EXTRA_SESSION_ID = "session_id"
        const val EXTRA_SPLIT_MODE = "split_mode"
        const val EXTRA_PACKAGE_LIST = "package_list"
        const val EXTRA_DNS_SERVER = "dns_server"
        const val EXTRA_DNS_HOSTNAME = "dns_hostname"
        const val EXTRA_NOTIFICATION_REGION = "notification_region"
        const val EXTRA_CONNECTION_MODE = "connection_mode"
        const val EXTRA_OFFLINE_DEBLOCK_SETTINGS = "offline_deblock_settings"
        const val EXTRA_OFFLINE_DEBLOCK_RUNTIME_BUNDLE = "offline_deblock_runtime_bundle"

        const val QUICK_TOGGLE_PREFS = "hex_quick_toggle"
        const val QUICK_TOGGLE_LAST_STATUS = "last_status"
        const val QUICK_TOGGLE_LAST_REGION = "last_region"
        const val QUICK_TOGGLE_CONFIG = "config_json"
        const val QUICK_TOGGLE_SPLIT_MODE = "split_mode"
        const val QUICK_TOGGLE_PACKAGE_LIST = "package_list"
        const val QUICK_TOGGLE_DNS_SERVER = "dns_server"
        const val QUICK_TOGGLE_DNS_HOSTNAME = "dns_hostname"
        const val QUICK_TOGGLE_CONNECTION_MODE = "connection_mode"
        const val QUICK_TOGGLE_OFFLINE_DEBLOCK_SETTINGS = "offline_deblock_settings"
        const val QUICK_TOGGLE_OFFLINE_DEBLOCK_RUNTIME_BUNDLE = "offline_deblock_runtime_bundle"
        const val QUICK_TOGGLE_NOTIFICATION_REGION = "notification_region"

        // Broadcast actions sent back to SingBoxBridge
        const val BROADCAST_STATUS = "com.sota.hexdecensor.STATUS"
        const val EXTRA_STATUS = "status" // "connecting" | "connected" | "stopped" | "error"
        const val EXTRA_ERROR = "error"
        const val EXTRA_ERROR_CODE = "errorCode"
        const val EXTRA_STAGE = "stage"
        const val EXTRA_NETWORK_EVENT_ID = "networkEventId"
        const val EXTRA_NETWORK_INTERFACE = "networkInterface"
        const val EXTRA_NETWORK_TRANSPORT = "networkTransport"

        // TUN interface parameters
        private const val TUN_MTU = 1400
        private const val TUN_ADDR_V4 = "172.19.0.1"
        private const val TUN_PREFIX_V4 = 30
        private const val TUN_ADDR_V6 = "fdfe:dcba:9876::1"
        private const val TUN_PREFIX_V6 = 126
        private const val DNS_RESOLVE_TIMEOUT_MS = 3_000L
    }

    private val serviceScope = CoroutineScope(Dispatchers.IO + SupervisorJob())
    private val lifecycleMutex = Mutex()
    private var tunInterface: ParcelFileDescriptor? = null
    private var singBoxController: SingBoxController? = null
    private var tlsTricksProxy: TlsTricksSocksProxy? = null

    @Volatile
    private var connectionMode: String = "tunnel"
    @Volatile
    private var currentSessionId: String = ""
    @Volatile
    private var notificationRegionLabel: String = ""
    @Volatile
    private var tunnelState: TunnelState = TunnelState.STOPPED

    private val networkEventCounter = AtomicLong(0L)
    private val generationCounter = AtomicLong(0L)

    // ── Lifecycle ────────────────────────────────────────────────────────────

    override fun onCreate() {
        super.onCreate()
        VpnRuntimeState.attachService(this)
        notificationRegionLabel = getString(R.string.vpn_notification_region_unknown)
        createNotificationChannel()
    }

    override fun onBind(intent: Intent?): IBinder? = super.onBind(intent)

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent == null) {
            // System restarted the service without a start payload; ensure clean stopped state.
            Log.w(TAG, "onStartCommand received null intent; stopping cleanly")
            VpnRuntimeState.setActive(false)
            broadcastStatus("stopped", null, stage = "system_restart")
            stopSelf()
            return START_NOT_STICKY
        }

        return when (intent.action) {
            ACTION_START -> {
                val payload = VpnRuntimeState.takeStartPayload() ?: payloadFromIntent(intent)
                notificationRegionLabel = normalizeNotificationRegion(payload.notificationRegion)
                connectionMode = payload.connectionMode
                currentSessionId = payload.sessionId

                // Satisfy Android's startForegroundService() 5-second contract immediately.
                startVpnForeground(initialNotificationText())

                if (payload.configJson.isBlank()) {
                    VpnRuntimeState.setActive(false)
                    broadcastStatus(
                        "error",
                        "Empty VPN config",
                        errorCode = "config_missing",
                        stage = "start",
                    )
                    stopForeground(STOP_FOREGROUND_REMOVE)
                    stopSelf()
                    return START_NOT_STICKY
                }

                val gen = generationCounter.incrementAndGet()
                serviceScope.launch {
                    lifecycleMutex.withLock {
                        // If a newer start/stop arrived while waiting for the lock, skip stale start.
                        if (gen != generationCounter.get()) {
                            return@withLock
                        }
                        if (tunnelState != TunnelState.STOPPED) {
                            Log.i(TAG, "Restarting active tunnel for sessionId=${payload.sessionId}")
                            teardownTunnelLocked()
                        }
                        tunnelState = TunnelState.CONNECTING
                        VpnRuntimeState.setActive(true)
                        startTunnelLocked(payload, gen)
                    }
                }
                START_NOT_STICKY
            }

            ACTION_STOP -> {
                val gen = generationCounter.incrementAndGet()
                serviceScope.launch {
                    lifecycleMutex.withLock {
                        stopTunnelLocked(stopService = (gen == generationCounter.get()))
                    }
                }
                START_NOT_STICKY
            }

            else -> {
                stopSelf()
                START_NOT_STICKY
            }
        }
    }

    override fun onRevoke() {
        super.onRevoke()
        generationCounter.incrementAndGet()
        serviceScope.launch {
            lifecycleMutex.withLock {
                stopTunnelLocked(stopService = true)
            }
        }
    }

    override fun onDestroy() {
        VpnRuntimeState.attachService(null)
        VpnRuntimeState.setActive(false)
        teardownTunnelSync()
        tunnelState = TunnelState.STOPPED
        super.onDestroy()
        serviceScope.cancel()
    }

    private fun payloadFromIntent(intent: Intent): VpnStartPayload {
        return VpnStartPayload(
            sessionId = intent.getStringExtra(EXTRA_SESSION_ID) ?: "unknown",
            configJson = intent.getStringExtra(EXTRA_CONFIG) ?: "",
            splitMode = intent.getStringExtra(EXTRA_SPLIT_MODE) ?: "off",
            packageNames = intent.getStringArrayListExtra(EXTRA_PACKAGE_LIST) ?: arrayListOf(),
            privateDnsServer = intent.getStringExtra(EXTRA_DNS_SERVER),
            privateDnsHostname = intent.getStringExtra(EXTRA_DNS_HOSTNAME),
            notificationRegion = intent.getStringExtra(EXTRA_NOTIFICATION_REGION),
            connectionMode = intent.getStringExtra(EXTRA_CONNECTION_MODE) ?: "tunnel",
            offlineDeblockSettings = intent.getStringExtra(EXTRA_OFFLINE_DEBLOCK_SETTINGS),
            offlineDeblockRuntimeBundle = intent.getStringExtra(EXTRA_OFFLINE_DEBLOCK_RUNTIME_BUNDLE),
        )
    }

    // ── Tunnel management (always invoked under lifecycleMutex) ──────────────

    private suspend fun startTunnelLocked(payload: VpnStartPayload, generation: Long) {
        val startMs = System.currentTimeMillis()
        try {
            Log.i(TAG, "Starting tunnel sessionId=$currentSessionId mode=$connectionMode")
            broadcastStatus("connecting", null, stage = "tun_establish")

            if (connectionMode == "offline_deblock") {
                logOfflineDeblockRuntimeBundle(payload.offlineDeblockRuntimeBundle)
            }

            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            @Suppress("DEPRECATION")
            val underlyingNetworksBeforeVpn: Array<Network> = cm.allNetworks.filter { network ->
                val caps = cm.getNetworkCapabilities(network)
                caps != null &&
                    caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                    !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)
            }.toTypedArray()

            val vpnDnsServers = mutableListOf<String>()
            val preferredDns = resolvePreferredDns(
                explicitDns = payload.privateDnsServer,
                privateDnsHostname = payload.privateDnsHostname,
                connectivityManager = cm,
                underlyingNetworks = underlyingNetworksBeforeVpn,
            )
            if (!preferredDns.isNullOrEmpty()) {
                vpnDnsServers.add(preferredDns)
            }
            listOf("1.1.1.1", "8.8.8.8").forEach { fallbackDns ->
                if (!vpnDnsServers.contains(fallbackDns)) {
                    vpnDnsServers.add(fallbackDns)
                }
            }

            val isDebuggable = (applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
            if (isDebuggable) {
                Log.i(
                    TAG,
                    "VPN DNS preferred=${preferredDns ?: "none"} servers=${vpnDnsServers.joinToString(",")}",
                )
            }

            val tunMtu = extractTunMtu(payload.configJson)
            Log.i(TAG, "Using Android TUN MTU=$tunMtu")

            val builder = Builder()
                .setSession(sessionName())
                .setMtu(tunMtu)
                .addAddress(TUN_ADDR_V4, TUN_PREFIX_V4)
                .addRoute("0.0.0.0", 0)

            try {
                builder.addAddress(TUN_ADDR_V6, TUN_PREFIX_V6)
                builder.addRoute("::", 0)
            } catch (e: IllegalArgumentException) {
                Log.w(TAG, "IPv6 address/route rejected by device, continuing with IPv4 only", e)
            }

            vpnDnsServers.forEach { dnsIp -> builder.addDnsServer(dnsIp) }

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                builder.setMetered(false)
            }

            val distinctPackages = payload.packageNames
                .filter { it.isNotBlank() }
                .distinct()

            for (pkg in distinctPackages) {
                try {
                    when (payload.splitMode) {
                        "only_selected" -> builder.addAllowedApplication(pkg)
                        "except_selected" -> builder.addDisallowedApplication(pkg)
                    }
                } catch (e: PackageManager.NameNotFoundException) {
                    Log.w(TAG, "Split tunneling package not found: $pkg", e)
                } catch (e: Exception) {
                    Log.w(TAG, "Failed to apply split tunneling rule for: $pkg", e)
                }
            }

            val coreVersion = SingBoxController.getCoreVersion(this)
            Log.i(TAG, "Libbox core version: $coreVersion")

            try {
                SingBoxController.validateConfig(this, payload.configJson)
            } catch (e: Exception) {
                Log.e(TAG, "Config preflight failed before TUN establish", e)
                failAndStopLocked(
                    error = e.message ?: "Invalid sing-box config",
                    errorCode = "config_invalid",
                    stage = "config_preflight",
                )
                return
            }

            if (generation != generationCounter.get()) {
                return
            }

            val tun = builder.establish()
            if (tun == null) {
                failAndStopLocked(
                    error = "Failed to establish TUN interface",
                    errorCode = "tun_establish_failed",
                    stage = "tun_establish",
                )
                return
            }

            tunInterface = tun
            Log.i(TAG, "TUN established fd=${tun.fd} in ${System.currentTimeMillis() - startMs}ms")

            try {
                if (underlyingNetworksBeforeVpn.isNotEmpty()) {
                    setUnderlyingNetworks(underlyingNetworksBeforeVpn)
                }
            } catch (e: Exception) {
                Log.w(TAG, "Unable to set underlying network", e)
            }

            broadcastStatus("connecting", null, stage = "libbox_start")

            var runtimeConfig = payload.configJson
            if (connectionMode == "offline_deblock") {
                val tlsOptions = TlsTricksOptions.fromSettingsJson(payload.offlineDeblockSettings)
                if (tlsOptions.enabled) {
                    try { tlsTricksProxy?.stop() } catch (_: Exception) {}
                    val proxy = TlsTricksSocksProxy(this, tlsOptions)
                    val proxyPort = proxy.start()
                    tlsTricksProxy = proxy
                    runtimeConfig = patchConfigForTlsTricks(
                        originalConfig = runtimeConfig,
                        localPort = proxyPort,
                        username = proxy.authUsername,
                        password = proxy.authPassword,
                    )
                    Log.i(TAG, "Authenticated TLS tricks proxy enabled on 127.0.0.1:$proxyPort")
                }
            }

            singBoxController = SingBoxController(this, runtimeConfig, tun.fd) { ifName, transport ->
                handleUnderlyingNetworkChanged(ifName, transport)
            }
            singBoxController?.start()

            Log.i(TAG, "Tunnel connected in ${System.currentTimeMillis() - startMs}ms")
            tunnelState = TunnelState.CONNECTED
            VpnRuntimeState.setActive(true)
            updateNotification(connectedNotificationText())
            broadcastStatus("connected", null, stage = "connected")
        } catch (e: Exception) {
            Log.e(TAG, "startTunnel failed sessionId=$currentSessionId", e)
            teardownTunnelLocked()
            val errorCode = when {
                e.message?.contains("permission", ignoreCase = true) == true -> "vpn_permission_denied"
                e.message?.contains("tun", ignoreCase = true) == true -> "tun_establish_failed"
                e.message?.contains("config", ignoreCase = true) == true -> "config_invalid"
                else -> "libbox_start_failed"
            }
            failAndStopLocked(
                error = e.message ?: "Unknown error",
                errorCode = errorCode,
                stage = "start_failed",
            )
        }
    }

    private fun failAndStopLocked(error: String, errorCode: String, stage: String) {
        tunnelState = TunnelState.STOPPED
        VpnRuntimeState.setActive(false)
        broadcastStatus("error", error, errorCode = errorCode, stage = stage)
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun teardownTunnelLocked() {
        teardownTunnelSync()
        tunnelState = TunnelState.STOPPED
    }

    private fun teardownTunnelSync() {
        try { singBoxController?.stop() } catch (e: Exception) { Log.w(TAG, "Error stopping libbox", e) }
        singBoxController = null
        try { tlsTricksProxy?.stop() } catch (e: Exception) { Log.w(TAG, "Error stopping TLS tricks proxy", e) }
        tlsTricksProxy = null
        try { tunInterface?.close() } catch (e: Exception) { Log.w(TAG, "Error closing TUN", e) }
        tunInterface = null
    }

    private fun stopTunnelLocked(stopService: Boolean) {
        if (tunnelState == TunnelState.STOPPED && !VpnRuntimeState.isActive) {
            if (stopService) {
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
            }
            return
        }
        tunnelState = TunnelState.STOPPING
        Log.i(TAG, "Stopping tunnel sessionId=$currentSessionId")
        teardownTunnelSync()
        tunnelState = TunnelState.STOPPED
        VpnRuntimeState.setActive(false)
        broadcastStatus("stopped", null, stage = "stopped")
        if (stopService) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        }
    }

    private fun logOfflineDeblockRuntimeBundle(raw: String?) {
        if (raw.isNullOrBlank()) {
            Log.i(TAG, "offline_deblock runtime bundle: missing")
            return
        }

        try {
            val json = JSONObject(raw)
            val deliveryMode = json.optString("deliveryMode", "unknown")
            val bundleVersion = json.optInt("bundleVersion", -1)
            val bootstrapSource = json.optString("bootstrapSource", "")
            val ingressConfig = json.optJSONObject("ingressConfig")
            val edgeHost = ingressConfig?.optString("edgeHost", "") ?: ""
            val transport = ingressConfig?.optString("transport", "") ?: ""
            val outboundType = ingressConfig?.optString("outboundType", "") ?: ""

            Log.i(
                TAG,
                "offline_deblock runtime bundle delivery=$deliveryMode " +
                    "version=$bundleVersion source=${if (bootstrapSource.isBlank()) "-" else bootstrapSource} " +
                    "edge=${if (edgeHost.isBlank()) "-" else edgeHost} " +
                    "transport=${if (transport.isBlank()) "-" else transport} " +
                    "outbound=${if (outboundType.isBlank()) "-" else outboundType}",
            )
        } catch (e: Exception) {
            Log.w(TAG, "Failed to parse offline_deblock runtime bundle", e)
        }
    }

    private suspend fun resolvePreferredDns(
        explicitDns: String?,
        privateDnsHostname: String?,
        connectivityManager: ConnectivityManager,
        underlyingNetworks: Array<Network>,
    ): String? {
        val explicit = explicitDns?.trim().orEmpty()
        if (isIpv4Literal(explicit)) {
            return explicit
        }

        val hostname = privateDnsHostname?.trim().orEmpty()
        if (hostname.isNotEmpty()) {
            val resolved = withTimeoutOrNull(DNS_RESOLVE_TIMEOUT_MS) {
                try {
                    InetAddress.getAllByName(hostname)
                        .firstOrNull { it is Inet4Address }
                        ?.hostAddress
                        ?.trim()
                } catch (e: Exception) {
                    Log.w(TAG, "Failed to resolve private DNS hostname: $hostname", e)
                    null
                }
            }
            if (isIpv4Literal(resolved)) {
                return resolved
            }
        }

        for (network in underlyingNetworks) {
            try {
                val linkProps = connectivityManager.getLinkProperties(network) ?: continue
                val candidate = linkProps.dnsServers
                    .firstOrNull { it is Inet4Address }
                    ?.hostAddress
                    ?.trim()
                if (isIpv4Literal(candidate)) {
                    return candidate
                }
            } catch (_: Exception) {
            }
        }

        return null
    }

    private fun isIpv4Literal(value: String?): Boolean {
        if (value.isNullOrBlank()) return false
        val parts = value.split('.')
        if (parts.size != 4) return false
        return parts.all { part ->
            if (part.isEmpty()) return false
            val n = part.toIntOrNull() ?: return false
            n in 0..255
        }
    }

    private fun patchConfigForTlsTricks(
        originalConfig: String,
        localPort: Int,
        username: String,
        password: String,
    ): String {
        return try {
            val root = JSONObject(originalConfig)
            val outbounds = root.optJSONArray("outbounds") ?: JSONArray().also {
                root.put("outbounds", it)
            }
            val route = root.optJSONObject("route") ?: JSONObject().also {
                root.put("route", it)
            }

            // Connect directly to the local authenticated SOCKS5 listener on 127.0.0.1.
            // TlsTricksSocksProxy itself protects its upstream sockets.
            val tlsProxyOutbound = JSONObject().apply {
                put("type", "socks")
                put("tag", "tls_tricks_proxy")
                put("server", "127.0.0.1")
                put("server_port", localPort)
                put("version", "5")
                put("username", username)
                put("password", password)
            }

            var replaced = false
            for (i in 0 until outbounds.length()) {
                val item = outbounds.optJSONObject(i) ?: continue
                if (item.optString("tag") == "tls_tricks_proxy") {
                    outbounds.put(i, tlsProxyOutbound)
                    replaced = true
                    break
                }
            }
            if (!replaced) {
                outbounds.put(tlsProxyOutbound)
            }

            route.put("final", "tls_tricks_proxy")
            root.toString()
        } catch (e: Exception) {
            Log.w(TAG, "Failed to patch config for TLS tricks proxy", e)
            originalConfig
        }
    }

    private fun handleUnderlyingNetworkChanged(ifName: String?, transport: String?) {
        if (tunnelState != TunnelState.CONNECTED) {
            return
        }

        val eventId = networkEventCounter.incrementAndGet()
        val safeInterface = ifName?.trim().orEmpty()
        val safeTransport = transport?.trim().takeUnless { it.isNullOrEmpty() } ?: "unknown"
        Log.i(
            TAG,
            "Underlying network changed eventId=$eventId interface=${if (safeInterface.isBlank()) "-" else safeInterface} transport=$safeTransport",
        )
        broadcastStatus(
            "connected",
            null,
            stage = "connected",
            networkEventId = eventId,
            networkInterface = safeInterface,
            networkTransport = safeTransport,
        )
    }

    // ── Notification ─────────────────────────────────────────────────────────

    private fun buildNotification(text: String): Notification {
        val stopIntent = PendingIntent.getService(
            this,
            0,
            Intent(this, HexVpnService::class.java).apply { action = ACTION_STOP },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val openIntent = PendingIntent.getActivity(
            this,
            1,
            Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle(notificationTitle())
            .setContentText(text)
            .setContentIntent(openIntent)
            .setSmallIcon(R.drawable.ic_stat_hex_vpn)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setOngoing(true)
            .addAction(
                android.R.drawable.ic_media_pause,
                getString(R.string.vpn_notification_disconnect),
                stopIntent,
            )
            .build()
    }

    private fun updateNotification(text: String) {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.notify(NOTIFICATION_ID, buildNotification(text))
    }

    private fun startVpnForeground(text: String) {
        val notification = buildNotification(text)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun createNotificationChannel() {
        val channel = NotificationChannel(
            CHANNEL_ID,
            getString(R.string.vpn_channel_name),
            NotificationManager.IMPORTANCE_LOW,
        ).apply { description = "Hex Tunnel VPN status" }
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.createNotificationChannel(channel)
    }

    private fun sessionName(): String {
        return if (connectionMode == "offline_deblock") {
            "Hex Tunnel Deblocker"
        } else {
            "Hex Tunnel"
        }
    }

    private fun notificationTitle(): String = getString(R.string.app_name)

    private fun initialNotificationText(): String {
        return if (connectionMode == "offline_deblock") {
            getString(R.string.vpn_notification_deblock_starting, notificationRegionLabel)
        } else {
            getString(R.string.vpn_notification_starting, notificationRegionLabel)
        }
    }

    private fun connectedNotificationText(): String {
        return if (connectionMode == "offline_deblock") {
            getString(R.string.vpn_notification_deblock_active, notificationRegionLabel)
        } else {
            getString(R.string.vpn_notification_active, notificationRegionLabel)
        }
    }

    private fun normalizeNotificationRegion(raw: String?): String {
        val value = raw?.trim().orEmpty()
        return if (value.isEmpty()) {
            getString(R.string.vpn_notification_region_unknown)
        } else {
            value
        }
    }

    private fun extractTunMtu(configJson: String): Int {
        return try {
            val root = JSONObject(configJson)
            val inbounds = root.optJSONArray("inbounds") ?: return TUN_MTU
            for (index in 0 until inbounds.length()) {
                val inbound = inbounds.optJSONObject(index) ?: continue
                if (inbound.optString("type") != "tun") continue
                val mtu = inbound.optInt("mtu", TUN_MTU)
                return mtu.coerceIn(1200, 1500)
            }
            TUN_MTU
        } catch (e: Exception) {
            Log.w(TAG, "Unable to parse tun MTU from config, using default $TUN_MTU", e)
            TUN_MTU
        }
    }

    // ── Broadcast & state helper ─────────────────────────────────────────────

    private fun broadcastStatus(
        status: String,
        error: String?,
        errorCode: String? = null,
        stage: String? = null,
        networkEventId: Long? = null,
        networkInterface: String? = null,
        networkTransport: String? = null,
    ) {
        VpnRuntimeState.updateSnapshot { prev ->
            prev.copy(
                status = status,
                sessionId = currentSessionId,
                mode = connectionMode,
                region = notificationRegionLabel,
                error = error ?: "",
                errorCode = errorCode ?: "",
                stage = stage ?: "",
                server = if (status == "stopped" || status == "error") "" else prev.server,
                protocol = if (status == "stopped" || status == "error") "" else prev.protocol,
                networkEventId = if (status == "stopped" || status == "error") 0L else (networkEventId ?: prev.networkEventId),
                networkInterface = if (status == "stopped" || status == "error") "" else (networkInterface ?: prev.networkInterface),
                networkTransport = if (status == "stopped" || status == "error") "" else (networkTransport ?: prev.networkTransport),
            )
        }

        val intent = Intent(BROADCAST_STATUS).apply {
            putExtra(EXTRA_STATUS, status)
            putExtra(EXTRA_SESSION_ID, currentSessionId)
            if (error != null) putExtra(EXTRA_ERROR, error)
            if (errorCode != null) putExtra(EXTRA_ERROR_CODE, errorCode)
            if (stage != null) putExtra(EXTRA_STAGE, stage)
            if (networkEventId != null) putExtra(EXTRA_NETWORK_EVENT_ID, networkEventId)
            if (networkInterface != null) putExtra(EXTRA_NETWORK_INTERFACE, networkInterface)
            if (networkTransport != null) putExtra(EXTRA_NETWORK_TRANSPORT, networkTransport)
            setPackage(packageName)
        }
        sendBroadcast(intent)

        try {
            TileService.requestListeningState(
                this,
                ComponentName(this, QuickToggleTileService::class.java),
            )
        } catch (_: Exception) {
        }
    }
}
