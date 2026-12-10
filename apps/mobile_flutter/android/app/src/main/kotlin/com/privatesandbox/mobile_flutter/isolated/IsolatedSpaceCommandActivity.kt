package com.privatesandbox.mobile_flutter.isolated

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.UserManager
import android.util.Log
import android.view.Gravity
import android.widget.FrameLayout
import android.widget.ProgressBar
import androidx.core.content.ContextCompat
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
 * Installing goes through [PackageInstaller]. A profile owner that isn't
 * "affiliated" with an organisation can't install silently, so Android asks
 * the user to confirm; the activity stays up (with a spinner) until the
 * installer reports back.
 */
class IsolatedSpaceCommandActivity : Activity() {
    private var receiver: BroadcastReceiver? = null
    private var completed = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val request = intent
        if (request == null || callingPackage != packageName || !IsolatedSpace.isProfileOwnerHere(this)) {
            Log.w(TAG, "command rejected: caller=$callingPackage")
            complete(false, "El espacio aislado rechazó la orden")
            return
        }
        try {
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
                    dpm.setApplicationHidden(admin, target, false)
                    complete(true)
                } else {
                    // Other apps are installed from the very APK files the
                    // personal copy uses (readable by every app on the device).
                    val paths = request.getStringArrayListExtra(IsolatedSpace.EXTRA_APK_PATHS).orEmpty()
                    install(paths.map { path -> { File(path).inputStream() } })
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
                )
            }

            IsolatedSpace.ACTION_FREEZE -> {
                if (packages.isEmpty()) return complete(false)
                val frozen = request.getBooleanExtra(IsolatedSpace.EXTRA_FROZEN, true)
                packages.forEach { dpm.setApplicationHidden(admin, it, frozen) }
                complete(true)
            }

            IsolatedSpace.ACTION_REMOVE -> {
                val target = packages.firstOrNull() ?: return complete(false)
                // A frozen (hidden) app can't be uninstalled; unhide first.
                dpm.setApplicationHidden(admin, target, false)
                // System confirmation inside the profile; removes only the
                // clone, never the personal copy.
                startActivity(
                    Intent(Intent.ACTION_DELETE, Uri.parse("package:$target"))
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                )
                complete(true)
            }

            else -> complete(false)
        }
    }

    private fun install(parts: List<() -> InputStream>) {
        if (parts.isEmpty()) return complete(false, "No se encontró ningún archivo APK")
        // Work profiles may block sideloading by default; the system still
        // asks the user to allow it before anything is installed.
        IsolatedSpace.dpm(this).clearUserRestriction(
            IsolatedSpace.admin(this),
            UserManager.DISALLOW_INSTALL_UNKNOWN_SOURCES,
        )
        showProgress()
        listenForInstallStatus()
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
                // The installer fills in extras, so this has to be mutable.
                val mutable =
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
                val status = PendingIntent.getBroadcast(
                    this,
                    sessionId,
                    Intent(ACTION_INSTALL_STATUS).setPackage(packageName),
                    PendingIntent.FLAG_UPDATE_CURRENT or mutable,
                )
                session.commit(status.intentSender)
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

    private fun listenForInstallStatus() {
        val statusReceiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                when (intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
                    PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                        @Suppress("DEPRECATION")
                        val confirm = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
                        if (confirm != null) startActivity(confirm) else complete(false)
                    }
                    PackageInstaller.STATUS_SUCCESS -> complete(true)
                    // The user pressed "cancel": not an error worth showing.
                    PackageInstaller.STATUS_FAILURE_ABORTED -> complete(false)
                    else -> complete(
                        false,
                        intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
                            ?: "Android rechazó la instalación",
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

    private fun complete(ok: Boolean, error: String? = null) {
        if (completed) return
        completed = true
        setResult(
            if (ok) RESULT_OK else RESULT_CANCELED,
            error?.let { Intent().putExtra(IsolatedSpace.EXTRA_ERROR, it) },
        )
        finish()
    }
}
