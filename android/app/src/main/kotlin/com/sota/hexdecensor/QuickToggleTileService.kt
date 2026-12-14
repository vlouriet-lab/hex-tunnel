package com.sota.hexdecensor

import android.app.PendingIntent
import android.content.Intent
import android.graphics.drawable.Icon
import android.net.VpnService
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.util.Log

class QuickToggleTileService : TileService() {

    companion object {
        private const val TAG = "QuickToggleTileService"
    }

    override fun onStartListening() {
        super.onStartListening()
        updateTileState()
    }

    override fun onClick() {
        super.onClick()

        if (isVpnActive()) {
            stopVpnFromTile()
            updateTileState(activating = false)
            return
        }

        if (startVpnFromCache()) {
            updateTileState(activating = true)
            return
        }

        // If VPN permission is missing/revoked or no cached config exists,
        // open the app so the user can grant permission or connect once.
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val pending = PendingIntent.getActivity(
                this,
                0,
                launchIntent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            startActivityAndCollapse(pending)
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(launchIntent)
        }
    }

    private fun startVpnFromCache(): Boolean {
        // Check VPN consent first: if revoked, open MainActivity instead of failing silently.
        if (VpnService.prepare(this) != null) {
            Log.i(TAG, "VPN permission not granted; launching MainActivity")
            return false
        }

        val prefs = PrefsHelper.getEncryptedPrefsOrNull(this, HexVpnService.QUICK_TOGGLE_PREFS)
            ?: return false
        val config = prefs.getString(HexVpnService.QUICK_TOGGLE_CONFIG, null)
        if (config.isNullOrBlank()) {
            return false
        }

        val splitMode = prefs.getString(HexVpnService.QUICK_TOGGLE_SPLIT_MODE, "off") ?: "off"
        val packageList = prefs.getStringSet(HexVpnService.QUICK_TOGGLE_PACKAGE_LIST, emptySet())
            ?.toList()
            ?: emptyList()
        val dnsServer = prefs.getString(HexVpnService.QUICK_TOGGLE_DNS_SERVER, null)
        val dnsHostname = prefs.getString(HexVpnService.QUICK_TOGGLE_DNS_HOSTNAME, null)
        val notificationRegion = prefs.getString(HexVpnService.QUICK_TOGGLE_NOTIFICATION_REGION, null)
        val connectionMode = prefs.getString(HexVpnService.QUICK_TOGGLE_CONNECTION_MODE, "tunnel") ?: "tunnel"
        val offlineDeblockSettings =
            prefs.getString(HexVpnService.QUICK_TOGGLE_OFFLINE_DEBLOCK_SETTINGS, null)
        val offlineDeblockBundle =
            prefs.getString(HexVpnService.QUICK_TOGGLE_OFFLINE_DEBLOCK_RUNTIME_BUNDLE, null)

        val payload = VpnStartPayload(
            sessionId = "tile-${System.currentTimeMillis()}",
            configJson = config,
            splitMode = splitMode,
            packageNames = packageList,
            privateDnsServer = dnsServer,
            privateDnsHostname = dnsHostname,
            notificationRegion = notificationRegion,
            connectionMode = connectionMode,
            offlineDeblockSettings = offlineDeblockSettings,
            offlineDeblockRuntimeBundle = offlineDeblockBundle,
        )
        VpnRuntimeState.stageStartPayload(payload)

        val intent = Intent(this, HexVpnService::class.java).apply {
            action = HexVpnService.ACTION_START
        }
        startForegroundService(intent)
        return true
    }

    private fun stopVpnFromTile() {
        if (!VpnRuntimeState.isActive) {
            return
        }
        try {
            // Never use startForegroundService() for ACTION_STOP because the service
            // stops itself without calling startForeground().
            val intent = Intent(this, HexVpnService::class.java).apply {
                action = HexVpnService.ACTION_STOP
            }
            startService(intent)
        } catch (e: Exception) {
            Log.w(TAG, "Unable to stop VPN service from tile", e)
        }
    }

    private fun isVpnActive(): Boolean {
        if (VpnRuntimeState.isActive) {
            return true
        }
        val status = VpnRuntimeState.currentSnapshot().status
        return status == "connected" || status == "connecting"
    }

    private fun updateTileState(activating: Boolean? = null) {
        val tile = qsTile ?: return
        val active = activating ?: isVpnActive()
        tile.label = getString(R.string.tile_label)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = getTileSubtitle(active)
        }
        tile.icon = Icon.createWithResource(this, R.drawable.ic_qs_hex)
        tile.state = if (active) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.updateTile()
    }

    private fun getTileSubtitle(active: Boolean): String {
        if (!active) {
            return getString(R.string.tile_subtitle_off)
        }
        val region = VpnRuntimeState.currentSnapshot().region.trim()
        return if (region.isNotEmpty()) {
            region
        } else {
            getString(R.string.tile_subtitle_on)
        }
    }
}
