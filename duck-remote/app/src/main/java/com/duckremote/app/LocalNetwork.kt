package com.duckremote.app

import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Handler
import android.os.Looper
import java.net.Inet4Address
import java.net.NetworkInterface
import java.net.SocketException

/**
 * Keeps this app on Wi-Fi even when that Wi-Fi has no internet, where Android would
 * otherwise route traffic over mobile data and never reach the duck.
 */
class LocalNetwork(private val manager: ConnectivityManager, private val onChange: (available: Boolean) -> Unit) {
    private var wifi: Network? = null
    private var isStarted = false
    private var prefersWifi = true // Kept while the app is away: the route that worked last.

    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            wifi = network
            applyRoute()
        }

        // Follows onAvailable, once the address is known; also fires when it changes.
        override fun onLinkPropertiesChanged(network: Network, link: LinkProperties) {
            if (network == wifi && isStarted) onChange(true)
        }

        override fun onLost(network: Network) {
            if (network != wifi) return
            wifi = null
            applyRoute()
            if (isStarted) onChange(false)
        }
    }

    fun start() {
        if (isStarted) return
        isStarted = true
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .build()
        manager.requestNetwork(request, callback, Handler(Looper.getMainLooper()))
    }

    fun stop() {
        if (!isStarted) return
        isStarted = false
        manager.unregisterNetworkCallback(callback)
        wifi = null
        applyRoute()
    }

    /**
     * Switches between Wi-Fi and the system's own routing for the next search. Some VPN apps
     * block direct Wi-Fi traffic but still pass local addresses through themselves.
     */
    fun tryOtherRoute() {
        prefersWifi = !prefersWifi
        applyRoute()
    }

    private fun applyRoute() {
        manager.bindProcessToNetwork(wifi.takeIf { prefersWifi })
    }

    /** Addresses to search: the Wi-Fi we joined, or our own hotspot when the duck joined the phone. */
    fun hosts(): List<String> {
        val joined = wifi?.let(manager::getLinkProperties)?.linkAddresses.orEmpty()
            .mapNotNull { link -> (link.address as? Inet4Address)?.hostAddress?.let { it to link.prefixLength } }
        return (joined + hotspots()).flatMap { (ip, prefix) -> DuckAddress.neighbours(ip, prefix) }.distinct()
    }

    private fun hotspots(): List<Pair<String, Int>> = try {
        NetworkInterface.getNetworkInterfaces()?.toList().orEmpty()
            .filter { it.isUp && HOTSPOT.containsMatchIn(it.name) }
            .flatMap { it.interfaceAddresses }
            .mapNotNull { row -> (row.address as? Inet4Address)?.hostAddress?.let { it to row.networkPrefixLength.toInt() } }
    } catch (_: SocketException) {
        emptyList()
    }

    private companion object {
        val HOTSPOT = Regex("^(ap|swlan|wlan|softap)")
    }
}
