package com.example.scanner

import android.content.pm.PackageManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

/**
 * Owns the app-local [ScannerPlugin]. The plugin is registered with the Flutter
 * engine here instead of through GeneratedPluginRegistrant because it lives in
 * the app module and needs the hosting Activity.
 *
 * Activity lifecycle is forwarded explicitly. This is the only place that knows
 * about both Flutter and Android lifecycle; the rest of the native code is
 * lifecycle-agnostic.
 */
class MainActivity : FlutterActivity() {
    private var scannerPlugin: ScannerPlugin? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val plugin = ScannerPlugin(this)
        scannerPlugin = plugin
        flutterEngine.plugins.add(plugin)
    }

    override fun onResume() {
        super.onResume()
        scannerPlugin?.onResume()
    }

    override fun onPause() {
        scannerPlugin?.onPause()
        super.onPause()
    }

    override fun onDestroy() {
        scannerPlugin?.onDestroy()
        scannerPlugin = null
        super.onDestroy()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        scannerPlugin?.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }
}
