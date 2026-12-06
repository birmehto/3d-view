import 'dart:typed_data';

import 'package:dd/core/platform/scanner_models.dart';
import 'package:dd/features/viewer3d/data/reconstruction_math.dart';
import 'package:dd/features/viewer3d/domain/mesh_3d.dart';
import 'package:dd/features/viewer3d/presentation/widgets/model_3d_viewport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Uint8List _solidRgba(int width, int height, int r, int g, int b) {
  final out = Uint8List(width * height * 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final i = (y * width + x) * 4;
      // Add subtle pattern so gradient/stereo matchers have texture.
      final checker = ((x ~/ 4 + y ~/ 4) % 2 == 0) ? 20 : -20;
      out[i] = (r + checker).clamp(0, 255);
      out[i + 1] = (g + checker).clamp(0, 255);
      out[i + 2] = (b + checker).clamp(0, 255);
      out[i + 3] = 255;
    }
  }
  return out;
}

Float64List _identityPose({double tx = 0, double ty = 0, double tz = 0}) {
  return Float64List.fromList([
    1, 0, 0, 0, //
    0, 1, 0, 0, //
    0, 0, 1, 0, //
    tx, ty, tz, 1, //
  ]);
}

void main() {
  group('3D Reconstruction Math', () {
    test('reconstructs metric mesh and vertices from depth_ar frames', () {
      const w = 32;
      const h = 24;
      final depthBytes = Uint8List(w * h * 2);
      final depthData = ByteData.sublistView(depthBytes);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          // Flat plane at 1000 mm (1.0 m)
          depthData.setUint16((y * w + x) * 2, 1000, Endian.little);
        }
      }

      final frame = DecodedFrameInput(
        index: 1,
        captureMode: CaptureMode.depthAr,
        rgba: _solidRgba(w, h, 80, 200, 190),
        rgbWidth: w,
        rgbHeight: h,
        origWidth: w,
        origHeight: h,
        fx: 30,
        fy: 30,
        cx: 16,
        cy: 12,
        pose: _identityPose(),
        depthBytes: depthBytes,
        depthWidth: w,
        depthHeight: h,
        depthRowStride: w * 2,
        depthPixelStride: 2,
      );

      final model = reconstructFromDecodedFrames([frame], CaptureMode.depthAr);
      expect(model.method, ReconstructionMethod.metricDepthFusion);
      expect(model.vertexCount, greaterThan(100));
      expect(model.triangleCount, greaterThan(50));
      expect(model.cameras.length, 1);
      expect(model.minZ, closeTo(-1.0, 0.05));
    });

    test('reconstructs ARCore point cloud and stereo points for rgb_ar', () {
      const w = 48;
      const h = 36;
      final rgba = _solidRgba(w, h, 140, 180, 220);
      final cloud = Float32List.fromList([
        0.0, 0.0, -0.8, 0.9, //
        0.1, 0.05, -0.85, 0.85, //
        -0.1, -0.05, -0.75, 0.8, //
      ]);

      final f1 = DecodedFrameInput(
        index: 1,
        captureMode: CaptureMode.rgbAr,
        rgba: rgba,
        rgbWidth: w,
        rgbHeight: h,
        origWidth: w,
        origHeight: h,
        fx: 40,
        fy: 40,
        cx: 24,
        cy: 18,
        pose: _identityPose(tx: 0),
        pointCloud: cloud,
      );
      final f2 = DecodedFrameInput(
        index: 2,
        captureMode: CaptureMode.rgbAr,
        rgba: rgba,
        rgbWidth: w,
        rgbHeight: h,
        origWidth: w,
        origHeight: h,
        fx: 40,
        fy: 40,
        cx: 24,
        cy: 18,
        pose: _identityPose(tx: 0.08),
      );

      final model = reconstructFromDecodedFrames([f1, f2], CaptureMode.rgbAr);
      expect(model.method, ReconstructionMethod.arcoreMultiView);
      expect(model.vertexCount, greaterThanOrEqualTo(3));
      expect(model.cameras.length, 2);
    });

    test('reconstructs 3D relief and orbital cameras for rgb_camera', () {
      const w = 40;
      const h = 30;
      final rgba = _solidRgba(w, h, 100, 210, 180);
      final f1 = DecodedFrameInput(
        index: 1,
        captureMode: CaptureMode.rgbCamera,
        rgba: rgba,
        rgbWidth: w,
        rgbHeight: h,
        origWidth: w,
        origHeight: h,
        fx: 35,
        fy: 35,
        cx: 20,
        cy: 15,
        orientation: const [0, 0, 0, 1],
      );
      final f2 = DecodedFrameInput(
        index: 2,
        captureMode: CaptureMode.rgbCamera,
        rgba: rgba,
        rgbWidth: w,
        rgbHeight: h,
        origWidth: w,
        origHeight: h,
        fx: 35,
        fy: 35,
        cx: 20,
        cy: 15,
        orientation: const [0, 0.2588, 0, 0.9659], // ~30 deg yaw
      );

      final model = reconstructFromDecodedFrames(
        [f1, f2],
        CaptureMode.rgbCamera,
      );
      expect(model.method, ReconstructionMethod.photogrammetryEstimate);
      expect(model.vertexCount, greaterThan(50));
      expect(model.triangleCount, greaterThan(20));
      expect(model.cameras.length, 2);
    });

    test('round-trips Model3D binary cache and exports PLY/OBJ', () {
      final sample = buildSampleModel3D();
      expect(sample.isEmpty, isFalse);
      expect(sample.vertexCount, greaterThan(1000));
      expect(sample.triangleCount, greaterThan(1000));

      final bytes = sample.toBinaryBytes();
      final restored = Model3D.fromBinaryBytes(bytes);
      expect(restored, isNotNull);
      expect(restored!.vertexCount, sample.vertexCount);
      expect(restored.triangleCount, sample.triangleCount);
      expect(restored.cameras.length, sample.cameras.length);
      expect(restored.method, ReconstructionMethod.sampleModel);

      final ply = restored.toPlyString();
      expect(ply, contains('ply'));
      expect(ply, contains('element vertex ${restored.vertexCount}'));
      expect(ply, contains('element face ${restored.triangleCount}'));

      final obj = restored.toObjString();
      expect(obj, contains('v '));
      expect(obj, contains('f '));
    });
  });

  group('Model3DViewport', () {
    testWidgets('renders all render modes and responds to orbit gestures', (
      tester,
    ) async {
      final model = buildSampleModel3D();
      final controller = Model3DController();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 320,
              height: 320,
              child: Model3DViewport(model: model, controller: controller),
            ),
          ),
        ),
      );
      await tester.pump();

      final initialYaw = controller.yaw;
      await tester.drag(find.byType(Model3DViewport), const Offset(50, -20));
      await tester.pump();
      expect(controller.yaw, isNot(initialYaw));

      controller.setRenderMode(RenderMode3D.points);
      await tester.pump();
      controller.setRenderMode(RenderMode3D.wireframe);
      await tester.pumpAndSettle(const Duration(milliseconds: 100));

      controller.dispose();
    });
  });
}
