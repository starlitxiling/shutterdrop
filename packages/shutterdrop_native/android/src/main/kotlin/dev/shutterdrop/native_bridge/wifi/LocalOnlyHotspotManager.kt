package dev.shutterdrop.native_bridge.wifi

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.location.LocationManager
import android.net.ConnectivityManager
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat
import androidx.core.location.LocationManagerCompat
import java.net.Inet4Address
import java.net.NetworkInterface
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Manages Android 8+ LocalOnlyHotspot (LOHS) lifecycle and accurately detects the
 * SoftAP gateway IPv4 address across single-radio and Qualcomm DBS (`wlan1`/`ap0`/`swlan0`) devices.
 */
class LocalOnlyHotspotManager(
    private val context: Context,
    private val onStoppedUnexpectedly: () -> Unit = {},
) {
    companion object {
        private const val LOHS_START_TIMEOUT_MS = 8_000L
        private const val IP_POLL_INTERVAL_MS = 150L
        private const val IP_POLL_MAX_ATTEMPTS = 10 // 1.5s
        private const val RETRY_DELAY_MS = 500L

        data class InterfaceIpCandidate(
            val interfaceName: String,
            val ip: String,
            val isSiteLocal: Boolean,
        )

        internal fun isRfc1918PrivateIpv4(ip: String): Boolean {
            val parts = ip.split('.')
            if (parts.size != 4) return false
            val p0 = parts[0].toIntOrNull() ?: return false
            val p1 = parts[1].toIntOrNull() ?: return false
            return when {
                p0 == 10 -> true
                p0 == 172 && p1 in 16..31 -> true
                p0 == 192 && p1 == 168 -> true
                else -> false
            }
        }

        internal fun isExcludedNonHotspotInterface(interfaceName: String): Boolean {
            val lower = interfaceName.trim().lowercase()
            if (lower.isEmpty()) return true
            return lower == "lo" ||
                lower.startsWith("dummy") ||
                lower.startsWith("tun") ||
                lower.startsWith("tap") ||
                lower.startsWith("wg") ||
                lower.startsWith("ppp") ||
                lower.startsWith("ipsec") ||
                lower.startsWith("rmnet") ||
                lower.startsWith("ccmni") ||
                lower.startsWith("wwan") ||
                lower.startsWith("pdp") ||
                lower.startsWith("seth_lte") ||
                lower.startsWith("clat") ||
                lower.startsWith("r_rmnet") ||
                lower.startsWith("v4-rmnet")
        }

        /**
         * Selects the SoftAP host gateway IPv4 by excluding every interface owned by
         * active client networks (`ConnectivityManager.allNetworks`), preferring interfaces
         * that appeared after `startLocalOnlyHotspot()` started.
         */
        internal fun selectHotspotGatewayIp(
            candidates: List<InterfaceIpCandidate>,
            clientInterfaceNames: Set<String>,
            preExistingInterfaceNames: Set<String> = emptySet(),
        ): InterfaceIpCandidate? {
            val normalizedClients = clientInterfaceNames.map { it.lowercase() }.toSet()
            val normalizedPre = preExistingInterfaceNames.map { it.lowercase() }.toSet()

            var best: InterfaceIpCandidate? = null
            var bestScore = Int.MIN_VALUE

            for (c in candidates) {
                val lower = c.interfaceName.lowercase()
                if (isExcludedNonHotspotInterface(lower)) continue
                if (lower in normalizedClients) continue
                if (!isRfc1918PrivateIpv4(c.ip)) continue

                var score = 0
                if (preExistingInterfaceNames.isNotEmpty() && lower !in normalizedPre) {
                    score += 100
                }
                score += when {
                    lower.startsWith("ap") ||
                        lower.startsWith("softap") ||
                        lower.startsWith("swlan") ||
                        lower.contains("_ap") -> 60
                    lower.startsWith("wlan") -> 40
                    lower.startsWith("p2p") -> 25
                    else -> 10
                }
                if (c.ip.endsWith(".1")) {
                    score += 15
                }
                if (score > bestScore) {
                    bestScore = score
                    best = c
                }
            }
            return best
        }

        internal fun mapFailureReason(reason: Int): String = when (reason) {
            WifiManager.LocalOnlyHotspotCallback.ERROR_NO_CHANNEL -> "no_channel"
            WifiManager.LocalOnlyHotspotCallback.ERROR_GENERIC -> "generic"
            WifiManager.LocalOnlyHotspotCallback.ERROR_INCOMPATIBLE_MODE -> "incompatible_mode"
            WifiManager.LocalOnlyHotspotCallback.ERROR_TETHERING_DISALLOWED -> "tethering_disallowed"
            else -> "unknown_$reason"
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val wifiManager: WifiManager? =
        context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
    private val connectivityManager: ConnectivityManager? =
        context.applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager

    private val lock = Any()
    private var activeReservation: WifiManager.LocalOnlyHotspotReservation? = null
    private var activeSsid: String? = null
    private var activePassphrase: String? = null
    private var activeGatewayIp: String? = null

    fun requiredPermissions(): Array<String> {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            arrayOf(Manifest.permission.NEARBY_WIFI_DEVICES)
        } else {
            arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
        }
    }

    fun hasRequiredPermission(): Boolean {
        return requiredPermissions().all { perm ->
            ContextCompat.checkSelfPermission(context, perm) == PackageManager.PERMISSION_GRANTED
        }
    }

    fun isLocationEnabled(): Boolean {
        return try {
            val lm = context.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
            lm != null && LocationManagerCompat.isLocationEnabled(lm)
        } catch (_: Exception) {
            false
        }
    }

    fun isRunning(): Boolean = synchronized(lock) { activeReservation != null }

    fun detectActiveHotspotGatewayIp(
        preExistingInterfaceNames: Set<String> = emptySet(),
    ): InterfaceIpCandidate? {
        val clientNames = collectClientNetworkInterfaceNames()
        val candidates = collectActiveIpv4Interfaces()
        return selectHotspotGatewayIp(
            candidates = candidates,
            clientInterfaceNames = clientNames,
            preExistingInterfaceNames = preExistingInterfaceNames,
        )
    }

    fun startHotspot(onResult: (Map<String, Any?>) -> Unit) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            onResult(
                mapOf(
                    "ok" to false,
                    "reason" to "unsupported_sdk",
                    "sdkInt" to Build.VERSION.SDK_INT,
                ),
            )
            return
        }

        val wm = wifiManager
        if (wm == null) {
            onResult(
                mapOf(
                    "ok" to false,
                    "reason" to "wifi_service_unavailable",
                    "sdkInt" to Build.VERSION.SDK_INT,
                ),
            )
            return
        }

        if (!hasRequiredPermission()) {
            onResult(
                mapOf(
                    "ok" to false,
                    "reason" to "permission_required",
                    "needsLocationService" to !isLocationEnabled(),
                    "sdkInt" to Build.VERSION.SDK_INT,
                ),
            )
            return
        }

        // Reuse already running LOHS reservation cleanly if active.
        synchronized(lock) {
            if (activeReservation != null && activeGatewayIp != null) {
                onResult(
                    mapOf(
                        "ok" to true,
                        "ssid" to (activeSsid ?: ""),
                        "passphrase" to (activePassphrase ?: ""),
                        "ip" to activeGatewayIp,
                        "reusedExisting" to false,
                        "sdkInt" to Build.VERSION.SDK_INT,
                    ),
                )
                return
            }
        }

        val preSnapshot = collectActiveIpv4Interfaces().map { it.interfaceName }.toSet()
        attemptStartHotspot(
            wm = wm,
            preSnapshot = preSnapshot,
            allowRetryOnIncompatible = true,
            onResult = onResult,
        )
    }

    @SuppressLint("MissingPermission")
    @Suppress("DEPRECATION")
    private fun attemptStartHotspot(
        wm: WifiManager,
        preSnapshot: Set<String>,
        allowRetryOnIncompatible: Boolean,
        onResult: (Map<String, Any?>) -> Unit,
    ) {
        val completed = AtomicBoolean(false)
        val timeoutRunnable = Runnable {
            if (completed.compareAndSet(false, true)) {
                stopHotspot()
                onResult(
                    mapOf(
                        "ok" to false,
                        "reason" to "timeout",
                        "needsLocationService" to !isLocationEnabled(),
                        "sdkInt" to Build.VERSION.SDK_INT,
                    ),
                )
            }
        }
        mainHandler.postDelayed(timeoutRunnable, LOHS_START_TIMEOUT_MS)

        fun finish(payload: Map<String, Any?>) {
            if (completed.compareAndSet(false, true)) {
                mainHandler.removeCallbacks(timeoutRunnable)
                onResult(payload)
            }
        }

        val callback = object : WifiManager.LocalOnlyHotspotCallback() {
            override fun onStarted(reservation: WifiManager.LocalOnlyHotspotReservation?) {
                if (reservation == null) {
                    finish(
                        mapOf(
                            "ok" to false,
                            "reason" to "null_reservation",
                            "sdkInt" to Build.VERSION.SDK_INT,
                        ),
                    )
                    return
                }
                if (completed.get()) {
                    try {
                        reservation.close()
                    } catch (_: Exception) {
                    }
                    return
                }

                val (ssid, passphrase) = extractCredentials(reservation)
                synchronized(lock) {
                    activeReservation?.let { prev ->
                        try {
                            prev.close()
                        } catch (_: Exception) {
                        }
                    }
                    activeReservation = reservation
                    activeSsid = ssid
                    activePassphrase = passphrase
                }

                pollGatewayIp(
                    preSnapshot = preSnapshot,
                    attempt = 0,
                    onResolved = { candidate ->
                        if (candidate == null) {
                            stopHotspot()
                            finish(
                                mapOf(
                                    "ok" to false,
                                    "reason" to "no_gateway_ip",
                                    "sdkInt" to Build.VERSION.SDK_INT,
                                ),
                            )
                        } else {
                            synchronized(lock) {
                                activeGatewayIp = candidate.ip
                            }
                            finish(
                                mapOf(
                                    "ok" to true,
                                    "ssid" to ssid,
                                    "passphrase" to passphrase,
                                    "ip" to candidate.ip,
                                    "interfaceName" to candidate.interfaceName,
                                    "reusedExisting" to false,
                                    "sdkInt" to Build.VERSION.SDK_INT,
                                ),
                            )
                        }
                    },
                )
            }

            override fun onStopped() {
                val hadActive = synchronized(lock) {
                    val had = activeReservation != null
                    activeReservation = null
                    activeSsid = null
                    activePassphrase = null
                    activeGatewayIp = null
                    had
                }
                if (hadActive) {
                    onStoppedUnexpectedly()
                }
            }

            override fun onFailed(reason: Int) {
                if (reason == ERROR_INCOMPATIBLE_MODE) {
                    // Check if system personal hotspot is ALREADY turned on and usable!
                    val existingAp = detectActiveHotspotGatewayIp()
                    if (existingAp != null) {
                        finish(
                            mapOf(
                                "ok" to true,
                                "ssid" to "",
                                "passphrase" to "",
                                "ip" to existingAp.ip,
                                "interfaceName" to existingAp.interfaceName,
                                "reusedExisting" to true,
                                "sdkInt" to Build.VERSION.SDK_INT,
                            ),
                        )
                        return
                    }
                    if (allowRetryOnIncompatible && !completed.get()) {
                        mainHandler.removeCallbacks(timeoutRunnable)
                        if (completed.compareAndSet(false, true)) {
                            mainHandler.postDelayed({
                                attemptStartHotspot(
                                    wm = wm,
                                    preSnapshot = preSnapshot,
                                    allowRetryOnIncompatible = false,
                                    onResult = onResult,
                                )
                            }, RETRY_DELAY_MS)
                        }
                        return
                    }
                }
                finish(
                    mapOf(
                        "ok" to false,
                        "reason" to mapFailureReason(reason),
                        "needsLocationService" to !isLocationEnabled(),
                        "sdkInt" to Build.VERSION.SDK_INT,
                    ),
                )
            }
        }

        try {
            wm.startLocalOnlyHotspot(callback, mainHandler)
        } catch (se: SecurityException) {
            finish(
                mapOf(
                    "ok" to false,
                    "reason" to "security_exception",
                    "needsLocationService" to !isLocationEnabled(),
                    "detail" to (se.message ?: "SecurityException"),
                    "sdkInt" to Build.VERSION.SDK_INT,
                ),
            )
        } catch (ise: IllegalStateException) {
            finish(
                mapOf(
                    "ok" to false,
                    "reason" to "illegal_state",
                    "detail" to (ise.message ?: "IllegalStateException"),
                    "sdkInt" to Build.VERSION.SDK_INT,
                ),
            )
        } catch (e: Exception) {
            finish(
                mapOf(
                    "ok" to false,
                    "reason" to "exception",
                    "detail" to (e.message ?: e.javaClass.simpleName),
                    "sdkInt" to Build.VERSION.SDK_INT,
                ),
            )
        }
    }

    private fun pollGatewayIp(
        preSnapshot: Set<String>,
        attempt: Int,
        onResolved: (InterfaceIpCandidate?) -> Unit,
    ) {
        val candidate = detectActiveHotspotGatewayIp(preSnapshot)
        if (candidate != null) {
            onResolved(candidate)
            return
        }
        if (attempt + 1 >= IP_POLL_MAX_ATTEMPTS) {
            // Last try without preSnapshot filter in case AP interface existed before
            onResolved(detectActiveHotspotGatewayIp(emptySet()))
            return
        }
        mainHandler.postDelayed({
            pollGatewayIp(preSnapshot, attempt + 1, onResolved)
        }, IP_POLL_INTERVAL_MS)
    }

    @Suppress("DEPRECATION")
    private fun extractCredentials(
        reservation: WifiManager.LocalOnlyHotspotReservation,
    ): Pair<String, String> {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val softAp = reservation.softApConfiguration
            if (softAp != null) {
                val rawSsid = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    softAp.wifiSsid?.toString() ?: softAp.ssid
                } else {
                    softAp.ssid
                }
                val cleanSsid = rawSsid?.removeSurrounding("\"")?.trim().orEmpty()
                val pass = softAp.passphrase?.trim().orEmpty()
                if (cleanSsid.isNotEmpty()) {
                    return cleanSsid to pass
                }
            }
        }
        val legacy = reservation.wifiConfiguration
        val cleanSsid = legacy?.SSID?.removeSurrounding("\"")?.trim().orEmpty()
        val pass = legacy?.preSharedKey?.removeSurrounding("\"")?.trim().orEmpty()
        return cleanSsid to pass
    }

    fun stopHotspot() {
        val toClose: WifiManager.LocalOnlyHotspotReservation?
        synchronized(lock) {
            toClose = activeReservation
            activeReservation = null
            activeSsid = null
            activePassphrase = null
            activeGatewayIp = null
        }
        if (toClose != null) {
            try {
                toClose.close()
            } catch (_: Exception) {
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun collectClientNetworkInterfaceNames(): Set<String> {
        val cm = connectivityManager ?: return emptySet()
        val names = mutableSetOf<String>()
        try {
            for (network in cm.allNetworks) {
                val ifName = cm.getLinkProperties(network)?.interfaceName?.trim()
                if (!ifName.isNullOrEmpty()) {
                    names.add(ifName)
                }
            }
            cm.activeNetwork?.let { active ->
                val ifName = cm.getLinkProperties(active)?.interfaceName?.trim()
                if (!ifName.isNullOrEmpty()) {
                    names.add(ifName)
                }
            }
        } catch (_: Exception) {
        }
        return names
    }

    private fun collectActiveIpv4Interfaces(): List<InterfaceIpCandidate> {
        val list = mutableListOf<InterfaceIpCandidate>()
        try {
            val interfaces = NetworkInterface.getNetworkInterfaces() ?: return emptyList()
            for (intf in interfaces) {
                if (!intf.isUp || intf.isLoopback) continue
                val name = intf.name ?: continue
                for (addr in intf.inetAddresses) {
                    if (addr !is Inet4Address) continue
                    if (addr.isLoopbackAddress || addr.isLinkLocalAddress || addr.isAnyLocalAddress) {
                        continue
                    }
                    val host = addr.hostAddress ?: continue
                    if (host.startsWith("127.") || host.startsWith("169.254.")) continue
                    list.add(
                        InterfaceIpCandidate(
                            interfaceName = name,
                            ip = host,
                            isSiteLocal = addr.isSiteLocalAddress,
                        ),
                    )
                }
            }
        } catch (_: Exception) {
        }
        return list
    }
}
