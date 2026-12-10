package com.privatesandbox.mobile_flutter.isolated

import android.app.Activity
import android.app.admin.DevicePolicyManager
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.LauncherActivityInfo
import android.content.pm.LauncherApps
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import android.net.Uri
import android.os.Build
import android.os.Process
import android.os.UserHandle
import android.util.Log
import androidx.activity.result.ActivityResult
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import androidx.fragment.app.FragmentActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File

private const val CHANNEL = "privatesandbox.app/isolated_space"
private const val TAG = "PrivateSandboxIsolated"
private const val PREFS = "isolated_space"
private const val PREF_CLONES = "clones"
private const val PREF_HIDDEN_MODE = "hidden_mode"
/** A clone was opened and hasn't been hidden again yet. */
private const val PREF_REVEALED = "revealed"
private const val PREF_SYNCED_UPDATE = "synced_update"

/**
 * Personal-side half of "Apps aisladas" (see [IsolatedSpace]). Must be
 * constructed in the activity's onCreate, before it is STARTED, because it
 * registers activity-result launchers.
 */
class IsolatedSpaceBridge(private val activity: FragmentActivity) {
    /** A command or picker is on screen; only one at a time. */
    private var inFlight = false
    private var pendingResult: MethodChannel.Result? = null
    private var pendingOnOk: ((Intent?) -> Unit)? = null

    private val launcher: ActivityResultLauncher<Intent> =
        activity.registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { r: ActivityResult ->
            val result = pendingResult
            val onOk = pendingOnOk
            clearPending()
            val error = r.data?.getStringExtra(IsolatedSpace.EXTRA_ERROR)
            if (r.resultCode == Activity.RESULT_OK) {
                onOk?.invoke(r.data)
                result?.success(true)
            } else if (error != null) {
                result?.error("isolated_space_error", error, null)
            } else {
                // Cancelled by the user.
                result?.success(false)
            }
        }

    private val apkPicker: ActivityResultLauncher<Array<String>> =
        activity.registerForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris: List<Uri> ->
            val result = pendingResult
            clearPending()
            if (result != null) {
                if (uris.isEmpty()) result.success(false) else installApks(uris, result)
            }
        }

    private val launcherApps get() = activity.getSystemService(Context.LAUNCHER_APPS_SERVICE) as LauncherApps
    private val prefs get() = activity.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            try {
                handle(call, result)
            } catch (e: Exception) {
                Log.e(TAG, "${call.method} failed", e)
                result.error("isolated_space_error", e.message, null)
            }
        }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "status" -> result.success(status())
            "createSpace" -> createSpace(result)
            "listPersonalApps" -> background(result) { listPersonalApps() }
            "listClones" -> background(result) { listClones() }
            "cloneApp" -> cloneApp(call.requirePackage(), result)
            "importApk" -> pickApk(result)
            "removeClone" -> {
                val pkg = call.requirePackage()
                sendCommand(IsolatedSpace.ACTION_REMOVE, listOf(pkg), result) { forget(pkg) }
            }
            "setFrozen" -> {
                val packages = call.argument<List<String>>("packages").orEmpty()
                val frozen = call.argument<Boolean>("frozen") ?: true
                if (!readyForCommand(result)) return
                launch(
                    command(IsolatedSpace.ACTION_FREEZE, packages).putExtra(IsolatedSpace.EXTRA_FROZEN, frozen),
                    result,
                )
            }
            "launchClone" -> sendCommand(IsolatedSpace.ACTION_OPEN, listOf(call.requirePackage()), result) {
                if (hiddenMode()) prefs.edit().putBoolean(PREF_REVEALED, true).apply()
            }
            "setHiddenMode" -> setHiddenMode(call.argument<Boolean>("hidden") ?: true, result)
            else -> result.notImplemented()
        }
    }

    /**
     * Hides a clone opened earlier. Called when the user comes back to
     * PrivateSandbox from somewhere else.
     */
    fun hideAfterReturning() {
        if (inFlight || !prefs.getBoolean(PREF_REVEALED, false) || spaceUser() == null) return
        launch(command(IsolatedSpace.ACTION_HIDE_ALL, emptyList()), null) {
            prefs.edit().putBoolean(PREF_REVEALED, false).apply()
        }
    }

    /**
     * Once after each app update, sends the profile copy a command so it can
     * tidy up (e.g. disable launcher entries the new version added). HyperOS
     * doesn't reliably deliver the update broadcast inside the profile.
     * Returns whether a command was sent.
     */
    fun syncAfterUpdate(): Boolean {
        if (inFlight || spaceUser() == null) return false
        val updatedAt = activity.packageManager.getPackageInfo(activity.packageName, 0).lastUpdateTime
        if (prefs.getLong(PREF_SYNCED_UPDATE, 0L) == updatedAt) return false
        prefs.edit().putLong(PREF_SYNCED_UPDATE, updatedAt).apply()
        // Freezing nothing is a harmless no-op when hidden mode is off.
        val action = if (hiddenMode()) IsolatedSpace.ACTION_HIDE_ALL else IsolatedSpace.ACTION_FREEZE
        launch(command(action, emptyList()), null) {
            prefs.edit().putBoolean(PREF_REVEALED, false).apply()
        }
        return true
    }

    private fun hiddenMode() = prefs.getBoolean(PREF_HIDDEN_MODE, true)

    private fun setHiddenMode(hidden: Boolean, result: MethodChannel.Result) {
        if (!readyForCommand(result)) return
        launch(
            command(IsolatedSpace.ACTION_SET_HIDDEN_MODE, emptyList()).putExtra(IsolatedSpace.EXTRA_HIDDEN, hidden),
            result,
        ) {
            prefs.edit().putBoolean(PREF_HIDDEN_MODE, hidden).putBoolean(PREF_REVEALED, false).apply()
        }
    }

    private fun MethodCall.requirePackage(): String =
        argument<String>("package")?.takeIf { it.isNotBlank() }
            ?: throw IllegalArgumentException("package is required")

    /** Our own work profile: the other profile this same app is installed in. */
    private fun spaceUser(): UserHandle? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return null
        val crossProfile = activity.getSystemService(android.content.pm.CrossProfileApps::class.java)
        return crossProfile?.targetUserProfiles?.firstOrNull()
    }

    private fun status(): Map<String, Any> {
        val pm = activity.packageManager
        val dpm = IsolatedSpace.dpm(activity)
        val supported = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
            pm.hasSystemFeature(PackageManager.FEATURE_MANAGED_USERS)
        val hasSpace = spaceUser() != null
        return mapOf(
            "supported" to supported,
            "hasSpace" to hasSpace,
            "hiddenMode" to hiddenMode(),
            "canCreate" to (supported && !hasSpace &&
                dpm.isProvisioningAllowed(DevicePolicyManager.ACTION_PROVISION_MANAGED_PROFILE)),
        )
    }

    private fun createSpace(result: MethodChannel.Result) {
        if (inFlight) {
            result.error("busy", "Hay otra operación en curso", null)
            return
        }
        val intent = Intent(DevicePolicyManager.ACTION_PROVISION_MANAGED_PROFILE).putExtra(
            DevicePolicyManager.EXTRA_PROVISIONING_DEVICE_ADMIN_COMPONENT_NAME,
            IsolatedSpace.admin(activity),
        )
        // A new space starts empty.
        launch(intent, result) { prefs.edit().clear().apply() }
    }

    private fun cloneApp(pkg: String, result: MethodChannel.Result) {
        if (!readyForCommand(result)) return
        val info = activity.packageManager.getApplicationInfo(pkg, 0)
        // A split app (most Play Store installs) is several APK files.
        val apks = listOf(info.sourceDir) + info.splitSourceDirs?.toList().orEmpty()
        val intent = command(IsolatedSpace.ACTION_CLONE, listOf(pkg))
            .putExtra(IsolatedSpace.EXTRA_IS_SYSTEM, (info.flags and ApplicationInfo.FLAG_SYSTEM) != 0)
            .putStringArrayListExtra(IsolatedSpace.EXTRA_APK_PATHS, ArrayList(apks))
        launch(intent, result) { remember(it) }
    }

    private fun pickApk(result: MethodChannel.Result) {
        if (!readyForCommand(result)) return
        inFlight = true
        pendingResult = result
        try {
            // Some file managers label APKs as a generic binary.
            apkPicker.launch(arrayOf("application/vnd.android.package-archive", "application/octet-stream"))
        } catch (e: ActivityNotFoundException) {
            clearPending()
            result.error("unavailable", "No hay un explorador de archivos disponible", null)
        }
    }

    private fun installApks(uris: List<Uri>, result: MethodChannel.Result) {
        val clip = ClipData.newRawUri("apk", uris.first())
        uris.drop(1).forEach { clip.addItem(ClipData.Item(it)) }
        val intent = command(IsolatedSpace.ACTION_INSTALL_APK, emptyList())
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        intent.clipData = clip
        launch(intent, result) { remember(it) }
    }

    /** Reports why a command can't be sent right now, if it can't. */
    private fun readyForCommand(result: MethodChannel.Result): Boolean {
        if (spaceUser() == null) {
            result.error("no_space", "El espacio aislado no existe", null)
            return false
        }
        if (inFlight) {
            result.error("busy", "Hay otra operación en curso", null)
            return false
        }
        return true
    }

    private fun command(action: String, packages: List<String>): Intent =
        Intent(action)
            .addCategory(Intent.CATEGORY_DEFAULT)
            .putStringArrayListExtra(IsolatedSpace.EXTRA_PACKAGES, ArrayList(packages))

    private fun sendCommand(
        action: String,
        packages: List<String>,
        result: MethodChannel.Result,
        onOk: ((Intent?) -> Unit)? = null,
    ) {
        if (!readyForCommand(result)) return
        launch(command(action, packages), result, onOk)
    }

    private fun launch(intent: Intent, result: MethodChannel.Result?, onOk: ((Intent?) -> Unit)? = null) {
        inFlight = true
        pendingResult = result
        pendingOnOk = onOk
        try {
            launcher.launch(intent)
        } catch (e: ActivityNotFoundException) {
            clearPending()
            result?.error("unavailable", "El espacio aislado no responde a esta operación", null)
        }
    }

    private fun clearPending() {
        inFlight = false
        pendingResult = null
        pendingOnOk = null
    }

    // The clones are tracked here because hidden apps can't be queried from
    // the personal profile: name and icon arrive when each one is installed.

    private fun clonePackages(): Set<String> = prefs.getStringSet(PREF_CLONES, emptySet()).orEmpty()

    private fun iconFile(pkg: String) = File(File(activity.filesDir, "isolated_icons"), "$pkg.png")

    private fun remember(details: Intent?) {
        val pkg = details?.getStringExtra(IsolatedSpace.EXTRA_PACKAGE) ?: return
        details.getByteArrayExtra(IsolatedSpace.EXTRA_ICON)?.let { bytes ->
            iconFile(pkg).apply { parentFile?.mkdirs() }.writeBytes(bytes)
        }
        prefs.edit()
            .putStringSet(PREF_CLONES, clonePackages() + pkg)
            .putString("label:$pkg", details.getStringExtra(IsolatedSpace.EXTRA_LABEL) ?: pkg)
            .apply()
    }

    private fun forget(pkg: String) {
        iconFile(pkg).delete()
        prefs.edit()
            .putStringSet(PREF_CLONES, clonePackages() - pkg)
            .remove("label:$pkg")
            .apply()
    }

    private fun listClones(): List<Map<String, Any?>> {
        val user = spaceUser() ?: return emptyList()
        return clonePackages()
            .map { pkg ->
                mapOf(
                    "package" to pkg,
                    "label" to (prefs.getString("label:$pkg", null) ?: pkg),
                    "icon" to iconFile(pkg).takeIf { it.exists() }?.readBytes(),
                    // Hidden apps disappear from LauncherApps.
                    "frozen" to launcherApps.getActivityList(pkg, user).isEmpty(),
                )
            }
            .sortedBy { (it["label"] as String).lowercase() }
    }

    private fun listPersonalApps(): List<Map<String, Any?>> {
        val seen = mutableSetOf<String>()
        val out = mutableListOf<Map<String, Any?>>()
        for (info: LauncherActivityInfo in launcherApps.getActivityList(null, Process.myUserHandle())) {
            val pkg = info.componentName.packageName
            if (pkg == activity.packageName || !seen.add(pkg)) continue
            out += mapOf(
                "package" to pkg,
                "label" to info.label.toString(),
                "icon" to pngOf(info.getIcon(0)),
                "frozen" to false,
            )
        }
        return out.sortedBy { (it["label"] as String).lowercase() }
    }

    private fun pngOf(drawable: Drawable, size: Int = 96): ByteArray {
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        drawable.setBounds(0, 0, size, size)
        drawable.draw(canvas)
        val stream = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.PNG, 100, stream)
        return stream.toByteArray()
    }

    private fun <T> background(result: MethodChannel.Result, block: () -> T) {
        Thread {
            try {
                val value = block()
                activity.runOnUiThread { result.success(value) }
            } catch (e: Exception) {
                Log.e(TAG, "background isolated-space call failed", e)
                activity.runOnUiThread { result.error("isolated_space_error", e.message, null) }
            }
        }.start()
    }
}
