package dev.shutterdrop.native_bridge.wifi

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiInfo
import android.net.wifi.WifiNetworkSpecifier
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PatternMatcher
import android.provider.Settings
import java.net.Inet4Address
import java.util.concurrent.atomic.AtomicBoolean

class WifiNetworkBinder(private val context: Context) {
    companion object {
        private const val REQUEST_TIMEOUT_MS = 45_000
        private const val LINK_PROPERTIES_WAIT_MS = 600L
    }

    private data class LinkIpInfo(
        val gatewayIp: String?,
        val localIp: String?,
        val isPrivateGateway: Boolean,
    )

    private val connectivityManager =
        context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val stateLock = Any()

    private var activeCallback: ConnectivityManager.NetworkCallback? = null
    private var pendingAbortToken: Any? = null
    private var pendingAbort: (() -> Unit)? = null
    private var pendingLinkWaitRunnable: Runnable? = null

    fun bindToCameraWifi(ssid: String, passphrase: String, onResult: (Boolean) -> Unit) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || ssid.isBlank()) {
            onResult(false)
            return
        }
        unbind()

        val request = try {
            val specBuilder = WifiNetworkSpecifier.Builder().setSsid(ssid)
            if (passphrase.isNotEmpty()) {
                specBuilder.setWpa2Passphrase(passphrase)
            }
            NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .setNetworkSpecifier(specBuilder.build())
                .build()
        } catch (_: Exception) {
            onResult(false)
            return
        }

        val completed = AtomicBoolean(false)
        val token = Any()
        fun finish(bound: Boolean) {
            if (completed.compareAndSet(false, true)) {
                synchronized(stateLock) {
                    if (pendingAbortToken === token) {
                        pendingAbortToken = null
                        pendingAbort = null
                    }
                }
                onResult(bound)
            }
        }

        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                connectivityManager.bindProcessToNetwork(network)
                finish(true)
            }

            override fun onUnavailable() {
                clearActiveCallback(this)
                finish(false)
            }

            override fun onLost(network: Network) {
                finish(false)
            }
        }

        synchronized(stateLock) {
            activeCallback = callback
            pendingAbortToken = token
            pendingAbort = { finish(false) }
        }

        try {
            connectivityManager.requestNetwork(request, callback, REQUEST_TIMEOUT_MS)
        } catch (_: Exception) {
            clearActiveCallback(callback)
            finish(false)
        }
    }

    fun bindToCameraWifiByPrefix(
        ssidPrefix: String,
        passphrase: String,
        onResult: (Map<String, Any?>) -> Unit,
    ) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || ssidPrefix.isBlank()) {
            onResult(failedBindMap())
            return
        }
        unbind()

        val request = try {
            val specBuilder = WifiNetworkSpecifier.Builder()
                .setSsidPattern(PatternMatcher(ssidPrefix, PatternMatcher.PATTERN_PREFIX))
            if (passphrase.isNotEmpty()) {
                specBuilder.setWpa2Passphrase(passphrase)
            }
            NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .setNetworkSpecifier(specBuilder.build())
                .build()
        } catch (_: Exception) {
            onResult(failedBindMap())
            return
        }

        val completed = AtomicBoolean(false)
        val token = Any()
        fun finish(payload: Map<String, Any?>) {
            if (completed.compareAndSet(false, true)) {
                cancelPendingLinkWait()
                synchronized(stateLock) {
                    if (pendingAbortToken === token) {
                        pendingAbortToken = null
                        pendingAbort = null
                    }
                }
                onResult(payload)
            }
        }

        val callback = object : ConnectivityManager.NetworkCallback() {
            @Volatile
            private var availableNetwork: Network? = null

            override fun onAvailable(network: Network) {
                availableNetwork = network
                connectivityManager.bindProcessToNetwork(network)
                val ipInfo = extractLinkIpInfo(connectivityManager.getLinkProperties(network))
                if (ipInfo.gatewayIp != null || ipInfo.localIp != null) {
                    finish(
                        boundMap(
                            gatewayIp = ipInfo.gatewayIp,
                            localIp = ipInfo.localIp,
                            ssid = extractSsid(network),
                        ),
                    )
                    return
                }

                val waitRunnable = Runnable {
                    val latestInfo = extractLinkIpInfo(connectivityManager.getLinkProperties(network))
                    finish(
                        boundMap(
                            gatewayIp = latestInfo.gatewayIp,
                            localIp = latestInfo.localIp,
                            ssid = extractSsid(network),
                        ),
                    )
                }
                synchronized(stateLock) {
                    if (completed.get()) return
                    pendingLinkWaitRunnable?.let { mainHandler.removeCallbacks(it) }
                    pendingLinkWaitRunnable = waitRunnable
                    mainHandler.postDelayed(waitRunnable, LINK_PROPERTIES_WAIT_MS)
                }
            }

            override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
                if (availableNetwork != network || completed.get()) return
                val ipInfo = extractLinkIpInfo(linkProperties)
                if (ipInfo.gatewayIp != null || ipInfo.localIp != null) {
                    finish(
                        boundMap(
                            gatewayIp = ipInfo.gatewayIp,
                            localIp = ipInfo.localIp,
                            ssid = extractSsid(network),
                        ),
                    )
                }
            }

            override fun onUnavailable() {
                clearActiveCallback(this)
                finish(failedBindMap())
            }

            override fun onLost(network: Network) {
                if (availableNetwork == null || availableNetwork == network) {
                    finish(failedBindMap())
                }
            }
        }

        synchronized(stateLock) {
            activeCallback = callback
            pendingAbortToken = token
            pendingAbort = { finish(failedBindMap()) }
        }

        try {
            connectivityManager.requestNetwork(request, callback, REQUEST_TIMEOUT_MS)
        } catch (_: Exception) {
            clearActiveCallback(callback)
            finish(failedBindMap())
        }
    }

    fun bindToCurrentCameraWifi(): Map<String, Any?> {
        return try {
            @Suppress("DEPRECATION")
            val candidates = connectivityManager.allNetworks.toMutableList()
            connectivityManager.activeNetwork?.let { active ->
                if (!candidates.contains(active)) {
                    candidates.add(active)
                }
            }

            var bestNetwork: Network? = null
            var bestScore = 0
            var bestIpInfo = LinkIpInfo(gatewayIp = null, localIp = null, isPrivateGateway = false)

            for (network in candidates) {
                val caps = connectivityManager.getNetworkCapabilities(network) ?: continue
                if (!caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) continue

                val ipInfo = extractLinkIpInfo(connectivityManager.getLinkProperties(network))
                val hasInternet = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                val isValidated = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)

                val score = when {
                    !hasInternet && !isValidated -> 3
                    !isValidated || !hasInternet -> 2
                    ipInfo.isPrivateGateway -> 1
                    else -> 0
                }
                if (score <= 0) continue

                val hasBetterGateway = ipInfo.gatewayIp != null && bestIpInfo.gatewayIp == null
                if (score > bestScore || (score == bestScore && hasBetterGateway)) {
                    bestScore = score
                    bestNetwork = network
                    bestIpInfo = ipInfo
                }
            }

            val target = bestNetwork ?: return failedBindMap()
            val bound = connectivityManager.bindProcessToNetwork(target)
            if (!bound) return failedBindMap()

            boundMap(
                gatewayIp = bestIpInfo.gatewayIp,
                localIp = bestIpInfo.localIp,
                ssid = extractSsid(target),
            )
        } catch (_: Exception) {
            failedBindMap()
        }
    }

    fun openWifiSettingsPanel(activity: Activity?): Boolean {
        val launcher: Context = activity ?: context
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                val panelIntent = Intent(Settings.Panel.ACTION_INTERNET_CONNECTIVITY).apply {
                    if (activity == null) {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                }
                launcher.startActivity(panelIntent)
                return true
            } catch (_: Exception) {
                // Fall back to standard Wi-Fi settings below.
            }
        }
        return try {
            val wifiIntent = Intent(Settings.ACTION_WIFI_SETTINGS).apply {
                if (activity == null) {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
            }
            launcher.startActivity(wifiIntent)
            true
        } catch (_: Exception) {
            false
        }
    }

    fun unbind() {
        cancelPendingLinkWait()
        val abort: (() -> Unit)?
        val callbackToUnregister: ConnectivityManager.NetworkCallback?
        synchronized(stateLock) {
            abort = pendingAbort
            pendingAbort = null
            pendingAbortToken = null
            callbackToUnregister = activeCallback
            activeCallback = null
        }
        abort?.invoke()

        try {
            connectivityManager.bindProcessToNetwork(null)
        } catch (_: Exception) {
        }
        callbackToUnregister?.let {
            try {
                connectivityManager.unregisterNetworkCallback(it)
            } catch (_: Exception) {
            }
        }
    }

    private fun clearActiveCallback(callback: ConnectivityManager.NetworkCallback) {
        synchronized(stateLock) {
            if (activeCallback === callback) {
                activeCallback = null
            }
        }
    }

    private fun cancelPendingLinkWait() {
        val runnable = synchronized(stateLock) {
            val current = pendingLinkWaitRunnable
            pendingLinkWaitRunnable = null
            current
        }
        if (runnable != null) {
            mainHandler.removeCallbacks(runnable)
        }
    }

    private fun extractLinkIpInfo(linkProperties: LinkProperties?): LinkIpInfo {
        if (linkProperties == null) {
            return LinkIpInfo(gatewayIp = null, localIp = null, isPrivateGateway = false)
        }
        val gatewayAddr = linkProperties.routes
            .firstOrNull { route ->
                val gw = route.gateway
                route.isDefaultRoute && gw is Inet4Address && !gw.isAnyLocalAddress
            }?.gateway as? Inet4Address
            ?: linkProperties.routes
                .firstOrNull { route ->
                    val gw = route.gateway
                    gw is Inet4Address && !gw.isAnyLocalAddress
                }?.gateway as? Inet4Address

        val localAddr = linkProperties.linkAddresses
            .firstOrNull { linkAddr ->
                val addr = linkAddr.address
                addr is Inet4Address && !addr.isLoopbackAddress
            }?.address as? Inet4Address

        return LinkIpInfo(
            gatewayIp = gatewayAddr?.hostAddress,
            localIp = localAddr?.hostAddress,
            isPrivateGateway = gatewayAddr?.isSiteLocalAddress == true,
        )
    }

    private fun extractSsid(network: Network): String? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null
        return try {
            val caps = connectivityManager.getNetworkCapabilities(network) ?: return null
            val wifiInfo = caps.transportInfo as? WifiInfo ?: return null
            val raw = wifiInfo.ssid ?: return null
            val cleaned = raw.removeSurrounding("\"").trim()
            if (cleaned.isEmpty() || cleaned.equals("<unknown ssid>", ignoreCase = true)) {
                null
            } else {
                cleaned
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun boundMap(
        gatewayIp: String?,
        localIp: String?,
        ssid: String?,
    ): Map<String, Any?> = mapOf(
        "bound" to true,
        "gatewayIp" to gatewayIp,
        "localIp" to localIp,
        "ssid" to ssid,
    )

    private fun failedBindMap(): Map<String, Any?> = mapOf(
        "bound" to false,
    )
}
