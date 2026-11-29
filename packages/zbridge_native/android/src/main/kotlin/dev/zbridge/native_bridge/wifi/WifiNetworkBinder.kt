package dev.zbridge.native_bridge.wifi

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiNetworkSpecifier
import android.os.Build

/**
 * Forces Android to keep sockets routed over the Nikon Z5's camera Wi-Fi AP
 * even though the camera hotspot has no internet uplink (Android 10+ API 29+).
 */
class WifiNetworkBinder(private val context: Context) {
    private val connectivityManager =
        context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager

    private var activeCallback: ConnectivityManager.NetworkCallback? = null

    fun bindToCameraWifi(ssid: String, passphrase: String, onResult: (Boolean) -> Unit) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            onResult(false)
            return
        }
        unbind()

        val specBuilder = WifiNetworkSpecifier.Builder().setSsid(ssid)
        if (passphrase.isNotEmpty()) {
            specBuilder.setWpa2Passphrase(passphrase)
        }

        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .setNetworkSpecifier(specBuilder.build())
            .build()

        var completed = false
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                connectivityManager.bindProcessToNetwork(network)
                if (!completed) {
                    completed = true
                    onResult(true)
                }
            }

            override fun onUnavailable() {
                if (!completed) {
                    completed = true
                    onResult(false)
                }
            }
        }
        activeCallback = callback
        connectivityManager.requestNetwork(request, callback)
    }

    fun unbind() {
        connectivityManager.bindProcessToNetwork(null)
        activeCallback?.let {
            try {
                connectivityManager.unregisterNetworkCallback(it)
            } catch (_: Exception) {
            }
        }
        activeCallback = null
    }
}
