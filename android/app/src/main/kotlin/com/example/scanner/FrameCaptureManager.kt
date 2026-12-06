package com.example.scanner

import android.content.Context
import android.graphics.ImageFormat
import android.graphics.Rect
import android.graphics.YuvImage
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.media.Image
import android.os.Build
import android.os.SystemClock
import android.util.Log
import android.view.Surface
import android.view.WindowManager
import com.google.ar.core.Frame
import com.google.ar.core.PointCloud
import com.google.ar.core.TrackingState
import com.google.ar.core.exceptions.NotYetAvailableException
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedWriter
import java.io.File
import java.io.FileOutputStream
import java.io.FileWriter
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Locale
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * Captures synchronized RGB + depth + pose + intrinsics frames and writes them
 * to the project directory.
 *
 * Ownership / lifecycle:
 *  - ARCore [Image] objects are owned by this class and closed before returning
 *    from [onFrame]. Only copied byte arrays leave the GL thread.
 *  - File encoding happens on one writer thread. At most [MAX_PENDING] frames
 *    are queued; beyond that frames are dropped instead of growing memory.
 *  - [finish] / [stopAndDrain] must not run on the main thread; they wait for
 *    the writer to drain.
 *
 * Coordinate conventions (also written to metadata.json):
 *  - pose is camera-to-world in ARCore world space (right-handed, Y-up).
 *  - depth is 16-bit unsigned millimetres along the camera's -Z axis.
 *  - image intrinsics refer to the RGB image, not the preview.
 */
class FrameCaptureManager(
    private val context: Context,
    private val emit: (Map<String, Any?>) -> Unit,
) {
    companion object {
        private const val TAG = "FrameCaptureManager"
        private const val MAX_PENDING_FRAMES = 3
        private const val JPEG_QUALITY = 92
        private const val TRACKING_EMIT_INTERVAL_MS = 500L
    }

    private data class CameraCopy(
        val width: Int,
        val height: Int,
        val format: Int,
        val y: YuvPlane,
        val u: YuvPlane,
        val v: YuvPlane,
    )

    private data class DepthCopy(
        val width: Int,
        val height: Int,
        val format: Int,
        val rowStride: Int,
        val pixelStride: Int,
        val bytes: ByteArray,
    )

    private data class Intrinsics(
        val fx: Double,
        val fy: Double,
        val cx: Double,
        val cy: Double,
        val width: Int,
        val height: Int,
    )

    private data class FrameRecord(
        val index: Int,
        val timestampNs: Long,
        val capturedAtMs: Long,
        val rotationDegrees: Int,
        val camera: CameraCopy,
        val depth: DepthCopy?,
        val confidence: DepthCopy?,
        val pointCloud: FloatArray?,
        val pose: FloatArray,
        val intrinsics: Intrinsics,
    )

    private val lock = Any()
    private val pending = AtomicInteger(0)

    @Volatile
    private var active = false

    @Volatile
    private var finishing = false

    @Volatile
    private var frameCount = 0

    @Volatile
    private var droppedFrames = 0

    @Volatile
    private var depthUnavailableFrames = 0

    @Volatile
    private var bytesWritten = 0L

    @Volatile
    private var lastMeanLuma = 0.0

    @Volatile
    private var lastDepthValidRatio = 0.0

    @Volatile
    private var lastDepthAvailable = false

    @Volatile
    private var pointCloudCount = 0

    private var projectDir: File? = null
    private var projectId: String = ""
    private var projectName: String = ""
    private var captureMode: String = "depth_ar"
    private var captureIntervalMs = 500L
    private var startWallMs = 0L
    private var finishedWallMs: Long? = null
    private var lastCapturedWallMs = 0L
    private var nextIndex = 1
    private var writer: BufferedWriter? = null
    private var executor: ExecutorService? = null
    private var lastTrackingEmitMs = 0L
    private var lastTrackingState = ""
    private var lastTrackingReason = ""
    private var lastErrorEmitMs = 0L

    @Synchronized
    fun start(
        directory: String,
        projectId: String,
        projectName: String,
        intervalMs: Long,
        mode: String = "depth_ar",
    ) {
        if (active) throw IllegalStateException("A scan is already capturing frames.")

        val dir = File(directory)
        if (!dir.isDirectory && !dir.mkdirs()) {
            throw IOException("Could not create project directory: $directory")
        }
        File(dir, "images").mkdirs()
        File(dir, "depth").mkdirs()

        val indexFile = File(dir, "frames.jsonl")
        if (indexFile.exists() && !indexFile.delete()) {
            throw IOException("Could not reset ${indexFile.absolutePath}")
        }

        this.projectDir = dir
        this.projectId = projectId
        this.projectName = projectName
        this.captureMode = mode
        this.captureIntervalMs = intervalMs
        this.startWallMs = System.currentTimeMillis()
        this.finishedWallMs = null
        this.lastCapturedWallMs = 0L
        this.nextIndex = 1
        this.frameCount = 0
        this.droppedFrames = 0
        this.depthUnavailableFrames = 0
        this.bytesWritten = 0L
        this.lastMeanLuma = 0.0
        this.lastDepthValidRatio = 0.0
        this.lastDepthAvailable = false
        this.pointCloudCount = 0
        this.lastTrackingEmitMs = 0L
        this.lastTrackingState = ""
        this.lastTrackingReason = ""
        this.finishing = false
        this.active = true
        this.writer = BufferedWriter(FileWriter(indexFile, true))
        this.executor = Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "scan-frame-writer").apply { isDaemon = true }
        }

        writeMetadata("capturing")
        emit(progressMap())
    }

    @Synchronized
    fun pause() {
        if (projectDir == null || finishing) return
        active = false
        emit(progressMap())
    }

    @Synchronized
    fun resume() {
        if (projectDir == null || finishing) return
        active = true
        lastCapturedWallMs = 0L
        emit(progressMap())
    }

    /**
     * Called on the GL thread once per rendered frame. Tracking state is
     * reported even while paused; frames are only saved while active.
     */
    fun onFrame(frame: Frame) {
        val camera = frame.camera
        val now = SystemClock.elapsedRealtime()
        emitTrackingIfNeeded(now, camera.trackingState, camera.trackingFailureReason)

        if (!active || camera.trackingState != TrackingState.TRACKING) return
        if (now - lastCapturedWallMs < captureIntervalMs) return
        if (pending.get() >= MAX_PENDING_FRAMES) {
            droppedFrames++
            emit(progressMap())
            return
        }

        var cameraImage: Image? = null
        var depthImage: Image? = null
        var confidenceImage: Image? = null
        var pointCloud: PointCloud? = null

        try {
            cameraImage = frame.acquireCameraImage()
            if (cameraImage.format != ImageFormat.YUV_420_888) {
                throw IOException("Unexpected camera image format: ${cameraImage.format}")
            }
            val cameraCopy = copyCameraImage(cameraImage)

            val wantDepth = captureMode == "depth_ar"
            if (wantDepth) {
                depthImage = try {
                    frame.acquireDepthImage16Bits()
                } catch (_: NotYetAvailableException) {
                    null
                }
            }
            val depthCopy = depthImage?.let(::copyDepthImage)
            if (wantDepth) {
                if (depthCopy == null) {
                    depthUnavailableFrames++
                    lastDepthAvailable = false
                } else {
                    lastDepthAvailable = true
                }
            } else {
                lastDepthAvailable = false
            }

            if (wantDepth) {
                confidenceImage = try {
                    frame.acquireRawDepthConfidenceImage()
                } catch (_: Exception) {
                    null
                }
            }
            val confidenceCopy = confidenceImage?.let(::copyDepthImage)

            pointCloud = try {
                frame.acquirePointCloud()
            } catch (_: Exception) {
                null
            }
            val pointCloudCopy = pointCloud?.let(::copyPointCloud)

            val pose = FloatArray(16)
            camera.pose.toMatrix(pose, 0)

            val intrinsics = camera.imageIntrinsics
            val focal = intrinsics.focalLength
            val principal = intrinsics.principalPoint
            val dimensions = intrinsics.imageDimensions

            val record = FrameRecord(
                index = synchronized(this) { nextIndex++ },
                timestampNs = frame.timestamp,
                capturedAtMs = System.currentTimeMillis(),
                rotationDegrees = computeRotationDegrees(),
                camera = cameraCopy,
                depth = depthCopy,
                confidence = confidenceCopy,
                pointCloud = pointCloudCopy,
                pose = pose,
                intrinsics = Intrinsics(
                    fx = focal[0].toDouble(),
                    fy = focal[1].toDouble(),
                    cx = principal[0].toDouble(),
                    cy = principal[1].toDouble(),
                    width = dimensions[0],
                    height = dimensions[1],
                ),
            )

            lastCapturedWallMs = now
            val writerExecutor = executor ?: return
            pending.incrementAndGet()
            try {
                writerExecutor.execute {
                    try {
                        writeRecord(record)
                    } catch (t: Throwable) {
                        emitError("frame_write_failed", t)
                    } finally {
                        pending.decrementAndGet()
                    }
                }
            } catch (_: RejectedExecutionException) {
                pending.decrementAndGet()
                droppedFrames++
            }
        } catch (_: NotYetAvailableException) {
            // The camera image is not ready yet; the next frame will retry.
        } catch (e: Exception) {
            emitError("frame_capture_failed", e)
        } finally {
            cameraImage?.close()
            depthImage?.close()
            confidenceImage?.close()
            pointCloud?.close()
        }
    }

    fun onSessionPaused() {
        // Keep the desired capture state. ARCore simply stops producing frames
        // while the Activity is paused and resumes with the session.
    }

    /** Waits for the writer, finalizes metadata, and returns a summary. */
    fun finish(): Map<String, Any?> = drainAndClose(requestedStatus = "captured")

    /** Waits for the writer without claiming the scan completed. */
    fun stopAndDrain(): Map<String, Any?> = drainAndClose(requestedStatus = "stopped")

    /** Non-blocking shutdown used when the Flutter screen is disposed. */
    @Synchronized
    fun stopAsync() {
        if (projectDir == null) return
        active = false
        finishing = true
        val currentExecutor = executor
        executor = null
        try {
            currentExecutor?.execute {
                synchronized(lock) {
                    try {
                        writer?.flush()
                        writer?.close()
                    } catch (e: IOException) {
                        Log.w(TAG, "Failed to close frame index", e)
                    }
                    writer = null
                }
            }
        } catch (_: RejectedExecutionException) {
            // Writer was already shutting down.
        }
        currentExecutor?.shutdown()
    }

    fun progressMap(): Map<String, Any?> {
        val elapsed = when {
            startWallMs == 0L -> 0L
            else -> (finishedWallMs ?: System.currentTimeMillis()) - startWallMs
        }
        return mapOf(
            "type" to "capture",
            "isActive" to active,
            "frameCount" to frameCount,
            "droppedFrames" to droppedFrames,
            "depthUnavailableFrames" to depthUnavailableFrames,
            "bytesWritten" to bytesWritten,
            "elapsedMs" to elapsed,
            "meanLuma" to lastMeanLuma,
            "depthValidRatio" to lastDepthValidRatio,
            "captureIntervalMs" to captureIntervalMs,
            "pointCloudCount" to pointCloudCount,
        )
    }

    private fun drainAndClose(requestedStatus: String): Map<String, Any?> {
        val currentExecutor: ExecutorService?
        synchronized(this) {
            if (projectDir == null) return emptySummary(requestedStatus)
            if (finishing) return summaryMap(requestedStatus)
            finishing = true
            active = false
            currentExecutor = executor
            executor = null
        }

        currentExecutor?.shutdown()
        try {
            if (currentExecutor?.awaitTermination(20, TimeUnit.SECONDS) != true) {
                currentExecutor?.shutdownNow()
            }
        } catch (_: InterruptedException) {
            currentExecutor?.shutdownNow()
            Thread.currentThread().interrupt()
        }

        synchronized(lock) {
            try {
                writer?.flush()
                writer?.close()
            } catch (e: IOException) {
                Log.w(TAG, "Failed to close frame index", e)
            }
            writer = null
        }

        val finalStatus = if (requestedStatus == "captured" && frameCount == 0) {
            "empty"
        } else {
            requestedStatus
        }
        finishedWallMs = System.currentTimeMillis()
        writeMetadata(finalStatus)
        emit(
            mapOf(
                "type" to "session",
                "state" to "finished",
                "status" to finalStatus,
                "frameCount" to frameCount,
            ),
        )
        return summaryMap(finalStatus)
    }

    private fun summaryMap(status: String): Map<String, Any?> = mapOf(
        "status" to status,
        "frameCount" to frameCount,
        "droppedFrames" to droppedFrames,
        "depthUnavailableFrames" to depthUnavailableFrames,
        "durationMs" to if (startWallMs == 0L) 0L else {
            (finishedWallMs ?: System.currentTimeMillis()) - startWallMs
        },
        "bytesWritten" to bytesWritten,
    )

    private fun emptySummary(status: String): Map<String, Any?> = mapOf(
        "status" to status,
        "frameCount" to 0,
        "droppedFrames" to 0,
        "depthUnavailableFrames" to 0,
        "durationMs" to 0L,
        "bytesWritten" to 0L,
    )

    private fun emitTrackingIfNeeded(
        now: Long,
        state: TrackingState,
        reason: com.google.ar.core.TrackingFailureReason,
    ) {
        val stateName = state.name
        val reasonName = reason.name
        if (
            stateName == lastTrackingState &&
            reasonName == lastTrackingReason &&
            now - lastTrackingEmitMs < TRACKING_EMIT_INTERVAL_MS
        ) {
            return
        }
        lastTrackingEmitMs = now
        lastTrackingState = stateName
        lastTrackingReason = reasonName
        emit(
            mapOf(
                "type" to "tracking",
                "state" to stateName,
                "reason" to reasonName,
                "depthAvailable" to lastDepthAvailable,
                "timestampMs" to System.currentTimeMillis(),
            ),
        )
    }

    private fun copyPointCloud(cloud: PointCloud): FloatArray? {
        val buf = cloud.points.duplicate()
        buf.rewind()
        val totalFloats = buf.remaining()
        val totalPoints = totalFloats / 4
        if (totalPoints <= 0) return null
        val maxPoints = 300
        val step = if (totalPoints > maxPoints) totalPoints / maxPoints else 1
        val selected = ArrayList<Float>((totalPoints / step + 1) * 4)
        var i = 0
        while (i < totalPoints) {
            val idx = i * 4
            val x = buf.get(idx)
            val y = buf.get(idx + 1)
            val z = buf.get(idx + 2)
            val conf = buf.get(idx + 3)
            if (conf > 0.1f && x.isFinite() && y.isFinite() && z.isFinite()) {
                selected.add(x)
                selected.add(y)
                selected.add(z)
                selected.add(conf)
            }
            i += step
        }
        return if (selected.isEmpty()) null else selected.toFloatArray()
    }

    private fun copyCameraImage(image: Image): CameraCopy {
        val planes = image.planes
        if (planes.size < 3) {
            throw IOException("Camera image did not expose three YUV planes.")
        }
        return CameraCopy(
            width = image.width,
            height = image.height,
            format = image.format,
            y = copyPlane(planes[0]),
            u = copyPlane(planes[1]),
            v = copyPlane(planes[2]),
        )
    }

    private fun copyDepthImage(image: Image): DepthCopy {
        val plane = image.planes[0]
        return DepthCopy(
            width = image.width,
            height = image.height,
            format = image.format,
            rowStride = plane.rowStride,
            pixelStride = plane.pixelStride,
            bytes = copyPlane(plane).bytes,
        )
    }

    private fun copyPlane(plane: Image.Plane): YuvPlane {
        val buffer = plane.buffer.duplicate()
        buffer.rewind()
        val bytes = ByteArray(buffer.remaining())
        buffer.get(bytes)
        return YuvPlane(bytes, plane.rowStride, plane.pixelStride)
    }

    private fun depthValidRatio(depth: DepthCopy): Double {
        val pixels = depth.width * depth.height
        if (pixels == 0) return 0.0
        val buffer = ByteBuffer.wrap(depth.bytes).order(ByteOrder.nativeOrder())
        var valid = 0
        for (row in 0 until depth.height) {
            val sourceRow = row * depth.rowStride
            for (col in 0 until depth.width) {
                val offset = sourceRow + col * depth.pixelStride
                if (offset + 1 < depth.bytes.size) {
                    val value = buffer.getShort(offset).toInt() and 0xFFFF
                    if (value != 0) valid++
                }
            }
        }
        return valid.toDouble() / pixels
    }

    private fun writeRecord(record: FrameRecord) {
        val dir = projectDir ?: return
        val baseName = String.format(Locale.US, "frame_%06d", record.index)

        val nv21 = YuvJpeg.toNv21(
            record.camera.width,
            record.camera.height,
            record.camera.y,
            record.camera.u,
            record.camera.v,
        )
        val meanLuma = YuvJpeg.meanLuma(
            record.camera.width,
            record.camera.height,
            record.camera.y,
        )
        val depthValidRatio = record.depth?.let(::depthValidRatio) ?: 0.0

        val imageFile = File(File(dir, "images"), "$baseName.jpg")
        YuvJpeg.writeJpeg(
            nv21,
            record.camera.width,
            record.camera.height,
            JPEG_QUALITY,
            imageFile,
        )

        val depthFile = record.depth?.let { depth ->
            File(File(dir, "depth"), "$baseName.bin").also {
                YuvJpeg.writeBytes(it, depth.bytes)
            }
        }

        var confidenceFile: File? = null
        record.confidence?.let {
            confidenceFile = File(File(dir, "depth"), "$baseName.confidence.bin")
            YuvJpeg.writeBytes(confidenceFile!!, it.bytes)
        }

        val line = buildFrameJson(
            record = record,
            imageName = imageFile.name,
            depthName = depthFile?.name,
            confidenceName = confidenceFile?.name,
            meanLuma = meanLuma,
            depthValidRatio = depthValidRatio,
        )

        var addedBytes = imageFile.length() + (depthFile?.length() ?: 0L)
        confidenceFile?.let { addedBytes += it.length() }

        synchronized(lock) {
            val currentWriter = writer ?: return
            currentWriter.write(line)
            currentWriter.newLine()
            currentWriter.flush()
            frameCount++
            bytesWritten += addedBytes
            lastMeanLuma = meanLuma
            lastDepthValidRatio = depthValidRatio
            record.pointCloud?.let { pointCloudCount += it.size / 4 }
        }
        emit(progressMap())
    }

    private fun buildFrameJson(
        record: FrameRecord,
        imageName: String,
        depthName: String?,
        confidenceName: String?,
        meanLuma: Double,
        depthValidRatio: Double,
    ): String {
        val json = JSONObject().apply {
            put("index", record.index)
            put("timestampNs", record.timestampNs)
            put("capturedAtMs", record.capturedAtMs)
            put("captureMode", captureMode)
            put("image", "images/$imageName")
            put("imageWidth", record.camera.width)
            put("imageHeight", record.camera.height)
            put("imageFormat", formatName(record.camera.format))
            put("rotationDegrees", record.rotationDegrees)
            put("poseSource", "arcore")
            put("pose", JSONArray().apply {
                record.pose.forEach { put(it.toDouble()) }
            })
            put("intrinsics", JSONObject().apply {
                put("fx", record.intrinsics.fx)
                put("fy", record.intrinsics.fy)
                put("cx", record.intrinsics.cx)
                put("cy", record.intrinsics.cy)
                put("width", record.intrinsics.width)
                put("height", record.intrinsics.height)
            })
            put("depthAvailable", record.depth != null)
            if (depthName != null) {
                record.depth?.let { depth ->
                    put("depth", JSONObject().apply {
                        put("file", "depth/$depthName")
                        put("width", depth.width)
                        put("height", depth.height)
                        put("format", formatName(depth.format))
                        put("rowStride", depth.rowStride)
                        put("pixelStride", depth.pixelStride)
                        put("validRatio", depthValidRatio)
                        put("unit", "millimetres")
                    })
                }
            }
            confidenceName?.let { name ->
                record.confidence?.let { confidence ->
                    put("confidence", JSONObject().apply {
                        put("file", "depth/$name")
                        put("width", confidence.width)
                        put("height", confidence.height)
                        put("format", formatName(confidence.format))
                        put("rowStride", confidence.rowStride)
                        put("pixelStride", confidence.pixelStride)
                    })
                }
            }
            record.pointCloud?.let { cloud ->
                put("pointCloud", JSONArray().apply {
                    cloud.forEach { put(it.toDouble()) }
                })
            }
            put("quality", JSONObject().apply {
                put("meanLuma", meanLuma)
                put("depthValidRatio", depthValidRatio)
            })
        }
        return json.toString()
    }


    private fun writeMetadata(status: String) {
        val dir = projectDir ?: return
        val json = JSONObject().apply {
            put("schemaVersion", 1)
            put("projectId", projectId)
            put("name", projectName)
            put("status", status)
            put("captureMode", captureMode)
            put("startedAtMs", startWallMs)
            put("finishedAtMs", finishedWallMs ?: JSONObject.NULL)
            put("captureIntervalMs", captureIntervalMs)
            put("frameCount", frameCount)
            put("droppedFrames", droppedFrames)
            put("depthUnavailableFrames", depthUnavailableFrames)
            put("device", JSONObject().apply {
                put("manufacturer", Build.MANUFACTURER)
                put("model", Build.MODEL)
                put("device", Build.DEVICE)
                put("androidSdk", Build.VERSION.SDK_INT)
            })
            put("arcoreVersion", arCoreVersion())
            put("coordinateSystem", "ARCore world space, Y-up; pose is camera-to-world; depth is 16-bit millimetres")
            put("storage", JSONObject().apply {
                put("images", "images/")
                put("depth", "depth/")
                put("index", "frames.jsonl")
            })
        }
        YuvJpeg.writeJson(File(dir, "metadata.json"), json)
    }


    @Suppress("DEPRECATION")
    private fun computeRotationDegrees(): Int {
        val displayRotationDeg = try {
            val wm = context.getSystemService(Context.WINDOW_SERVICE) as? WindowManager
            when (wm?.defaultDisplay?.rotation) {
                Surface.ROTATION_90 -> 90
                Surface.ROTATION_180 -> 180
                Surface.ROTATION_270 -> 270
                else -> 0
            }
        } catch (_: Exception) {
            0
        }
        val sensorOrientation = try {
            val cm = context.getSystemService(Context.CAMERA_SERVICE) as? CameraManager
            var found = 90
            if (cm != null) {
                for (id in cm.cameraIdList) {
                    val chars = cm.getCameraCharacteristics(id)
                    if (chars.get(CameraCharacteristics.LENS_FACING) ==
                        CameraCharacteristics.LENS_FACING_BACK
                    ) {
                        found = chars.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90
                        break
                    }
                }
            }
            found
        } catch (_: Exception) {
            90
        }
        return (sensorOrientation - displayRotationDeg + 360) % 360
    }

    @Suppress("DEPRECATION")
    private fun arCoreVersion(): String? = try {
        context.packageManager.getPackageInfo("com.google.ar.core", 0).versionName
    } catch (_: Exception) {
        null
    }

    private fun formatName(format: Int): String = when (format) {
        ImageFormat.YUV_420_888 -> "YUV_420_888"
        ImageFormat.DEPTH16 -> "DEPTH16"
        else -> "FORMAT_$format"
    }

    private fun emitError(code: String, throwable: Throwable) {
        val now = System.currentTimeMillis()
        if (now - lastErrorEmitMs < 1_000L) return
        lastErrorEmitMs = now
        Log.e(TAG, "$code: ${throwable.message}", throwable)
        emit(
            mapOf(
                "type" to "error",
                "code" to code,
                "message" to (throwable.message ?: throwable.javaClass.simpleName),
            ),
        )
    }
}
