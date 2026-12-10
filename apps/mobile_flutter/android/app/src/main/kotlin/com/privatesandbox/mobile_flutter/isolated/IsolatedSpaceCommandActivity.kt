package com.privatesandbox.mobile_flutter.isolated

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.IntentSender
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.UserManager
import android.util.Log
import android.view.Gravity
import android.widget.FrameLayout
import android.widget.ProgressBar
import androidx.core.content.ContextCompat
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.InputStream

private const val TAG = "PrivateSandboxIsolated"
private const val ACTION_INSTALL_STATUS = "com.privatesandbox.isolated.INSTALL_STATUS"

/**
 * Command endpoint inside the work profile (reached through the disabled-
 * by-default `IsolatedSpaceCommandAlias`). Does one command, reports the
 * result and finishes. Only PrivateSandbox itself may drive it: the alias
 * has to be exported for cross-profile forwarding, so anything else in the
 * profile could otherwise ask it to install or hide apps.
 *
 * Installing and uninstalling go through [PackageInstaller]. A profile owner
 * that isn't "affiliated" with an organisation can't do either silently, so
 * Android asks the user to confirm; the activity stays up (with a spinner)
 * until the installer reports back.
 */
class IsolatedSpaceCommandActivity : Activity() {
    private var receiver: BroadcastReceiver? = null
    private var completed = false

    /** Set while something is temporarily visible for the sake of a command. */
    private var rehideOnFinish = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val request = intent
        if (request == null || callingPackage != packageName || !IsolatedSpace.isProfileOwnerHere(this)) {
            Log.w(TAG, "command rejected: caller=$callingPackage")
            complete(false, "El espacio aislado rechazó la orden")
            return
        }
        try {
            // Also covers launcher entries added by an app update.
            IsolatedSpace.disableLaunchers(this)
            execute(request)
        } catch (e: Exception) {
            Log.e(TAG, "command ${request.action} failed", e)
            complete(false, e.message)
        }
    }

    override fun onDestroy() {
        receiver?.let { unregisterReceiver(it) }
        receiver = null
        super.onDestroy()
    }

    private fun execute(request: Intent) {
        val dpm = IsolatedSpace.dpm(this)
        val admin = IsolatedSpace.admin(this)
        val packages = request.getStringArrayListExtra(IsolatedSpace.EXTRA_PACKAGES)
            .orEmpty()
            .filter { it.isNotBlank() && it != packageName }

        when (request.action) {
            IsolatedSpace.ACTION_CLONE -> {
                val target = packages.firstOrNull() ?: return complete(false)
                if (request.getBooleanExtra(IsolatedSpace.EXTRA_IS_SYSTEM, false)) {
                    // Preinstalled apps are already on the device; they just
                    // need to be switched on for this profile.
                    dpm.enableSystemApp(admin, target)
                    installed(target)
                } else {
                    // Other apps are installed from the very APK files the
                    // personal copy uses (readable by every app on the device).
                    val paths = request.getStringArrayListExtra(IsolatedSpace.EXTRA_APK_PATHS).orEmpty()
                    install(paths.map { path -> { File(path).inputStream() } }, target)
                }
            }

            IsolatedSpace.ACTION_INSTALL_APK -> {
                val clip = request.clipData ?: return complete(false)
                val uris: List<Uri> = (0 until clip.itemCount)
                    .mapNotNull { clip.getItemAt(it).uri }
                    .filter { it.scheme == "content" }
                install(
                    uris.map { uri ->
                        {
                            contentResolver.openInputStream(uri)
                                ?: throw IOException("No se pudo leer el archivo APK")
                        }
                    },
                    // Only the installer knows the package name of a file.
                    null,
                )
            }

            IsolatedSpace.ACTION_FREEZE -> {
                if (packages.isEmpty()) return complete(false)
                if (request.getBooleanExtra(IsolatedSpace.EXTRA_FROZEN, true)) {
                    IsolatedSpaceHiding.hide(this, packages)
                } else {
                    IsolatedSpaceHiding.show(this, packages)
                }
                complete(true)
            }

            IsolatedSpace.ACTION_OPEN -> {
                val target = packages.firstOrNull() ?: return complete(false)
                val hiddenMode = IsolatedSpaceHiding.isEnabled(this)
                if (hiddenMode) {
                    IsolatedSpaceHiding.reveal(this, target)
                } else {
                    IsolatedSpaceHiding.show(this, listOf(target))
                }
                val launch = packageManager.getLaunchIntentForPackage(target)
                if (launch == null) {
                    rehideOnFinish = true
                    return complete(false, "La app no se puede abrir. Quizá ya no está instalada.")
                }
                if (hiddenMode) IsolatedSpaceAutoHideService.start(this)
                startActivity(launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                complete(true)
            }

            IsolatedSpace.ACTION_HIDE_ALL -> {
                IsolatedSpaceHiding.hideAll(this)
                IsolatedSpaceAutoHideService.stop(this)
                complete(true)
            }

            IsolatedSpace.ACTION_SET_HIDDEN_MODE -> {
                val hidden = request.getBooleanExtra(IsolatedSpace.EXTRA_HIDDEN, true)
                IsolatedSpaceHiding.setEnabled(this, hidden)
                IsolatedSpaceAutoHideService.stop(this)
                complete(true)
            }

            IsolatedSpace.ACTION_REMOVE -> {
                val target = packages.firstOrNull() ?: return complete(false)
                remove(target)
            }

            else -> complete(false)
        }
    }

    /** Uninstalls the clone from the profile; the personal app is untouched. */
    private fun remove(target: String) {
        // A hidden app can't be uninstalled; unhide it first.
        IsolatedSpaceHiding.show(this, listOf(target))
        rehideOnFinish = true
        val isInstalled = try {
            packageManager.getApplicationInfo(target, 0)
            true
        } catch (_: PackageManager.NameNotFoundException) {
            false
        }
        if (!isInstalled) return removed(target)
        if (IsolatedSpaceHiding.isSystemApp(this, target)) {
            // Preinstalled apps can't be uninstalled, only switched off.
            rehideOnFinish = false
            IsolatedSpaceHiding.hide(this, listOf(target))
            return removed(target)
        }
        showProgress()
        listenForInstallerStatus { removed(target) }
        packageManager.packageInstaller.uninstall(target, statusSender(target.hashCode()))
    }

    private fun removed(target: String) {
        IsolatedSpaceHiding.forgetClone(this, target)
        complete(true)
    }

    private fun install(parts: List<() -> InputStream>, expectedPackage: String?) {
        if (parts.isEmpty()) return complete(false, "No se encontró ningún archivo APK")
        // Work profiles may block sideloading by default; the system still
        // asks the user to allow it before anything is installed.
        IsolatedSpace.dpm(this).clearUserRestriction(
            IsolatedSpace.admin(this),
            UserManager.DISALLOW_INSTALL_UNKNOWN_SOURCES,
        )
        showProgress()
        listenForInstallerStatus { reported ->
            val pkg = reported ?: expectedPackage
            if (pkg != null) installed(pkg) else complete(true)
        }
        // APKs can be hundreds of MB: copy off the main thread.
        Thread {
            try {
                commitSession(parts)
            } catch (e: Exception) {
                Log.e(TAG, "install failed", e)
                runOnUiThread { complete(false, e.message) }
            }
        }.start()
    }

    private fun commitSession(parts: List<() -> InputStream>) {
        val installer = packageManager.packageInstaller
        val sessionId = installer.createSession(
            PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL),
        )
        try {
            installer.openSession(sessionId).use { session ->
                parts.forEachIndexed { index, open ->
                    open().use { input ->
                        session.openWrite("part$index.apk", 0, -1).use { output ->
                            input.copyTo(output)
                            session.fsync(output)
                        }
                    }
                }
                session.commit(statusSender(sessionId))
            }
        } catch (e: Exception) {
            try {
                installer.abandonSession(sessionId)
            } catch (_: Exception) {
                // Already gone; the original failure is what matters.
            }
            throw e
        }
    }

    /** Reports back to a new clone's owner, then hides it if hidden mode is on. */
    private fun installed(pkg: String) {
        IsolatedSpaceHiding.show(this, listOf(pkg))
        IsolatedSpaceHiding.rememberClone(this, pkg)
        // The personal side can't look into this profile for hidden apps, so
        // hand it the name and icon now.
        val info = packageManager.getApplicationInfo(pkg, 0)
        val details = Intent()
            .putExtra(IsolatedSpace.EXTRA_PACKAGE, pkg)
            .putExtra(IsolatedSpace.EXTRA_LABEL, packageManager.getApplicationLabel(info).toString())
            .putExtra(IsolatedSpace.EXTRA_ICON, pngOf(packageManager.getApplicationIcon(info)))
        if (IsolatedSpaceHiding.isEnabled(this)) IsolatedSpaceHiding.hideAll(this)
        complete(true, details = details)
    }

    private fun pngOf(drawable: Drawable, size: Int = 96): ByteArray {
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        drawable.setBounds(0, 0, size, size)
        drawable.draw(Canvas(bitmap))
        val stream = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.PNG, 100, stream)
        return stream.toByteArray()
    }

    private fun statusSender(requestCode: Int): IntentSender {
        // The installer fills in extras, so this has to be mutable.
        val mutable = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
        return PendingIntent.getBroadcast(
            this,
            requestCode,
            Intent(ACTION_INSTALL_STATUS).setPackage(packageName),
            PendingIntent.FLAG_UPDATE_CURRENT or mutable,
        ).intentSender
    }

    private fun listenForInstallerStatus(onSuccess: (String?) -> Unit) {
        val statusReceiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                when (intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
                    PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                        @Suppress("DEPRECATION")
                        val confirm = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
                        if (confirm != null) startActivity(confirm) else complete(false)
                    }
                    PackageInstaller.STATUS_SUCCESS ->
                        onSuccess(intent.getStringExtra(PackageInstaller.EXTRA_PACKAGE_NAME))
                    // The user pressed "cancel": not an error worth showing.
                    PackageInstaller.STATUS_FAILURE_ABORTED -> complete(false)
                    else -> complete(
                        false,
                        intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
                            ?: "Android rechazó la operación",
                    )
                }
            }
        }
        receiver = statusReceiver
        ContextCompat.registerReceiver(
            this,
            statusReceiver,
            IntentFilter(ACTION_INSTALL_STATUS),
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
    }

    /** Visible while installing, so the screen never looks frozen. */
    private fun showProgress() {
        val root = FrameLayout(this)
        root.setBackgroundColor(0x99000000.toInt())
        root.addView(
            ProgressBar(this),
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.WRAP_CONTENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.CENTER,
            ),
        )
        setContentView(root)
    }

    private fun complete(ok: Boolean, error: String? = null, details: Intent? = null) {
        if (completed) return
        completed = true
        if (rehideOnFinish && IsolatedSpaceHiding.isEnabled(this)) IsolatedSpaceHiding.hideAll(this)
        setResult(
            if (ok) RESULT_OK else RESULT_CANCELED,
            error?.let { Intent().putExtra(IsolatedSpace.EXTRA_ERROR, it) } ?: details,
        )
        finish()
    }
}
