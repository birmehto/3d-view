package com.example.scanner

import android.app.Activity
import android.util.Log
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import com.google.ar.core.Config
import com.google.ar.core.Session
import com.google.ar.core.exceptions.CameraNotAvailableException

/**
 * Owns the single ARCore [Session] and coordinates it with the preview surface
 * and the Activity lifecycle.
 *
 * Threading contract:
 *  - initialize/resume/pause/dispose are called on the main thread.
 *  - the GL thread only calls [isSessionResumed], [session] and
 *    [captureManager]; the Session itself is not mutated there.
 */
class ArSessionManager(
    private val activity: Activity,
    private val emit: (Map<String, Any?>) -> Unit,
) {
    companion object {
        private const val TAG = "ArSessionManager"
    }

    @Volatile
    var session: Session? = null
        private set

    var depthSupported: Boolean = false
        private set

    private var depthEnabled: Boolean = true

    val captureManager = FrameCaptureManager(activity.applicationContext, emit)

    private var surfaceView: ArCoreSurfaceView? = null
    private var activityResumed = false

    @Volatile
    private var sessionResumed = false

    private var lastErrorEmitMs = 0L

    fun isSessionResumed(): Boolean = sessionResumed

    @Synchronized
    fun initialize(enableDepth: Boolean = true): Map<String, Any?> {
        session?.let { existing ->
            if (depthEnabled != enableDepth) {
                val updatedConfig = Config(existing).apply {
                    focusMode = Config.FocusMode.AUTO
                    planeFindingMode = Config.PlaneFindingMode.DISABLED
                    depthMode = if (enableDepth && depthSupported) {
                        Config.DepthMode.AUTOMATIC
                    } else {
                        Config.DepthMode.DISABLED
                    }
                }
                existing.configure(updatedConfig)
                depthEnabled = enableDepth
            }
            return statusMap()
        }

        if (!CapabilityChecker.hasCameraPermission(activity)) {
            throw SecurityException("Camera permission has not been granted.")
        }

        val newSession = Session(activity)
        depthSupported = newSession.isDepthModeSupported(Config.DepthMode.AUTOMATIC)
        depthEnabled = enableDepth

        val config = Config(newSession).apply {
            focusMode = Config.FocusMode.AUTO
            // Object scanning does not use plane detection; disabling it saves CPU.
            planeFindingMode = Config.PlaneFindingMode.DISABLED
            depthMode = if (enableDepth && depthSupported) {
                Config.DepthMode.AUTOMATIC
            } else {
                Config.DepthMode.DISABLED
            }
        }
        newSession.configure(config)
        session = newSession

        surfaceView?.bind(newSession)
        maybeResume()

        emit(
            mapOf(
                "type" to "session",
                "state" to "initialized",
                "depthSupported" to depthSupported,
                "depthMode" to config.depthMode.name,
            ),
        )
        return statusMap()
    }

    fun attachView(view: ArCoreSurfaceView) {
        surfaceView = view
        session?.let(view::bind)
        maybeResume()
    }

    fun detachView(view: ArCoreSurfaceView) {
        if (surfaceView !== view) return
        surfaceView = null
        view.onPause()
        if (sessionResumed) {
            try {
                session?.pause()
            } catch (e: Exception) {
                Log.w(TAG, "Session pause failed during view detach", e)
            }
            sessionResumed = false
        }
        emit(mapOf("type" to "session", "state" to "previewDetached"))
    }

    fun onResume() {
        activityResumed = true
        maybeResume()
    }

    fun onPause() {
        activityResumed = false
        surfaceView?.onPause()
        if (sessionResumed) {
            try {
                session?.pause()
            } catch (e: Exception) {
                Log.w(TAG, "Session pause failed", e)
            }
            sessionResumed = false
        }
        captureManager.onSessionPaused()
        emit(mapOf("type" to "session", "state" to "paused"))
    }

    fun disposeSession() {
        captureManager.stopAsync()

        val view = surfaceView
        surfaceView = null
        view?.bind(null)
        view?.onPause()

        if (sessionResumed) {
            try {
                session?.pause()
            } catch (e: Exception) {
                Log.w(TAG, "Session pause failed during dispose", e)
            }
            sessionResumed = false
        }
        try {
            session?.close()
        } catch (e: Exception) {
            Log.w(TAG, "Session close failed", e)
        }
        session = null
        depthSupported = false
        emit(mapOf("type" to "session", "state" to "disposed"))
    }

    fun onCameraLost(e: Exception) {
        val now = System.currentTimeMillis()
        if (now - lastErrorEmitMs < 2_000L) return
        lastErrorEmitMs = now
        Log.e(TAG, "ARCore camera became unavailable", e)
        emit(
            mapOf(
                "type" to "error",
                "code" to "camera_unavailable",
                "message" to (e.message ?: "The camera is no longer available."),
            ),
        )
    }

    fun statusMap(): Map<String, Any?> = mapOf(
        "sessionInitialized" to (session != null),
        "resumed" to sessionResumed,
        "depthSupported" to depthSupported,
        "cameraConfig" to cameraConfigMap(),
    )

    private fun isActivityResumed(): Boolean {
        val owner = activity as? LifecycleOwner ?: return activityResumed
        return activityResumed || owner.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)
    }

    private fun maybeResume() {
        val currentSession = session ?: return
        val view = surfaceView ?: return
        if (!isActivityResumed() || sessionResumed) return

        try {
            currentSession.resume()
            sessionResumed = true
            view.onResume()
            emit(
                mapOf(
                    "type" to "session",
                    "state" to "resumed",
                    "cameraConfig" to cameraConfigMap(),
                ),
            )
        } catch (e: CameraNotAvailableException) {
            onCameraLost(e)
        } catch (e: Exception) {
            Log.e(TAG, "ARCore resume failed", e)
            emit(
                mapOf(
                    "type" to "error",
                    "code" to "arcore_resume_failed",
                    "message" to (e.message ?: "ARCore could not start the camera."),
                ),
            )
        }
    }

    private fun cameraConfigMap(): Map<String, Any?>? {
        val current = session ?: return null
        return try {
            val config = current.cameraConfig
            mapOf(
                "imageWidth" to config.imageSize.width,
                "imageHeight" to config.imageSize.height,
                "textureWidth" to config.textureSize.width,
                "textureHeight" to config.textureSize.height,
                "fpsMin" to config.fpsRange.lower,
                "fpsMax" to config.fpsRange.upper,
                "depthSensorUsage" to config.depthSensorUsage.name,
            )
        } catch (e: Exception) {
            null
        }
    }
}
