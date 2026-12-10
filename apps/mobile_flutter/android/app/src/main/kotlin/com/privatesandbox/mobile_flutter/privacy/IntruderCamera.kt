package com.privatesandbox.mobile_flutter.privacy

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.ImageFormat
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.media.ImageReader
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.Log

private const val TAG = "PrivateSandboxCamera"

/** The first frames come out dark while auto-exposure settles. */
private const val WARM_UP_FRAMES = 8
private const val TIMEOUT_MS = 6000L

/**
 * Takes one JPEG with the front camera without showing a preview. Android
 * still lights its camera indicator.
 */
class IntruderCamera(private val context: Context) {

    /** Calls [onDone] exactly once, on the main thread; null on any failure. */
    @SuppressLint("MissingPermission")
    fun capture(onDone: (ByteArray?) -> Unit) {
        if (context.checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            onDone(null)
            return
        }
        val thread = HandlerThread("intruder-camera").apply { start() }
        val handler = Handler(thread.looper)
        var device: CameraDevice? = null
        var reader: ImageReader? = null
        var finished = false

        // Everything after this point runs on the camera thread.
        fun finish(photo: ByteArray?) {
            if (finished) return
            finished = true
            handler.removeCallbacksAndMessages(null)
            device?.close()
            reader?.close()
            thread.quitSafely()
            Handler(Looper.getMainLooper()).post { onDone(photo) }
        }

        fun open() {
            val manager = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
            val id = manager.cameraIdList.firstOrNull {
                manager.getCameraCharacteristics(it).get(CameraCharacteristics.LENS_FACING) ==
                    CameraCharacteristics.LENS_FACING_FRONT
            } ?: return finish(null)
            val traits = manager.getCameraCharacteristics(id)
            val sizes = traits.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
                ?.getOutputSizes(ImageFormat.JPEG)
                ?: return finish(null)
            // Big enough to recognise a face, small enough to be quick.
            val size = sizes.filter { it.width <= 1280 }.maxByOrNull { it.width * it.height }
                ?: sizes.minByOrNull { it.width * it.height }
                ?: return finish(null)
            val orientation = traits.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 270

            val images = ImageReader.newInstance(size.width, size.height, ImageFormat.JPEG, 3)
            reader = images
            var frames = 0
            images.setOnImageAvailableListener({ source ->
                val image = source.acquireLatestImage()
                if (image != null) {
                    var photo: ByteArray? = null
                    frames += 1
                    if (frames == WARM_UP_FRAMES) {
                        val buffer = image.planes[0].buffer
                        photo = ByteArray(buffer.remaining()).also { buffer.get(it) }
                    }
                    image.close()
                    if (photo != null) finish(photo)
                }
            }, handler)

            manager.openCamera(
                id,
                object : CameraDevice.StateCallback() {
                    override fun onOpened(camera: CameraDevice) {
                        device = camera
                        try {
                            val request = camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
                                addTarget(images.surface)
                                set(CaptureRequest.JPEG_ORIENTATION, orientation)
                            }.build()
                            @Suppress("DEPRECATION")
                            camera.createCaptureSession(
                                listOf(images.surface),
                                object : CameraCaptureSession.StateCallback() {
                                    override fun onConfigured(session: CameraCaptureSession) {
                                        try {
                                            session.setRepeatingRequest(request, null, handler)
                                        } catch (e: Exception) {
                                            Log.e(TAG, "capture failed", e)
                                            finish(null)
                                        }
                                    }

                                    override fun onConfigureFailed(session: CameraCaptureSession) {
                                        finish(null)
                                    }
                                },
                                handler,
                            )
                        } catch (e: Exception) {
                            Log.e(TAG, "session setup failed", e)
                            finish(null)
                        }
                    }

                    override fun onDisconnected(camera: CameraDevice) {
                        camera.close()
                        finish(null)
                    }

                    override fun onError(camera: CameraDevice, error: Int) {
                        camera.close()
                        finish(null)
                    }
                },
                handler,
            )
        }

        handler.postDelayed({ finish(null) }, TIMEOUT_MS)
        handler.post {
            try {
                open()
            } catch (e: Exception) {
                Log.e(TAG, "could not open the camera", e)
                finish(null)
            }
        }
    }
}
