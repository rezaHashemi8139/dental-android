package ir.dental.mobile.platform

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import ir.dental.mobile.async.loop
import ir.dental.mobile.bridge.ComputerFinder
import java.net.Inet4Address
import java.net.InetAddress
import java.util.concurrent.Executor

private const val TYPE = "_dentalphone._tcp"

/**
 * Finds the presence records of the clinic's computers with Android's own service (FR-1, FR-2). Their names are random and are
 * not shown.
 */
class PresenceFinder(context: Context) : ComputerFinder {
    private val service = context.getSystemService(NsdManager::class.java)
    private var search: Search? = null

    /** Without it many phones drop the computers' answers, which go to everyone in the network, to save power. */
    private val listening = context.getSystemService(WifiManager::class.java).createMulticastLock("dental").apply { setReferenceCounted(false) }

    override val addresses get() = search?.found?.values?.flatten().orEmpty()

    override fun start(changed: () -> Unit) {
        stop()
        val started = Search(changed)
        search = started
        listening.acquire()
        service.discoverServices(TYPE, NsdManager.PROTOCOL_DNS_SD, started)
    }

    override fun stop() {
        val old = search ?: return
        search = null
        old.end()
        listening.release()
    }

    /** Android calls it from threads of its own; everything happens on the main one. */
    private inner class Search(private val changed: () -> Unit) : NsdManager.DiscoveryListener {
        val found = LinkedHashMap<String, List<String>>()

        /** Before Android 14 it resolves one at a time: the others wait here. */
        private val waiting = ArrayDeque<NsdServiceInfo>()
        private var resolving = false
        private val watching = HashMap<String, NsdManager.ServiceInfoCallback>()
        private var isRunning = false

        private fun onMain(work: () -> Unit) = loop.post { if (search === this) work() }

        fun end() {
            // One that did not start yet is stopped as soon as it does.
            if (isRunning) runCatching { service.stopServiceDiscovery(this) }
            if (Build.VERSION.SDK_INT >= 34) {
                watching.values.forEach { runCatching { service.unregisterServiceInfoCallback(it) } }
            }
            watching.clear()
        }

        private fun resolved(info: NsdServiceInfo) {
            val hosts: List<InetAddress> =
                if (Build.VERSION.SDK_INT >= 34) info.hostAddresses else @Suppress("DEPRECATION") listOfNotNull(info.host)
            found[info.serviceName] = hosts.filterIsInstance<Inet4Address>().map { "${it.hostAddress}:${info.port}" }
            changed()
        }

        override fun onDiscoveryStarted(type: String) = loop.post {
            isRunning = true
            if (search !== this) end()
        }

        override fun onServiceFound(info: NsdServiceInfo) = onMain {
            if (Build.VERSION.SDK_INT >= 34) {
                watch(info)
            } else {
                waiting += info
                resolveNext()
            }
        }

        @android.annotation.TargetApi(34)
        private fun watch(info: NsdServiceInfo) {
            if (info.serviceName in watching) return
            val callback = object : NsdManager.ServiceInfoCallback {
                override fun onServiceInfoCallbackRegistrationFailed(error: Int) {}

                override fun onServiceUpdated(info: NsdServiceInfo) = onMain { resolved(info) }

                override fun onServiceLost() {}

                override fun onServiceInfoCallbackUnregistered() {}
            }
            watching[info.serviceName] = callback
            runCatching { service.registerServiceInfoCallback(info, Executor(Runnable::run), callback) }
        }

        private fun resolveNext() {
            if (resolving) return
            val next = waiting.removeFirstOrNull() ?: return
            resolving = true
            @Suppress("DEPRECATION")
            service.resolveService(
                next,
                object : NsdManager.ResolveListener {
                    override fun onServiceResolved(info: NsdServiceInfo) = onMain {
                        resolving = false
                        resolved(info)
                        resolveNext()
                    }

                    override fun onResolveFailed(info: NsdServiceInfo, error: Int) = onMain {
                        resolving = false
                        resolveNext()
                    }
                },
            )
        }

        override fun onServiceLost(info: NsdServiceInfo) = onMain {
            waiting.removeAll { it.serviceName == info.serviceName }
            if (Build.VERSION.SDK_INT >= 34) {
                watching.remove(info.serviceName)?.let { runCatching { service.unregisterServiceInfoCallback(it) } }
            }
            if (found.remove(info.serviceName) != null) changed()
        }

        override fun onDiscoveryStopped(type: String) {}

        // Without the service nothing is found, and the screen says so.
        override fun onStartDiscoveryFailed(type: String, error: Int) {}

        override fun onStopDiscoveryFailed(type: String, error: Int) {}
    }
}
