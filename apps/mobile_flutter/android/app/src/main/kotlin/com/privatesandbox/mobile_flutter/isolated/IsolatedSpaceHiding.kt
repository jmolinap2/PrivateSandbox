package com.privatesandbox.mobile_flutter.isolated

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log
import androidx.core.content.ContextCompat

private const val TAG = "PrivateSandboxIsolated"
private const val PREFS = "isolated_space_profile"
private const val PREF_ENABLED = "hidden_mode"
private const val PREF_HIDDEN = "hidden_packages"
private const val PREF_CLONES = "clone_packages"
private const val NOTIFICATION_CHANNEL = "isolated_space_visible"
private const val NOTIFICATION_ID = 4101

/**
 * Hidden mode, profile side. A work profile can't be made invisible, but its
 * apps can: a hidden app has no launcher icon, can't run and shows no
 * notifications, while keeping its data. With the mode on (the default) every
 * app in the profile stays hidden until it is opened from PrivateSandbox,
 * which sits behind the vault PIN.
 */
object IsolatedSpaceHiding {
    /** Pieces that other apps need in order to work at all. */
    private val neverHide = setOf(
        "com.android.settings",
        "com.google.android.gms",
        "com.google.android.gsf",
        "com.google.android.webview",
        "com.android.webview",
        "com.android.permissioncontroller",
        "com.google.android.permissioncontroller",
        "com.android.packageinstaller",
        "com.google.android.packageinstaller",
        "com.miui.packageinstaller",
        "com.miui.securitycenter",
    )

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun stored(context: Context, key: String): Set<String> =
        prefs(context).getStringSet(key, emptySet()).orEmpty()

    fun isEnabled(context: Context) = prefs(context).getBoolean(PREF_ENABLED, true)

    fun setEnabled(context: Context, enabled: Boolean) {
        prefs(context).edit().putBoolean(PREF_ENABLED, enabled).commit()
        if (enabled) hideAll(context) else show(context, stored(context, PREF_HIDDEN))
    }

    fun rememberClone(context: Context, pkg: String) {
        prefs(context).edit().putStringSet(PREF_CLONES, stored(context, PREF_CLONES) + pkg).commit()
    }

    fun forgetClone(context: Context, pkg: String) {
        prefs(context).edit().putStringSet(PREF_CLONES, stored(context, PREF_CLONES) - pkg).commit()
    }

    /** Hides every app that currently has a launcher icon in the profile. */
    fun hideAll(context: Context) {
        val launchable = context.packageManager
            .queryIntentActivities(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER), 0)
            .map { it.activityInfo.packageName }
            .toSet()
        hide(context, launchable + stored(context, PREF_CLONES))
    }

    fun hide(context: Context, packages: Collection<String>) {
        val dpm = IsolatedSpace.dpm(context)
        val admin = IsolatedSpace.admin(context)
        val hidden = packages
            .filter { it != context.packageName && it !in neverHide }
            .filter { dpm.setApplicationHidden(admin, it, true) }
        prefs(context).edit().putStringSet(PREF_HIDDEN, stored(context, PREF_HIDDEN) + hidden).commit()
    }

    fun show(context: Context, packages: Collection<String>) {
        val dpm = IsolatedSpace.dpm(context)
        val admin = IsolatedSpace.admin(context)
        packages.forEach { dpm.setApplicationHidden(admin, it, false) }
        prefs(context).edit().putStringSet(PREF_HIDDEN, stored(context, PREF_HIDDEN) - packages.toSet()).commit()
    }

    /**
     * Makes one clone usable, together with the system apps it may call on
     * (camera, files, browser). The other clones stay hidden.
     */
    fun reveal(context: Context, target: String) {
        val clones = stored(context, PREF_CLONES)
        val helpers = stored(context, PREF_HIDDEN).filter { it !in clones && isSystemApp(context, it) }
        show(context, helpers + target)
    }

    fun isSystemApp(context: Context, pkg: String): Boolean = try {
        // MATCH_UNINSTALLED_PACKAGES also matches hidden apps.
        val info = context.packageManager.getApplicationInfo(pkg, PackageManager.MATCH_UNINSTALLED_PACKAGES)
        (info.flags and ApplicationInfo.FLAG_SYSTEM) != 0
    } catch (_: PackageManager.NameNotFoundException) {
        false
    }
}

/**
 * Runs inside the profile only while a clone is visible, to hide everything
 * again as soon as the screen turns off. Android requires it to be a
 * foreground service to stay alive.
 */
class IsolatedSpaceAutoHideService : Service() {
    private var screenOff: BroadcastReceiver? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                IsolatedSpaceHiding.hideAll(context)
                stopSelf()
            }
        }
        ContextCompat.registerReceiver(
            this,
            receiver,
            IntentFilter(Intent.ACTION_SCREEN_OFF),
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
        screenOff = receiver
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(NOTIFICATION_CHANNEL, "Apps aisladas", NotificationManager.IMPORTANCE_LOW),
            )
            val notification = Notification.Builder(this, NOTIFICATION_CHANNEL)
                .setSmallIcon(android.R.drawable.ic_lock_lock)
                .setContentTitle("Apps aisladas visibles")
                .setContentText("Se ocultarán al apagar la pantalla.")
                .setOngoing(true)
                .build()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        screenOff?.let { unregisterReceiver(it) }
        screenOff = null
        super.onDestroy()
    }

    companion object {
        fun start(context: Context) {
            val intent = Intent(context, IsolatedSpaceAutoHideService::class.java)
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (e: Exception) {
                // Returning to PrivateSandbox still hides the apps.
                Log.e(TAG, "could not start auto-hide", e)
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, IsolatedSpaceAutoHideService::class.java))
        }
    }
}
