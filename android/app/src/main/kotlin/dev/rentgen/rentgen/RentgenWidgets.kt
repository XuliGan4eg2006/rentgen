package dev.rentgen.rentgen

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.net.VpnService
import android.os.Build
import android.view.View
import android.widget.RemoteViews
import android.widget.RemoteViewsService
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

data class WidgetServerItem(
    val id: String,
    val name: String,
    val countryCode: String,
    val stack: String,
    val pingMs: Int?,
)

data class WidgetSnapshot(
    val status: String,
    val selectedId: String,
    val selectedName: String,
    val selectedCountry: String,
    val selectedStack: String,
    val selectedPingMs: Int?,
    val exitIp: String,
    val coreSummary: String,
    val servers: List<WidgetServerItem>,
) {
    val isConnected: Boolean get() = status == "connected"
    val isBusy: Boolean get() = status == "connecting" || status == "disconnecting"
}

object RentgenWidgetStore {
    private const val PREFS = "rentgen_widget_prefs"
    private const val KEY_STATUS = "status"
    private const val KEY_SELECTED_ID = "selected_id"
    private const val KEY_SELECTED_NAME = "selected_name"
    private const val KEY_SELECTED_CC = "selected_cc"
    private const val KEY_SELECTED_STACK = "selected_stack"
    private const val KEY_SELECTED_PING = "selected_ping"
    private const val KEY_EXIT_IP = "exit_ip"
    private const val KEY_CORE_SUMMARY = "core_summary"
    private const val KEY_SERVERS_JSON = "servers_json"
    private const val KEY_PENDING_SELECTED_ID = "pending_selected_id"
    private const val KEY_PENDING_ACTION = "pending_action"

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun configFile(context: Context, serverId: String): File {
        val dir = File(context.applicationContext.filesDir, "widget_configs")
        if (!dir.exists()) dir.mkdirs()
        val safe = serverId.replace(Regex("[^a-zA-Z0-9._-]"), "_")
        return File(dir, "$safe.json")
    }

    fun load(context: Context): WidgetSnapshot {
        val p = prefs(context)
        val storedStatus = p.getString(KEY_STATUS, "disconnected") ?: "disconnected"
        // Reconcile with live in-process VpnService state when available.
        val status = when {
            RentgenVpnService.isRunning -> "connected"
            RentgenVpnService.isStarting -> "connecting"
            storedStatus == "connected" || storedStatus == "connecting" -> "disconnected"
            else -> storedStatus
        }
        val pingRaw = p.getInt(KEY_SELECTED_PING, -1)
        val servers = parseServers(p.getString(KEY_SERVERS_JSON, "[]") ?: "[]")
        return WidgetSnapshot(
            status = status,
            selectedId = p.getString(KEY_SELECTED_ID, "") ?: "",
            selectedName = p.getString(KEY_SELECTED_NAME, "") ?: "",
            selectedCountry = p.getString(KEY_SELECTED_CC, "") ?: "",
            selectedStack = p.getString(KEY_SELECTED_STACK, "") ?: "",
            selectedPingMs = if (pingRaw > 0) pingRaw else null,
            exitIp = if (status == "connected") (p.getString(KEY_EXIT_IP, "") ?: "") else "",
            coreSummary = if (status == "connected") (p.getString(KEY_CORE_SUMMARY, "") ?: "") else "",
            servers = servers,
        )
    }

    private fun parseServers(raw: String): List<WidgetServerItem> {
        return try {
            val arr = JSONArray(raw)
            val list = ArrayList<WidgetServerItem>(arr.length())
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                val id = o.optString("id", "")
                if (id.isEmpty()) continue
                val ping = o.optInt("pingMs", -1)
                list.add(
                    WidgetServerItem(
                        id = id,
                        name = o.optString("name", id),
                        countryCode = o.optString("cc", ""),
                        stack = o.optString("stack", ""),
                        pingMs = if (ping > 0) ping else null,
                    )
                )
            }
            list
        } catch (_: Exception) {
            emptyList()
        }
    }

    fun saveFromFlutter(
        context: Context,
        status: String,
        selectedId: String,
        selectedName: String,
        selectedCountry: String,
        selectedStack: String,
        selectedPingMs: Int?,
        exitIp: String,
        coreSummary: String,
        serversJson: String?,
        configs: Map<String, String>?,
    ) {
        val editor = prefs(context).edit()
            .putString(KEY_STATUS, status)
            .putString(KEY_SELECTED_ID, selectedId)
            .putString(KEY_SELECTED_NAME, selectedName)
            .putString(KEY_SELECTED_CC, selectedCountry)
            .putString(KEY_SELECTED_STACK, selectedStack)
            .putInt(KEY_SELECTED_PING, selectedPingMs ?: -1)
            .putString(KEY_EXIT_IP, exitIp)
            .putString(KEY_CORE_SUMMARY, coreSummary)
        if (serversJson != null) {
            editor.putString(KEY_SERVERS_JSON, serversJson)
        }
        editor.apply()

        if (configs != null) {
            writeConfigs(context, configs)
        }
    }

    private fun writeConfigs(context: Context, configs: Map<String, String>) {
        try {
            val dir = File(context.applicationContext.filesDir, "widget_configs")
            if (!dir.exists()) dir.mkdirs()
            val expectedNames = HashSet<String>(configs.size)
            for ((id, json) in configs) {
                if (id.isEmpty() || json.isEmpty()) continue
                val target = configFile(context, id)
                expectedNames.add(target.name)
                val tmp = File(dir, "${target.name}.tmp")
                tmp.writeText(json, Charsets.UTF_8)
                if (target.exists()) target.delete()
                tmp.renameTo(target)
            }
            dir.listFiles()?.forEach { f ->
                if (f.isFile && !expectedNames.contains(f.name)) {
                    f.delete()
                }
            }
        } catch (_: Exception) {
            // Best-effort cache for headless widget starts.
        }
    }

    fun readConfig(context: Context, serverId: String): String? {
        if (serverId.isEmpty()) return null
        return try {
            val f = configFile(context, serverId)
            if (f.isFile && f.length() > 2) f.readText(Charsets.UTF_8) else null
        } catch (_: Exception) {
            null
        }
    }

    fun setVpnState(context: Context, status: String, serverName: String? = null) {
        val editor = prefs(context).edit().putString(KEY_STATUS, status)
        if (!serverName.isNullOrEmpty()) {
            editor.putString(KEY_SELECTED_NAME, serverName)
        }
        if (status == "disconnected") {
            editor.putString(KEY_EXIT_IP, "").putString(KEY_CORE_SUMMARY, "")
        }
        editor.apply()
    }

    fun selectServerFromWidget(context: Context, serverId: String): WidgetServerItem? {
        val snap = load(context)
        val picked = snap.servers.firstOrNull { it.id == serverId } ?: return null
        prefs(context).edit()
            .putString(KEY_SELECTED_ID, picked.id)
            .putString(KEY_SELECTED_NAME, picked.name)
            .putString(KEY_SELECTED_CC, picked.countryCode)
            .putString(KEY_SELECTED_STACK, picked.stack)
            .putInt(KEY_SELECTED_PING, picked.pingMs ?: -1)
            .putString(KEY_PENDING_SELECTED_ID, picked.id)
            .apply()
        return picked
    }

    fun setPendingAction(context: Context, action: String) {
        prefs(context).edit().putString(KEY_PENDING_ACTION, action).apply()
    }

    fun consumePendingEvent(context: Context): Map<String, String?> {
        val p = prefs(context)
        val sel = p.getString(KEY_PENDING_SELECTED_ID, null)
        val act = p.getString(KEY_PENDING_ACTION, null)
        if (sel != null || act != null) {
            p.edit()
                .remove(KEY_PENDING_SELECTED_ID)
                .remove(KEY_PENDING_ACTION)
                .apply()
        }
        return mapOf(
            "selectedId" to sel,
            "action" to act,
        )
    }
}

object RentgenWidgetUpdater {
    const val ACTION_TOGGLE = "dev.rentgen.rentgen.widget.ACTION_TOGGLE"
    const val ACTION_SELECT_SERVER = "dev.rentgen.rentgen.widget.ACTION_SELECT_SERVER"
    const val EXTRA_SERVER_ID = "server_id"
    const val EXTRA_WIDGET_ACTION = "rentgen_widget_action"

    fun updateAll(context: Context) {
        val appContext = context.applicationContext
        val manager = AppWidgetManager.getInstance(appContext)
        val snap = RentgenWidgetStore.load(appContext)

        val toggleIds = manager.getAppWidgetIds(
            ComponentName(appContext, RentgenToggleWidgetProvider::class.java)
        )
        for (id in toggleIds) {
            manager.updateAppWidget(id, buildToggleViews(appContext, snap))
        }

        val statusIds = manager.getAppWidgetIds(
            ComponentName(appContext, RentgenStatusWidgetProvider::class.java)
        )
        for (id in statusIds) {
            manager.updateAppWidget(id, buildStatusViews(appContext, snap))
        }

        val controlIds = manager.getAppWidgetIds(
            ComponentName(appContext, RentgenControlWidgetProvider::class.java)
        )
        for (id in controlIds) {
            manager.updateAppWidget(id, buildControlViews(appContext, id, snap))
        }
        if (controlIds.isNotEmpty()) {
            @Suppress("DEPRECATION")
            manager.notifyAppWidgetViewDataChanged(controlIds, R.id.widget_server_list)
        }
    }

    private fun togglePendingIntent(context: Context, requestCode: Int): PendingIntent {
        val intent = Intent(context, RentgenWidgetActionReceiver::class.java).apply {
            action = ACTION_TOGGLE
        }
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0
        return PendingIntent.getBroadcast(context, requestCode, intent, flags)
    }

    private fun openAppPendingIntent(context: Context, requestCode: Int): PendingIntent {
        val intent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0
        return PendingIntent.getActivity(context, requestCode, intent, flags)
    }

    private fun selectTemplatePendingIntent(context: Context, widgetId: Int): PendingIntent {
        val intent = Intent(context, RentgenWidgetActionReceiver::class.java).apply {
            action = ACTION_SELECT_SERVER
        }
        // Fill-in intents from RemoteViewsService items require FLAG_MUTABLE on API 31+
        // with an explicit component-targeted Intent.
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
        return PendingIntent.getBroadcast(context, 7000 + widgetId, intent, flags)
    }

    private fun applyPowerButtonStyle(views: RemoteViews, snap: WidgetSnapshot) {
        val bgRes = when {
            snap.isConnected -> R.drawable.widget_btn_on
            snap.isBusy -> R.drawable.widget_btn_busy
            else -> R.drawable.widget_btn_off
        }
        val iconRes = if (snap.isConnected || snap.isBusy) {
            R.drawable.ic_widget_power_light
        } else {
            R.drawable.ic_widget_power_dark
        }
        views.setInt(R.id.widget_toggle_btn, "setBackgroundResource", bgRes)
        views.setImageViewResource(R.id.widget_toggle_icon, iconRes)
    }

    private fun statusTitle(context: Context, snap: WidgetSnapshot): String = when (snap.status) {
        "connected" -> context.getString(R.string.widget_connected)
        "connecting", "disconnecting" -> context.getString(R.string.widget_connecting)
        else -> context.getString(R.string.widget_not_connected)
    }

    private fun subInfoLine(snap: WidgetSnapshot): String {
        val parts = ArrayList<String>(3)
        if (snap.isConnected) {
            if (snap.coreSummary.isNotEmpty()) parts.add(snap.coreSummary)
            if (snap.exitIp.isNotEmpty()) parts.add("IP ${snap.exitIp}")
        } else {
            if (snap.selectedStack.isNotEmpty()) parts.add(snap.selectedStack)
            if (snap.selectedPingMs != null) parts.add("${snap.selectedPingMs} ms")
        }
        return parts.joinToString(" · ")
    }

    fun buildToggleViews(context: Context, snap: WidgetSnapshot): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.widget_toggle)
        applyPowerButtonStyle(views, snap)
        val stateLabel = when {
            snap.isConnected -> context.getString(R.string.widget_state_on)
            snap.isBusy -> context.getString(R.string.widget_state_busy)
            else -> context.getString(R.string.widget_state_off)
        }
        views.setTextViewText(R.id.widget_toggle_state, stateLabel)
        views.setTextColor(
            R.id.widget_toggle_state,
            if (snap.isConnected) 0xFF84D2E6.toInt() else 0xFFB4C6CB.toInt(),
        )
        val pi = togglePendingIntent(context, 6001)
        views.setOnClickPendingIntent(R.id.widget_root, pi)
        views.setOnClickPendingIntent(R.id.widget_toggle_btn, pi)
        return views
    }

    fun buildStatusViews(context: Context, snap: WidgetSnapshot): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.widget_status)
        applyHeaderInfo(context, views, snap)
        applyPowerButtonStyle(views, snap)
        views.setOnClickPendingIntent(R.id.widget_toggle_btn, togglePendingIntent(context, 6002))
        views.setOnClickPendingIntent(R.id.widget_info_area, openAppPendingIntent(context, 6102))
        return views
    }

    fun buildControlViews(context: Context, widgetId: Int, snap: WidgetSnapshot): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.widget_control)
        applyHeaderInfo(context, views, snap)
        applyPowerButtonStyle(views, snap)
        views.setOnClickPendingIntent(R.id.widget_toggle_btn, togglePendingIntent(context, 6003))
        views.setOnClickPendingIntent(R.id.widget_info_area, openAppPendingIntent(context, 6103))

        val serviceIntent = Intent(context, RentgenWidgetListService::class.java).apply {
            putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, widgetId)
            data = Uri.parse(toUri(Intent.URI_INTENT_SCHEME))
        }
        @Suppress("DEPRECATION")
        views.setRemoteAdapter(R.id.widget_server_list, serviceIntent)
        views.setEmptyView(R.id.widget_server_list, R.id.widget_empty)
        views.setPendingIntentTemplate(
            R.id.widget_server_list,
            selectTemplatePendingIntent(context, widgetId),
        )
        return views
    }

    private fun applyHeaderInfo(context: Context, views: RemoteViews, snap: WidgetSnapshot) {
        views.setImageViewResource(
            R.id.widget_status_dot,
            if (snap.isConnected) R.drawable.widget_dot_on else R.drawable.widget_dot_off,
        )
        views.setTextViewText(R.id.widget_status_title, statusTitle(context, snap))
        views.setTextViewText(
            R.id.widget_server_name,
            snap.selectedName.ifEmpty { context.getString(R.string.widget_no_server) },
        )
        val sub = subInfoLine(snap)
        if (sub.isNotEmpty()) {
            views.setViewVisibility(R.id.widget_subinfo, View.VISIBLE)
            views.setTextViewText(R.id.widget_subinfo, sub)
        } else {
            views.setViewVisibility(R.id.widget_subinfo, View.GONE)
        }
    }
}

class RentgenToggleWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        val snap = RentgenWidgetStore.load(context)
        for (id in appWidgetIds) {
            appWidgetManager.updateAppWidget(id, RentgenWidgetUpdater.buildToggleViews(context, snap))
        }
    }
}

class RentgenStatusWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        val snap = RentgenWidgetStore.load(context)
        for (id in appWidgetIds) {
            appWidgetManager.updateAppWidget(id, RentgenWidgetUpdater.buildStatusViews(context, snap))
        }
    }
}

class RentgenControlWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        val snap = RentgenWidgetStore.load(context)
        for (id in appWidgetIds) {
            appWidgetManager.updateAppWidget(
                id,
                RentgenWidgetUpdater.buildControlViews(context, id, snap),
            )
        }
        @Suppress("DEPRECATION")
        appWidgetManager.notifyAppWidgetViewDataChanged(appWidgetIds, R.id.widget_server_list)
    }
}

class RentgenWidgetListService : RemoteViewsService() {
    override fun onGetViewFactory(intent: Intent): RemoteViewsFactory =
        RentgenServerListFactory(applicationContext)
}

private class RentgenServerListFactory(
    private val context: Context,
) : RemoteViewsService.RemoteViewsFactory {
    private var items: List<WidgetServerItem> = emptyList()
    private var selectedId: String = ""

    override fun onCreate() = reload()
    override fun onDataSetChanged() = reload()
    override fun onDestroy() {
        items = emptyList()
    }

    private fun reload() {
        val snap = RentgenWidgetStore.load(context)
        items = snap.servers
        selectedId = snap.selectedId
    }

    override fun getCount(): Int = items.size

    override fun getViewAt(position: Int): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.widget_server_item)
        if (position < 0 || position >= items.size) return views
        val item = items[position]
        val isSelected = item.id == selectedId

        views.setInt(
            R.id.widget_server_row,
            "setBackgroundResource",
            if (isSelected) R.drawable.widget_item_selected else android.R.color.transparent,
        )
        views.setTextViewText(R.id.widget_item_cc, item.countryCode.ifEmpty { "··" })
        views.setTextViewText(R.id.widget_item_name, item.name)
        views.setTextColor(
            R.id.widget_item_name,
            if (isSelected) 0xFF84D2E6.toInt() else 0xFFEBF2F4.toInt(),
        )
        views.setTextViewText(R.id.widget_item_meta, item.stack)
        val pingText = item.pingMs?.let { "${it} ms" } ?: "—"
        views.setTextViewText(R.id.widget_item_ping, pingText)
        views.setTextColor(
            R.id.widget_item_ping,
            if (item.pingMs != null) 0xFF84D2E6.toInt() else 0xFF6B7F84.toInt(),
        )

        val fillIn = Intent().apply {
            putExtra(RentgenWidgetUpdater.EXTRA_SERVER_ID, item.id)
        }
        views.setOnClickFillInIntent(R.id.widget_server_row, fillIn)
        return views
    }

    override fun getLoadingView(): RemoteViews? = null
    override fun getViewTypeCount(): Int = 1
    override fun getItemId(position: Int): Long =
        items.getOrNull(position)?.id?.hashCode()?.toLong() ?: position.toLong()

    override fun hasStableIds(): Boolean = true
}

class RentgenWidgetActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        when (intent?.action) {
            RentgenWidgetUpdater.ACTION_TOGGLE -> handleToggle(context)
            RentgenWidgetUpdater.ACTION_SELECT_SERVER -> {
                val serverId = intent.getStringExtra(RentgenWidgetUpdater.EXTRA_SERVER_ID) ?: return
                handleSelectServer(context, serverId)
            }
        }
    }

    private fun handleToggle(context: Context) {
        if (RentgenVpnService.isRunning || RentgenVpnService.isStarting) {
            RentgenWidgetStore.setVpnState(context, "disconnecting")
            RentgenWidgetUpdater.updateAll(context)
            RentgenVpnService.stop(context)
            return
        }

        val snap = RentgenWidgetStore.load(context)
        val prepareIntent = VpnService.prepare(context)
        val cachedConfig = RentgenWidgetStore.readConfig(context, snap.selectedId)
        if (prepareIntent == null && !cachedConfig.isNullOrEmpty()) {
            try {
                RentgenWidgetStore.setVpnState(context, "connecting", snap.selectedName)
                RentgenWidgetUpdater.updateAll(context)
                RentgenVpnService.start(
                    context,
                    cachedConfig,
                    snap.selectedName.ifEmpty { "Rentgen" },
                )
                return
            } catch (_: Exception) {
                // Fall through to opening MainActivity if FGS launch is restricted.
            }
        }

        RentgenWidgetStore.setPendingAction(context, "connect")
        launchAppForAction(context, "connect")
    }

    private fun handleSelectServer(context: Context, serverId: String) {
        val picked = RentgenWidgetStore.selectServerFromWidget(context, serverId) ?: return
        RentgenWidgetUpdater.updateAll(context)

        if (RentgenVpnService.isRunning) {
            val cachedConfig = RentgenWidgetStore.readConfig(context, picked.id)
            if (!cachedConfig.isNullOrEmpty() && VpnService.prepare(context) == null) {
                try {
                    RentgenWidgetStore.setVpnState(context, "connecting", picked.name)
                    RentgenWidgetUpdater.updateAll(context)
                    RentgenVpnService.start(context, cachedConfig, picked.name)
                    return
                } catch (_: Exception) {
                    // Fall through to app launch.
                }
            }
            RentgenWidgetStore.setPendingAction(context, "connect")
            launchAppForAction(context, "connect")
        }
    }

    private fun launchAppForAction(context: Context, action: String) {
        val launch = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra(RentgenWidgetUpdater.EXTRA_WIDGET_ACTION, action)
        }
        context.startActivity(launch)
    }
}
