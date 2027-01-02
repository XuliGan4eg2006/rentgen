package dev.rentgen.rentgen

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.VpnService
import android.os.Build
import android.os.ParcelFileDescriptor
import libXray.DialerController
import libXray.LibXray
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.RandomAccessFile
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong

/**
 * Foreground Android [VpnService] hosting embedded `libXray` via its native
 * TUN inbound (`xray.tun.fd`). Excludes Rentgen's own package and registers a
 * [DialerController] so Xray outbound sockets never loop back into the tunnel.
 */
class RentgenVpnService : VpnService() {

    companion object {
        const val ACTION_START = "dev.rentgen.rentgen.vpn.START"
        const val ACTION_STOP = "dev.rentgen.rentgen.vpn.STOP"
        const val EXTRA_CONFIG = "config"
        const val EXTRA_SERVER_NAME = "serverName"
        private const val EXTRA_START_SEQ = "startSeq"

        private const val CHANNEL_ID = "rentgen_vpn_channel"
        private const val NOTIFICATION_ID = 1001
        private const val MAX_LOG_CHUNK = 48 * 1024

        private val worker = Executors.newSingleThreadExecutor()
        private val logLock = Any()
        private val startSeq = AtomicLong(0L)

        @Volatile
        var isRunning: Boolean = false
            private set

        @Volatile
        var isStarting: Boolean = false
            private set

        @Volatile
        var lastError: String? = null
            private set

        @Volatile
        private var activeLogFile: File? = null

        @Volatile
        private var logOffset: Long = 0L

        fun ensureGeoAssets(context: Context): File {
            val geoDir = File(context.filesDir, "geo")
            if (!geoDir.exists()) geoDir.mkdirs()
            val names = try {
                context.assets.list("geo") ?: emptyArray()
            } catch (_: Exception) {
                emptyArray()
            }
            for (name in names) {
                val target = File(geoDir, name)
                if (target.exists() && target.length() > 1024) continue
                try {
                    context.assets.open("geo/$name").use { input ->
                        val tmp = File(geoDir, "$name.tmp")
                        tmp.outputStream().use { output -> input.copyTo(output) }
                        if (target.exists()) target.delete()
                        tmp.renameTo(target)
                    }
                } catch (_: Exception) {
                    // Best-effort extraction; Xray can still run configs without geo rules.
                }
            }
            return geoDir
        }

        fun invokeLibXray(method: String, payload: JSONObject? = null): JSONObject {
            val req = JSONObject()
            req.put("apiVersion", 3)
            req.put("method", method)
            if (payload != null) req.put("payload", payload)
            val raw = LibXray.invoke(req.toString())
                ?: throw IllegalStateException("libXray returned null")
            return JSONObject(raw)
        }

        fun readNewLogs(): String {
            synchronized(logLock) {
                val file = activeLogFile ?: return ""
                if (!file.exists()) return ""
                return try {
                    RandomAccessFile(file, "r").use { raf ->
                        val length = raf.length()
                        if (length <= logOffset) return ""
                        val start = maxOf(logOffset, length - MAX_LOG_CHUNK)
                        raf.seek(start)
                        val count = (length - start).toInt().coerceAtMost(MAX_LOG_CHUNK)
                        val buf = ByteArray(count)
                        val read = raf.read(buf)
                        if (read <= 0) return ""
                        logOffset = start + read
                        String(buf, 0, read, Charsets.UTF_8)
                    }
                } catch (_: Exception) {
                    ""
                }
            }
        }

        fun start(context: Context, configJson: String, serverName: String) {
            val seq = startSeq.incrementAndGet()
            lastError = null
            isStarting = true
            RentgenWidgetStore.setVpnState(context, "connecting", serverName)
            RentgenWidgetUpdater.updateAll(context)
            val intent = Intent(context, RentgenVpnService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_CONFIG, configJson)
                putExtra(EXTRA_SERVER_NAME, serverName)
                putExtra(EXTRA_START_SEQ, seq)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            val stopAtSeq = startSeq.get()
            val intent = Intent(context, RentgenVpnService::class.java).apply {
                action = ACTION_STOP
                putExtra(EXTRA_START_SEQ, stopAtSeq)
            }
            context.startService(intent)
        }
    }

    private var tunInterface: ParcelFileDescriptor? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    private fun registerUnderlyingNetworkCallback() {
        unregisterUnderlyingNetworkCallback()
        val cm = getSystemService(ConnectivityManager::class.java) ?: return
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                updateUnderlyingNetwork(cm, network)
            }

            override fun onCapabilitiesChanged(
                network: Network,
                networkCapabilities: NetworkCapabilities,
            ) {
                updateUnderlyingNetwork(cm, network)
            }

            override fun onLost(network: Network) {
                updateUnderlyingNetwork(cm, null)
            }
        }
        try {
            cm.registerDefaultNetworkCallback(callback)
            networkCallback = callback
            updateUnderlyingNetwork(cm, cm.activeNetwork)
        } catch (_: Exception) {
            // Fall back to system default underlying network if callback fails.
        }
    }

    private fun updateUnderlyingNetwork(cm: ConnectivityManager, preferred: Network?) {
        try {
            val candidate = preferred ?: cm.activeNetwork
            val caps = candidate?.let { cm.getNetworkCapabilities(it) }
            val isPhysical = candidate != null &&
                caps != null &&
                !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)
            setUnderlyingNetworks(if (isPhysical) arrayOf(candidate) else null)
        } catch (_: Exception) {
            // Best-effort; service may be tearing down.
        }
    }

    private fun unregisterUnderlyingNetworkCallback() {
        val cb = networkCallback ?: return
        networkCallback = null
        try {
            getSystemService(ConnectivityManager::class.java)?.unregisterNetworkCallback(cb)
        } catch (_: Exception) {
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                val stopAtSeq = intent.getLongExtra(EXTRA_START_SEQ, startSeq.get())
                worker.execute { stopTunnel(stopAtSeq) }
                return START_NOT_STICKY
            }
            ACTION_START -> {
                val configJson = intent.getStringExtra(EXTRA_CONFIG) ?: ""
                val serverName = intent.getStringExtra(EXTRA_SERVER_NAME) ?: "Rentgen"
                val seq = intent.getLongExtra(EXTRA_START_SEQ, startSeq.get())
                startForegroundCompat(buildNotification(serverName, connecting = true))
                worker.execute { startTunnel(configJson, serverName, seq) }
                return START_STICKY
            }
        }
        return START_NOT_STICKY
    }

    override fun onRevoke() {
        val seq = startSeq.get()
        worker.execute { stopTunnel(seq) }
        super.onRevoke()
    }

    override fun onDestroy() {
        val seq = startSeq.get()
        worker.execute { stopTunnel(seq) }
        super.onDestroy()
    }

    private fun startTunnel(configJson: String, serverName: String, seq: Long) {
        if (startSeq.get() != seq) return
        try {
            if (isRunning) {
                stopCoreOnly()
            }
            val geoDir = ensureGeoAssets(applicationContext)
            val builder = Builder()
                .setSession("Rentgen")
                .setMtu(1500)
                .addAddress("169.254.10.1", 30)
                .addRoute("0.0.0.0", 0)
                .addAddress("fd00:7265:6e74::1", 64)
                .addRoute("::", 0)
                .addDnsServer("1.1.1.1")
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                builder.setMetered(false)
            }
            applySplitTunneling(builder)

            val pfd = builder.establish()
                ?: throw IllegalStateException("Android did not grant VPN interface")
            tunInterface = pfd
            registerUnderlyingNetworkCallback()

            val controller = DialerController { fd -> protect(fd.toInt()) }
            LibXray.registerDialerController(controller)
            try {
                LibXray.setDNS(controller, "1.1.1.1:53")
            } catch (_: Exception) {
                // Optional on Android when disallowedApplication is active.
            }

            val logFile = prepareLogFile()
            val preparedConfig = prepareXrayConfig(configJson, pfd.fd, geoDir, logFile)
            val payload = JSONObject().put("xrayJson", preparedConfig)
            val response = invokeLibXray("runXray", payload)
            if (!response.optBoolean("success", false)) {
                val err = response.optString("error", "libXray failed to start")
                throw IllegalStateException(err)
            }

            lastError = null
            isRunning = true
            isStarting = false
            updateNotification(serverName, connecting = false)
            RentgenWidgetStore.setVpnState(applicationContext, "connected", serverName)
            RentgenWidgetUpdater.updateAll(applicationContext)
        } catch (e: Exception) {
            lastError = e.message ?: e.toString()
            isRunning = false
            isStarting = false
            stopCoreOnly()
            RentgenWidgetStore.setVpnState(applicationContext, "disconnected")
            RentgenWidgetUpdater.updateAll(applicationContext)
            stopForegroundCompat()
            stopSelf()
        }
    }

    private fun applySplitTunneling(builder: Builder) {
        val (mode, rawPackages) = RentgenWidgetStore.loadSplitTunnel(applicationContext)
        val packages = rawPackages
            .map { it.trim() }
            .filter { it.isNotEmpty() && it != packageName }

        if (mode == "only" && packages.isNotEmpty()) {
            // Android forbids combining addAllowedApplication and
            // addDisallowedApplication on the same Builder. Excluding
            // packageName from the allowed list keeps Xray out of the TUN.
            var added = 0
            for (pkg in packages) {
                try {
                    builder.addAllowedApplication(pkg)
                    added++
                } catch (_: Exception) {
                    // Skip uninstalled or inaccessible packages.
                }
            }
            if (added > 0) return
        }

        try {
            builder.addDisallowedApplication(packageName)
        } catch (_: Exception) {
            // Ignore if disallowed list fails on restricted profiles.
        }
        if (mode == "bypass") {
            for (pkg in packages) {
                try {
                    builder.addDisallowedApplication(pkg)
                } catch (_: Exception) {
                    // Skip uninstalled or inaccessible packages.
                }
            }
        }
    }

    private fun stopTunnel(stopAtSeq: Long) {
        stopCoreOnly()
        isRunning = false
        // If a newer start() was already queued (e.g. server switch), keep
        // isStarting = true and do not tear down the foreground service so
        // the queued ACTION_START can proceed without triggering a fake crash.
        if (startSeq.get() != stopAtSeq) return
        isStarting = false
        RentgenWidgetStore.setVpnState(applicationContext, "disconnected")
        RentgenWidgetUpdater.updateAll(applicationContext)
        stopForegroundCompat()
        stopSelf()
    }

    private fun stopCoreOnly() {
        unregisterUnderlyingNetworkCallback()
        try {
            invokeLibXray("stopXray")
        } catch (_: Exception) {
        }
        try {
            LibXray.resetDNS()
        } catch (_: Exception) {
        }
        try {
            tunInterface?.close()
        } catch (_: Exception) {
        }
        tunInterface = null
    }

    private fun prepareLogFile(): File {
        synchronized(logLock) {
            val dir = File(cacheDir, "xray-logs")
            if (!dir.exists()) dir.mkdirs()
            val file = File(dir, "core.log")
            file.writeText("")
            activeLogFile = file
            logOffset = 0L
            return file
        }
    }

    private fun prepareXrayConfig(
        rawJson: String,
        tunFd: Int,
        geoDir: File,
        logFile: File,
    ): String {
        val root = JSONObject(rawJson)
        val inbounds = root.optJSONArray("inbounds") ?: JSONArray()
        var hasTun = false
        for (i in 0 until inbounds.length()) {
            val ib = inbounds.optJSONObject(i) ?: continue
            if (ib.optString("protocol") == "tun") {
                hasTun = true
                ib.put("settings", JSONObject().put("name", "tun0").put("mtu", 1500))
            }
        }
        if (!hasTun) {
            val tun = JSONObject()
                .put("tag", "tun")
                .put("protocol", "tun")
                .put("settings", JSONObject().put("name", "tun0").put("mtu", 1500))
                .put(
                    "sniffing",
                    JSONObject()
                        .put("enabled", true)
                        .put("destOverride", JSONArray().put("http").put("tls").put("quic"))
                )
            val updated = JSONArray().put(tun)
            for (i in 0 until inbounds.length()) {
                updated.put(inbounds.get(i))
            }
            root.put("inbounds", updated)
        } else {
            root.put("inbounds", inbounds)
        }

        val env = root.optJSONObject("env") ?: JSONObject()
        env.put("xray.tun.fd", tunFd.toString())
        env.put("xray.location.asset", geoDir.absolutePath)
        env.put("xray.location.cert", geoDir.absolutePath)
        root.put("env", env)

        val log = root.optJSONObject("log") ?: JSONObject()
        log.put("access", logFile.absolutePath)
        log.put("error", logFile.absolutePath)
        root.put("log", log)

        return root.toString()
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "Rentgen VPN",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "Active Xray VPN tunnel status"
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    private fun buildNotification(serverName: String, connecting: Boolean): Notification {
        ensureNotificationChannel()
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val immutable = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_IMMUTABLE
        } else {
            0
        }
        val openPending = PendingIntent.getActivity(
            this,
            0,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or immutable
        )
        val stopIntent = Intent(this, RentgenVpnService::class.java).apply {
            action = ACTION_STOP
        }
        val stopPending = PendingIntent.getService(
            this,
            1,
            stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or immutable
        )

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setContentTitle(if (connecting) "Connecting…" else "Connected")
            .setContentText(serverName)
            .setSmallIcon(R.drawable.ic_rentgen_status)
            .setColor(0xFF84D2E6.toInt())
            .setOngoing(true)
            .setContentIntent(openPending)
            .addAction(
                Notification.Action.Builder(
                    null,
                    "Disconnect",
                    stopPending
                ).build()
            )
            .build()
    }

    private fun updateNotification(serverName: String, connecting: Boolean) {
        val manager = getSystemService(NotificationManager::class.java) ?: return
        manager.notify(NOTIFICATION_ID, buildNotification(serverName, connecting))
    }

    private fun startForegroundCompat(notification: Notification) {
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun stopForegroundCompat() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
    }
}
