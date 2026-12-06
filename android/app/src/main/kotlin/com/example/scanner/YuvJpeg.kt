package com.example.scanner

import android.graphics.ImageFormat
import android.graphics.Rect
import android.graphics.YuvImage
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import org.json.JSONObject

/** One plane of a YUV_420_888 image, copied out of the camera buffer. */
internal data class YuvPlane(
    val bytes: ByteArray,
    val rowStride: Int,
    val pixelStride: Int,
)

/** Shared YUV -> JPEG and atomic file helpers used by both capture engines. */
internal object YuvJpeg {
    fun toNv21(
        width: Int,
        height: Int,
        y: YuvPlane,
        u: YuvPlane,
        v: YuvPlane,
    ): ByteArray {
        if (width % 2 != 0 || height % 2 != 0) {
            throw IOException("Camera image dimensions must be even: ${width}x$height")
        }

        val output = ByteArray(width * height * 3 / 2)
        for (row in 0 until height) {
            val sourceRow = row * y.rowStride
            val targetRow = row * width
            for (col in 0 until width) {
                output[targetRow + col] = y.bytes[sourceRow + col * y.pixelStride]
            }
        }

        val chromaOffset = width * height
        val chromaWidth = width / 2
        val chromaHeight = height / 2
        for (row in 0 until chromaHeight) {
            val uRow = row * u.rowStride
            val vRow = row * v.rowStride
            val targetRow = chromaOffset + row * width
            for (col in 0 until chromaWidth) {
                output[targetRow + col * 2] = v.bytes[vRow + col * v.pixelStride]
                output[targetRow + col * 2 + 1] = u.bytes[uRow + col * u.pixelStride]
            }
        }
        return output
    }

    fun meanLuma(width: Int, height: Int, y: YuvPlane): Double {
        var sum = 0L
        for (row in 0 until height) {
            val sourceRow = row * y.rowStride
            for (col in 0 until width) {
                sum += y.bytes[sourceRow + col * y.pixelStride].toInt() and 0xFF
            }
        }
        val pixels = width * height
        return if (pixels == 0) 0.0 else sum.toDouble() / pixels
    }

    fun writeJpeg(
        nv21: ByteArray,
        width: Int,
        height: Int,
        quality: Int,
        destination: File,
    ) {
        val yuvImage = YuvImage(nv21, ImageFormat.NV21, width, height, null)
        val temporary = File(destination.parentFile, "${destination.name}.tmp")
        FileOutputStream(temporary).use { output ->
            val compressed = yuvImage.compressToJpeg(
                Rect(0, 0, width, height),
                quality,
                output,
            )
            if (!compressed) {
                throw IOException("JPEG compression failed for ${destination.name}")
            }
        }
        replaceAtomically(temporary, destination)
    }

    fun writeBytes(destination: File, bytes: ByteArray) {
        val temporary = File(destination.parentFile, "${destination.name}.tmp")
        FileOutputStream(temporary).use { it.write(bytes) }
        replaceAtomically(temporary, destination)
    }

    fun writeJson(destination: File, json: JSONObject) {
        val temporary = File(destination.parentFile, "${destination.name}.tmp")
        temporary.writeText(json.toString())
        replaceAtomically(temporary, destination)
    }

    private fun replaceAtomically(temporary: File, destination: File) {
        if (destination.exists()) destination.delete()
        if (!temporary.renameTo(destination)) {
            temporary.copyTo(destination, overwrite = true)
            temporary.delete()
        }
    }
}
