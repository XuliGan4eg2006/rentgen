package dev.rentgen.rentgen

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Display
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {

    companion object {
        private const val CHANNEL = "rentgen/android_vpn"
        private const val VPN_REQUEST_CODE = 4201
        private const val NOTIFICATION_REQUEST_CODE = 4202
    }

    private val executor = Executors.newCachedThreadPool()
    private val mainHandler = Handler(Looper.getMainLooper())

    private var pendingStartConfig: String? = null
    private var pendingStartServer: String = "Rentgen"
    private var pendingStartResult: MethodChannel.Result? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableHighRefreshRate()
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        enableHighRefreshRate()
    }

    override fun onResume() {
        super.onResume()
        enableHighRefreshRate()
    }

    private fun enableHighRefreshRate() {
        try {
            val activeDisplay: Display? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                display
            } else {
                @Suppress("DEPRECATION")
                windowManager.defaultDisplay
            }
            val currentMode = activeDisplay?.mode ?: return
            val bestMode = activeDisplay.supportedModes
                .filter {
                    it.physicalWidth == currentMode.physicalWidth &&
                        it.physicalHeight == currentMode.physicalHeight
                }
                .maxByOrNull { it.refreshRate }
                ?: return
            val params = window.attributes
            if (params.preferredDisplayModeId != bestMode.modeId ||
                params.preferredRefreshRate != bestMode.refreshRate
            ) {
                params.preferredDisplayModeId = bestMode.modeId
                params.preferredRefreshRate = bestMode.refreshRate
                window.attributes = params
            }
        } catch (_: Exception) {
            // Fall back silently to the platform default refresh rate.
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result -> handleCall(call, result) }
    }

    private fun handleCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "start" -> {
                val config = call.argument<String>("config")
                val serverName = call.argument<String>("serverName") ?: "Rentgen"
                if (config.isNullOrEmpty()) {
                    result.error("INVALID_CONFIG", "Missing Xray config JSON", null)
                    return
                }
                val prepareIntent = VpnService.prepare(this)
                if (prepareIntent != null) {
                    pendingStartResult?.error("CANCELLED", "Superseded by another start", null)
                    pendingStartConfig = config
                    pendingStartServer = serverName
                    pendingStartResult = result
                    @Suppress("DEPRECATION")
                    startActivityForResult(prepareIntent, VPN_REQUEST_CODE)
                } else {
                    requestNotificationsIfNeeded()
                    launchVpn(config, serverName, result)
                }
            }
            "stop" -> {
                RentgenVpnService.stop(this)
                executor.execute {
                    val deadline = System.currentTimeMillis() + 5_000
                    while (RentgenVpnService.isRunning && System.currentTimeMillis() < deadline) {
                        Thread.sleep(100)
                    }
                    mainHandler.post { result.success(null) }
                }
            }
            "status" -> {
                result.success(
                    mapOf(
                        "running" to RentgenVpnService.isRunning,
                        "starting" to RentgenVpnService.isStarting,
                        "error" to RentgenVpnService.lastError,
                    )
                )
            }
            "logs" -> {
                executor.execute {
                    val chunk = RentgenVpnService.readNewLogs()
                    mainHandler.post { result.success(chunk) }
                }
            }
            "xrayVersion" -> {
                executor.execute {
                    try {
                        val res = RentgenVpnService.invokeLibXray("xrayVersion")
                        val version = res.optJSONObject("data")?.optString("version")
                            ?: res.optString("version", "")
                        mainHandler.post { result.success(version.ifEmpty { null }) }
                    } catch (e: Exception) {
                        mainHandler.post { result.success(null) }
                    }
                }
            }
            "pingBatch" -> {
                val configs = call.argument<List<Map<String, Any?>>>("configs") ?: emptyList()
                val url = call.argument<String>("url") ?: "http://cp.cloudflare.com/generate_204"
                val timeout = call.argument<Int>("timeout") ?: 8
                executor.execute {
                    try {
                        val geoDir = RentgenVpnService.ensureGeoAssets(applicationContext)
                        val arr = JSONArray()
                        for (item in configs) {
                            val raw = item["xrayJson"] as? String ?: continue
                            val root = JSONObject(raw)
                            val env = root.optJSONObject("env") ?: JSONObject()
                            env.put("xray.location.asset", geoDir.absolutePath)
                            env.put("xray.location.cert", geoDir.absolutePath)
                            root.put("env", env)
                            val entry = JSONObject().put("xrayJson", root.toString())
                            val tag = item["outboundTag"] as? String
                            if (!tag.isNullOrEmpty()) entry.put("outboundTag", tag)
                            arr.put(entry)
                        }
                        val payload = JSONObject()
                            .put("configs", arr)
                            .put("url", url)
                            .put("timeout", timeout)
                            .put("warm", false)
                        val res = RentgenVpnService.invokeLibXray("pingBatch", payload)
                        mainHandler.post { result.success(res.toString()) }
                    } catch (e: Exception) {
                        mainHandler.post {
                            result.error("PING_ERROR", e.message ?: e.toString(), null)
                        }
                    }
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun launchVpn(config: String, serverName: String, result: MethodChannel.Result) {
        RentgenVpnService.start(this, config, serverName)
        executor.execute {
            val deadline = System.currentTimeMillis() + 8_000
            while (System.currentTimeMillis() < deadline) {
                if (RentgenVpnService.isRunning) {
                    mainHandler.post { result.success(null) }
                    return@execute
                }
                val err = RentgenVpnService.lastError
                if (!RentgenVpnService.isStarting && err != null) {
                    mainHandler.post { result.error("VPN_START_FAILED", err, null) }
                    return@execute
                }
                Thread.sleep(100)
            }
            val err = RentgenVpnService.lastError ?: "Android VPN did not start in time"
            mainHandler.post { result.error("VPN_TIMEOUT", err, null) }
        }
    }

    private fun requestNotificationsIfNeeded() {
        if (Build.VERSION.SDK_INT >= 33) {
            if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)
                != PackageManager.PERMISSION_GRANTED
            ) {
                requestPermissions(
                    arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                    NOTIFICATION_REQUEST_CODE
                )
            }
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != VPN_REQUEST_CODE) return
        val res = pendingStartResult
        val cfg = pendingStartConfig
        val srv = pendingStartServer
        pendingStartResult = null
        pendingStartConfig = null
        if (res == null || cfg == null) return
        if (resultCode == Activity.RESULT_OK) {
            requestNotificationsIfNeeded()
            launchVpn(cfg, srv, res)
        } else {
            res.error("VPN_DENIED", "VPN permission was denied", null)
        }
    }
}
