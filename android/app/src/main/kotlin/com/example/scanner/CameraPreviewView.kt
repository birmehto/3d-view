package com.example.scanner

import android.content.Context
import android.view.View
import androidx.camera.view.PreviewView
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

/** CameraX preview used by the RGB fallback capture path. */
class CameraPreviewView(
    context: Context,
    private val manager: RgbCaptureManager,
) : PlatformView {
    private val previewView = PreviewView(context).apply {
        scaleType = PreviewView.ScaleType.FILL_CENTER
    }

    init {
        manager.attachView(previewView)
    }

    override fun getView(): View = previewView

    override fun dispose() {
        manager.detachView(previewView)
    }
}

class CameraPreviewViewFactory(
    private val manager: RgbCaptureManager,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
        CameraPreviewView(context, manager)
}
