package dev.rentgen.rentgen

import android.app.Activity
import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

/**
 * Shared headless VPN actions invoked by home-screen widgets, the Android Quick
 * Settings tile (including Nothing OS Quick Settings widgets), and static app
 * shortcuts (Nothing OS action/shortcut widgets & launcher long-press menu).
 */
object RentgenQuickActions {
    const val ACTION_SHORTCUT_TOGGLE = "dev.rentgen.rentgen.shortcut.TOGGLE"
    const val ACTION_SHORTCUT_START = "dev.rentgen.rentgen.shortcut.START"
    const val ACTION_SHORTCUT_STOP = "dev.rentgen.rentgen.shortcut.STOP"

    fun buildLaunchIntent(context: Context, action: String): Intent {
        return Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra(RentgenWidgetUpdater.EXTRA_WIDGET_ACTION, action)
        }
    }

    fun toggle(
        context: Context,
        launchApp: (Intent) -> Unit = { context.startActivity(it) },
    ) {
        if (RentgenVpnService.isRunning || RentgenVpnService.isStarting) {
            disconnect(context)
        } else {
            connect(context, launchApp)
        }
    }

    fun connect(
        context: Context,
        launchApp: (Intent) -> Unit = { context.startActivity(it) },
    ) {
        if (RentgenVpnService.isRunning || RentgenVpnService.isStarting) {
            RentgenWidgetUpdater.updateAll(context)
            return
        }

        val appContext = context.applicationContext
        val snap = RentgenWidgetStore.load(appContext)
        val prepareIntent = VpnService.prepare(appContext)
        val cachedConfig = RentgenWidgetStore.readConfig(appContext, snap.selectedId)
        if (prepareIntent == null && !cachedConfig.isNullOrEmpty()) {
            try {
                RentgenWidgetStore.setVpnState(appContext, "connecting", snap.selectedName)
                RentgenWidgetUpdater.updateAll(appContext)
                RentgenVpnService.start(
                    appContext,
                    cachedConfig,
                    snap.selectedName.ifEmpty { "Rentgen" },
                )
                return
            } catch (_: Exception) {
                // Fall through to opening MainActivity if background FGS start is restricted.
            }
        }

        RentgenWidgetStore.setPendingAction(appContext, "connect")
        launchApp(buildLaunchIntent(appContext, "connect"))
    }

    fun disconnect(context: Context) {
        val appContext = context.applicationContext
        if (RentgenVpnService.isRunning || RentgenVpnService.isStarting) {
            RentgenWidgetStore.setVpnState(appContext, "disconnecting")
            RentgenWidgetUpdater.updateAll(appContext)
            RentgenVpnService.stop(appContext)
        } else {
            RentgenWidgetStore.setVpnState(appContext, "disconnected")
            RentgenWidgetUpdater.updateAll(appContext)
        }
    }
}

/**
 * Android Quick Settings tile (`TileService`) for Rentgen.
 *
 * Appears in the notification shade Quick Settings panel and in Nothing OS's
 * Quick Settings home-screen / lock-screen widget picker.
 */
class RentgenTileService : TileService() {

    companion object {
        fun requestSync(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return
            try {
                requestListeningState(
                    context.applicationContext,
                    ComponentName(context.applicationContext, RentgenTileService::class.java),
                )
            } catch (_: Exception) {
                // Tile may not be added by the user yet.
            }
        }
    }

    override fun onTileAdded() {
        super.onTileAdded()
        refreshTile()
    }

    override fun onStartListening() {
        super.onStartListening()
        refreshTile()
    }

    override fun onClick() {
        super.onClick()
        RentgenQuickActions.toggle(this) { launchIntent ->
            openAndCollapse(launchIntent)
        }
        refreshTile()
    }

    private fun refreshTile() {
        val tile = qsTile ?: return
        val snap = RentgenWidgetStore.load(applicationContext)

        tile.icon = Icon.createWithResource(applicationContext, R.drawable.ic_rentgen_status)
        tile.state = when {
            snap.isConnected || snap.isBusy -> Tile.STATE_ACTIVE
            else -> Tile.STATE_INACTIVE
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.label = getString(R.string.qs_tile_label)
            tile.subtitle = when {
                snap.isConnected -> snap.selectedName.ifEmpty { getString(R.string.widget_connected) }
                snap.isBusy -> getString(R.string.widget_connecting)
                snap.selectedName.isNotEmpty() -> snap.selectedName
                else -> getString(R.string.widget_state_off)
            }
        } else {
            tile.label = when {
                snap.isConnected && snap.selectedName.isNotEmpty() -> snap.selectedName
                snap.isBusy -> getString(R.string.widget_connecting)
                else -> getString(R.string.qs_tile_label)
            }
        }
        tile.updateTile()
    }

    private fun openAndCollapse(intent: Intent) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val pi = PendingIntent.getActivity(
                this,
                6201,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            startActivityAndCollapse(pi)
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(intent)
        }
    }
}

/**
 * Transparent headless activity invoked by static Android app shortcuts
 * (`res/xml/shortcuts.xml`), launcher shortcut widgets, and Nothing OS app
 * action widgets. Executes the VPN toggle/connect/disconnect action and closes
 * immediately without flashing the main UI.
 */
class RentgenShortcutActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        when (intent?.action) {
            RentgenQuickActions.ACTION_SHORTCUT_START -> RentgenQuickActions.connect(this)
            RentgenQuickActions.ACTION_SHORTCUT_STOP -> RentgenQuickActions.disconnect(this)
            else -> RentgenQuickActions.toggle(this)
        }
        finish()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            overrideActivityTransition(OVERRIDE_TRANSITION_OPEN, 0, 0)
            overrideActivityTransition(OVERRIDE_TRANSITION_CLOSE, 0, 0)
        } else {
            @Suppress("DEPRECATION")
            overridePendingTransition(0, 0)
        }
    }
}
