package dev.shutterdrop.native_bridge.wifi

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class WifiNetworkBinderTest {

    private data class FakeNetwork(
        val id: String,
        val hasVpnTransport: Boolean,
        val hasNotVpnCapability: Boolean,
        val hasCaps: Boolean = true,
    )

    private fun checkCaps(network: FakeNetwork): Boolean {
        if (!network.hasCaps) return false
        return WifiNetworkBinder.isVpnCapabilities(
            hasVpnTransport = network.hasVpnTransport,
            hasNotVpnCapability = network.hasNotVpnCapability,
        )
    }

    @Test
    fun `active non-VPN network returns false even when tun0 exists in allNetworks`() {
        val wlan0 = FakeNetwork(
            id = "wlan0",
            hasVpnTransport = false,
            hasNotVpnCapability = true,
        )
        val tun0 = FakeNetwork(
            id = "tun0",
            hasVpnTransport = true,
            hasNotVpnCapability = false,
        )
        var allNetworksRead = false

        val activeVpn = WifiNetworkBinder.evaluateVpnActive(
            getActiveNetwork = { wlan0 },
            getAllNetworks = {
                allNetworksRead = true
                arrayOf(wlan0, tun0)
            },
            isVpnNetwork = ::checkCaps,
        )

        assertFalse("Per-UID bypass of FlClash must not trigger VPN warning", activeVpn)
        assertFalse("allNetworks must not be scanned when activeNetwork is non-null", allNetworksRead)
    }

    @Test
    fun `active VPN network returns true`() {
        val tun0 = FakeNetwork(
            id = "tun0",
            hasVpnTransport = true,
            hasNotVpnCapability = false,
        )

        val activeVpn = WifiNetworkBinder.evaluateVpnActive(
            getActiveNetwork = { tun0 },
            getAllNetworks = { emptyArray() },
            isVpnNetwork = ::checkCaps,
        )

        assertTrue(activeVpn)
    }

    @Test
    fun `active network with null capabilities returns false without falling back to allNetworks`() {
        val activeMissingCaps = FakeNetwork(
            id = "wlan0",
            hasVpnTransport = false,
            hasNotVpnCapability = false,
            hasCaps = false,
        )
        val tun0 = FakeNetwork(
            id = "tun0",
            hasVpnTransport = true,
            hasNotVpnCapability = false,
        )
        var allNetworksRead = false

        val activeVpn = WifiNetworkBinder.evaluateVpnActive(
            getActiveNetwork = { activeMissingCaps },
            getAllNetworks = {
                allNetworksRead = true
                arrayOf(tun0)
            },
            isVpnNetwork = ::checkCaps,
        )

        assertFalse(activeVpn)
        assertFalse(allNetworksRead)
    }

    @Test
    fun `null active network falls back to scanning allNetworks`() {
        val wlan0 = FakeNetwork(
            id = "wlan0",
            hasVpnTransport = false,
            hasNotVpnCapability = true,
        )
        val tun0 = FakeNetwork(
            id = "tun0",
            hasVpnTransport = true,
            hasNotVpnCapability = false,
        )

        assertTrue(
            WifiNetworkBinder.evaluateVpnActive(
                getActiveNetwork = { null },
                getAllNetworks = { arrayOf(wlan0, tun0) },
                isVpnNetwork = ::checkCaps,
            ),
        )
        assertFalse(
            WifiNetworkBinder.evaluateVpnActive(
                getActiveNetwork = { null },
                getAllNetworks = { arrayOf(wlan0) },
                isVpnNetwork = ::checkCaps,
            ),
        )
    }

    @Test
    fun `VPN transport with NET_CAPABILITY_NOT_VPN does not count as active VPN`() {
        assertFalse(
            WifiNetworkBinder.isVpnCapabilities(
                hasVpnTransport = true,
                hasNotVpnCapability = true,
            ),
        )
    }

    @Test
    fun `exceptions from connectivity queries are caught and return false`() {
        val result = WifiNetworkBinder.evaluateVpnActive<FakeNetwork>(
            getActiveNetwork = { throw SecurityException("denied") },
            getAllNetworks = { emptyArray() },
            isVpnNetwork = ::checkCaps,
        )

        assertFalse(result)
    }

    @Test
    fun `resolveRequestTimeoutMs uses defaults and clamps custom wakeup timeouts`() {
        assertEquals(18_000L, WifiNetworkBinder.resolveRequestTimeoutMs(hasBssid = true, overrideTimeoutMs = null))
        assertEquals(30_000L, WifiNetworkBinder.resolveRequestTimeoutMs(hasBssid = false, overrideTimeoutMs = null))
        assertEquals(12_000L, WifiNetworkBinder.resolveRequestTimeoutMs(hasBssid = true, overrideTimeoutMs = 12_000L))
        assertEquals(3_000L, WifiNetworkBinder.resolveRequestTimeoutMs(hasBssid = false, overrideTimeoutMs = 500L))
        assertEquals(60_000L, WifiNetworkBinder.resolveRequestTimeoutMs(hasBssid = false, overrideTimeoutMs = 180_000L))
        assertEquals(18_000L, WifiNetworkBinder.resolveRequestTimeoutMs(hasBssid = true, overrideTimeoutMs = 0L))
    }

    @Test
    fun `scoreExistingWifiCandidate rejects home router Wi-Fi even when unvalidated so app switches to camera AP`() {
        // Known camera SSIDs always match
        assertEquals(5, WifiNetworkBinder.scoreExistingWifiCandidate("Z_5_8002847", hasInternet = false, isValidated = false))
        assertEquals(4, WifiNetworkBinder.scoreExistingWifiCandidate("Nikon_Z8_1234", hasInternet = true, isValidated = true))

        // Regular home/office router Wi-Fi MUST score 0 even when !isValidated (e.g. China/proxy/captive portal)
        assertEquals(0, WifiNetworkBinder.scoreExistingWifiCandidate("Xiaomi_Home_5G", hasInternet = true, isValidated = false))
        assertEquals(0, WifiNetworkBinder.scoreExistingWifiCandidate("Xiaomi_Home_5G", hasInternet = true, isValidated = true))
        assertEquals(0, WifiNetworkBinder.scoreExistingWifiCandidate(null, hasInternet = true, isValidated = false))

        // Location-off camera AP (hidden SSID, no internet capability) still matches
        assertEquals(3, WifiNetworkBinder.scoreExistingWifiCandidate(null, hasInternet = false, isValidated = false))
        assertEquals(2, WifiNetworkBinder.scoreExistingWifiCandidate(null, hasInternet = false, isValidated = true))
    }
}
