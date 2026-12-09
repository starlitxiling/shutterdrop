package dev.shutterdrop.native_bridge.wifi

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LocalOnlyHotspotManagerTest {
    @Test
    fun selectsNewlyAppearedNonClientWlan1OverVenueWlan0OnQualcommDbs() {
        val candidates = listOf(
            LocalOnlyHotspotManager.Companion.InterfaceIpCandidate(
                interfaceName = "wlan0",
                ip = "192.168.1.105",
                isSiteLocal = true,
            ),
            LocalOnlyHotspotManager.Companion.InterfaceIpCandidate(
                interfaceName = "wlan1",
                ip = "192.168.179.1",
                isSiteLocal = true,
            ),
            LocalOnlyHotspotManager.Companion.InterfaceIpCandidate(
                interfaceName = "rmnet_data0",
                ip = "100.64.12.3",
                isSiteLocal = false,
            ),
            LocalOnlyHotspotManager.Companion.InterfaceIpCandidate(
                interfaceName = "tun0",
                ip = "10.0.0.2",
                isSiteLocal = true,
            ),
        )
        val selected = LocalOnlyHotspotManager.selectHotspotGatewayIp(
            candidates = candidates,
            clientInterfaceNames = setOf("wlan0", "rmnet_data0", "tun0"),
            preExistingInterfaceNames = setOf("wlan0", "rmnet_data0", "tun0"),
        )
        assertEquals("wlan1", selected?.interfaceName)
        assertEquals("192.168.179.1", selected?.ip)
    }

    @Test
    fun selectsApOrSwlanOverOtherInterfacesAndIgnoresClients() {
        val candidates = listOf(
            LocalOnlyHotspotManager.Companion.InterfaceIpCandidate(
                interfaceName = "swlan0",
                ip = "192.168.43.1",
                isSiteLocal = true,
            ),
            LocalOnlyHotspotManager.Companion.InterfaceIpCandidate(
                interfaceName = "wlan0",
                ip = "192.168.0.25",
                isSiteLocal = true,
            ),
        )
        val selected = LocalOnlyHotspotManager.selectHotspotGatewayIp(
            candidates = candidates,
            clientInterfaceNames = setOf("wlan0"),
        )
        assertEquals("swlan0", selected?.interfaceName)
        assertEquals("192.168.43.1", selected?.ip)
    }

    @Test
    fun returnsNullWhenOnlyClientAndCellularInterfacesExist() {
        val candidates = listOf(
            LocalOnlyHotspotManager.Companion.InterfaceIpCandidate(
                interfaceName = "wlan0",
                ip = "192.168.1.10",
                isSiteLocal = true,
            ),
            LocalOnlyHotspotManager.Companion.InterfaceIpCandidate(
                interfaceName = "rmnet0",
                ip = "10.12.0.5",
                isSiteLocal = true,
            ),
            LocalOnlyHotspotManager.Companion.InterfaceIpCandidate(
                interfaceName = "ap0",
                ip = "169.254.1.2",
                isSiteLocal = false,
            ),
        )
        val selected = LocalOnlyHotspotManager.selectHotspotGatewayIp(
            candidates = candidates,
            clientInterfaceNames = setOf("wlan0", "rmnet0"),
        )
        assertNull(selected)
    }

    @Test
    fun rfc1918HelperRejectsCgnatAndPublicIps() {
        assertTrue(LocalOnlyHotspotManager.isRfc1918PrivateIpv4("192.168.43.1"))
        assertTrue(LocalOnlyHotspotManager.isRfc1918PrivateIpv4("10.0.0.1"))
        assertTrue(LocalOnlyHotspotManager.isRfc1918PrivateIpv4("172.16.0.1"))
        assertFalse(LocalOnlyHotspotManager.isRfc1918PrivateIpv4("100.64.10.2"))
        assertFalse(LocalOnlyHotspotManager.isRfc1918PrivateIpv4("8.8.8.8"))
    }
}
