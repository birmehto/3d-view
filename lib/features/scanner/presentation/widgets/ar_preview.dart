import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// ARCore camera preview (RGB + depth path).
class ArPreview extends StatelessWidget {
  const ArPreview({super.key});

  @override
  Widget build(BuildContext context) {
    return const _NativePreview(viewType: 'com.example.scanner/ar_preview');
  }
}

/// CameraX preview for the RGB fallback path.
class CameraPreview extends StatelessWidget {
  const CameraPreview({super.key});

  @override
  Widget build(BuildContext context) {
    return const _NativePreview(viewType: 'com.example.scanner/camera_preview');
  }
}

/// Native preview surface. Kept deliberately dumb: all capture state arrives
/// through ScannerBridge events.
///
/// Hybrid composition is required because the native views are SurfaceView
/// based (GLSurfaceView / PreviewView). The default texture-layer mode cannot
/// capture a SurfaceView, which would leave the preview black.
class _NativePreview extends StatelessWidget {
  const _NativePreview({required this.viewType});

  final String viewType;

  @override
  Widget build(BuildContext context) {
    if (kIsWeb) {
      return const ColoredBox(
        color: Colors.black,
        child: Center(
          child: Text('Camera preview is available on mobile devices.'),
        ),
      );
    }

    if (defaultTargetPlatform == TargetPlatform.iOS) {
      return UiKitView(
        viewType: viewType,
        layoutDirection: Directionality.of(context),
        creationParamsCodec: const StandardMessageCodec(),
      );
    }

    if (defaultTargetPlatform != TargetPlatform.android) {
      return const ColoredBox(
        color: Colors.black,
        child: Center(
          child: Text('Camera preview is available on Android and iOS.'),
        ),
      );
    }

    return PlatformViewLink(
      viewType: viewType,
      surfaceFactory: (context, controller) {
        return AndroidViewSurface(
          controller: controller as AndroidViewController,
          gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
          hitTestBehavior: PlatformViewHitTestBehavior.transparent,
        );
      },
      onCreatePlatformView: (params) {
        return PlatformViewsService.initExpensiveAndroidView(
            id: params.id,
            viewType: viewType,
            layoutDirection: Directionality.of(context),
            creationParamsCodec: const StandardMessageCodec(),
            onFocus: () => params.onFocusChanged(true),
          )
          ..addOnPlatformViewCreatedListener(params.onPlatformViewCreated)
          ..create();
      },
    );
  }
}
