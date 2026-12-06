import 'dart:math' as math;
import 'dart:typed_data';

import '../../../core/platform/scanner_models.dart';
import '../domain/mesh_3d.dart';

/// Raw decoded frame payload passed into a background Isolate for 3D
/// reconstruction (kept free of `dart:ui` so Isolate.run and tests work cleanly).
class DecodedFrameInput {
  const DecodedFrameInput({
    required this.index,
    required this.captureMode,
    required this.rgba,
    required this.rgbWidth,
    required this.rgbHeight,
    required this.origWidth,
    required this.origHeight,
    required this.fx,
    required this.fy,
    required this.cx,
    required this.cy,
    this.rotationDegrees = 0,
    this.pose,
    this.orientation,
    this.depthBytes,
    this.depthWidth = 0,
    this.depthHeight = 0,
    this.depthRowStride = 0,
    this.depthPixelStride = 2,
    this.confidenceBytes,
    this.confidenceWidth = 0,
    this.confidenceHeight = 0,
    this.confidenceRowStride = 0,
    this.confidencePixelStride = 1,
    this.pointCloud,
  });

  final int index;
  final CaptureMode captureMode;
  final Uint8List rgba;
  final int rgbWidth;
  final int rgbHeight;
  final int origWidth;
  final int origHeight;
  final double fx;
  final double fy;
  final double cx;
  final double cy;
  final int rotationDegrees;
  final Float64List? pose;
  final List<double>? orientation;
  final Uint8List? depthBytes;
  final int depthWidth;
  final int depthHeight;
  final int depthRowStride;
  final int depthPixelStride;
  final Uint8List? confidenceBytes;
  final int confidenceWidth;
  final int confidenceHeight;
  final int confidenceRowStride;
  final int confidencePixelStride;
  final Float32List? pointCloud;
}

/// Entry point for pure-Dart Isolate 3D reconstruction across all capture modes.
Model3D reconstructFromDecodedFrames(
  List<DecodedFrameInput> frames,
  CaptureMode primaryMode,
) {
  if (frames.isEmpty) {
    return Model3D(
      positions: Float32List(0),
      normals: Float32List(0),
      colors: Uint32List(0),
      indices: Int32List(0),
      cameras: const [],
      method: primaryMode == CaptureMode.depthAr
          ? ReconstructionMethod.metricDepthFusion
          : primaryMode == CaptureMode.rgbAr
          ? ReconstructionMethod.arcoreMultiView
          : ReconstructionMethod.photogrammetryEstimate,
      sourceFrameCount: 0,
    );
  }

  final hasDepthFrames = frames.any(
    (f) => f.depthBytes != null && f.pose != null && f.depthWidth > 0,
  );
  if (hasDepthFrames) {
    return _reconstructDepthAr(frames);
  }

  final hasArPoses = frames.any((f) => f.pose != null && f.pose!.length == 16);
  if (hasArPoses) {
    return _reconstructRgbAr(frames);
  }

  return _reconstructRgbCamera(frames);
}

// ---------------------------------------------------------------------------
// 1. Metric RGB-D Fusion (depth_ar)
// ---------------------------------------------------------------------------

Model3D _reconstructDepthAr(List<DecodedFrameInput> frames) {
  final sampledFrames = _subsampleFrames(frames, maxFrames: 24);
  final voxelSize = _estimateAdaptiveDepthVoxelSize(sampledFrames);
  final fusion = _VoxelFusion(voxelSize: voxelSize, maxVertices: 48000);
  final cameras = <CameraPose3D>[];

  for (final frame in sampledFrames) {
    final pose = frame.pose;
    if (pose == null || pose.length < 16) continue;
    cameras.add(_cameraFromPoseMatrix(frame.index, pose));

    final depthBytes = frame.depthBytes;
    if (depthBytes == null || frame.depthWidth <= 0 || frame.depthHeight <= 0) {
      _mergePointCloud(frame, fusion);
      continue;
    }

    final dw = frame.depthWidth;
    final dh = frame.depthHeight;
    final step = dw > 180 ? 2 : 1;
    final gw = (dw + step - 1) ~/ step;
    final gh = (dh + step - 1) ~/ step;
    final gridVertexIds = Int32List(gw * gh)..fillRange(0, gw * gh, -1);
    final gridDepthM = Float32List(gw * gh);

    final depthData = ByteData.sublistView(depthBytes);
    final scaleX = dw / math.max(1, frame.origWidth);
    final scaleY = dh / math.max(1, frame.origHeight);
    final fx = (frame.fx > 1 ? frame.fx : frame.origWidth * 0.85) * scaleX;
    final fy = (frame.fy > 1 ? frame.fy : frame.origWidth * 0.85) * scaleY;
    final cx = (frame.cx > 0 ? frame.cx : frame.origWidth * 0.5) * scaleX;
    final cy = (frame.cy > 0 ? frame.cy : frame.origHeight * 0.5) * scaleY;

    int? readDepthMm(int x, int y) {
      if (x < 0 || x >= dw || y < 0 || y >= dh) return null;
      final off = y * frame.depthRowStride + x * frame.depthPixelStride;
      if (off + 1 >= depthBytes.lengthInBytes) return null;
      final mm = depthData.getUint16(off, Endian.little);
      return (mm >= 120 && mm <= 3500) ? mm : null;
    }

    for (var gy = 0; gy < gh; gy++) {
      final dy = gy * step;
      for (var gx = 0; gx < gw; gx++) {
        final dx = gx * step;
        final depthMm = readDepthMm(dx, dy);
        if (depthMm == null) continue;

        final zM = depthMm * 0.001;
        // Erode occlusion boundary pixels where ARCore's smoothed depth
        // interpolates across foreground/background jumps.
        final edgeJumpMm = math.max(30.0, depthMm * 0.045);
        final dL = readDepthMm(dx - step, dy);
        final dR = readDepthMm(dx + step, dy);
        final dU = readDepthMm(dx, dy - step);
        final dD = readDepthMm(dx, dy + step);
        if ((dL != null && (dL - depthMm).abs() > edgeJumpMm) ||
            (dR != null && (dR - depthMm).abs() > edgeJumpMm) ||
            (dU != null && (dU - depthMm).abs() > edgeJumpMm) ||
            (dD != null && (dD - depthMm).abs() > edgeJumpMm)) {
          continue;
        }

        final xCam = ((dx + 0.5) - cx) * zM / fx;
        final yCam = -((dy + 0.5) - cy) * zM / fy;
        final zCam = -zM;

        final wx =
            pose[0] * xCam + pose[4] * yCam + pose[8] * zCam + pose[12];
        final wy =
            pose[1] * xCam + pose[5] * yCam + pose[9] * zCam + pose[13];
        final wz =
            pose[2] * xCam + pose[6] * yCam + pose[10] * zCam + pose[14];

        final rx = ((dx + 0.5) * frame.rgbWidth / dw).floor().clamp(
          0,
          frame.rgbWidth - 1,
        );
        final ry = ((dy + 0.5) * frame.rgbHeight / dh).floor().clamp(
          0,
          frame.rgbHeight - 1,
        );
        final color = _sampleRgba(frame.rgba, frame.rgbWidth, rx, ry);

        // Estimate local surface normal from neighboring depth gradients.
        var nx = -pose[8];
        var ny = -pose[9];
        var nz = -pose[10];
        if (dL != null && dR != null && dU != null && dD != null) {
          final dzdx = ((dR - dL) * 0.001) / (2.0 * step);
          final dzdy = ((dD - dU) * 0.001) / (2.0 * step);
          final lx = -dzdx * fx / zM;
          final ly = dzdy * fy / zM;
          final lz = 1.0;
          final wnx = pose[0] * lx + pose[4] * ly + pose[8] * lz;
          final wny = pose[1] * lx + pose[5] * ly + pose[9] * lz;
          final wnz = pose[2] * lx + pose[6] * ly + pose[10] * lz;
          final nLen = math.sqrt(wnx * wnx + wny * wny + wnz * wnz);
          if (nLen > 1e-5) {
            nx = wnx / nLen;
            ny = wny / nLen;
            nz = wnz / nLen;
          }
        }

        final vId = fusion.addPoint(wx, wy, wz, nx, ny, nz, color);
        if (vId >= 0) {
          final cell = gy * gw + gx;
          gridVertexIds[cell] = vId;
          gridDepthM[cell] = zM;
        }
      }
    }

    _emitGridTriangles(
      fusion: fusion,
      gridVertexIds: gridVertexIds,
      gridDepthM: gridDepthM,
      gw: gw,
      gh: gh,
      step: step,
      fx: fx,
      maxTriangleCount: 65000,
    );
    _mergePointCloud(frame, fusion);
  }

  return fusion.buildModel(
    cameras: cameras,
    method: ReconstructionMethod.metricDepthFusion,
    sourceFrameCount: frames.length,
  );
}

double _estimateAdaptiveDepthVoxelSize(List<DecodedFrameInput> frames) {
  var minX = double.infinity;
  var minY = double.infinity;
  var minZ = double.infinity;
  var maxX = -double.infinity;
  var maxY = -double.infinity;
  var maxZ = -double.infinity;
  var samples = 0;

  for (final frame in frames) {
    final pose = frame.pose;
    final depthBytes = frame.depthBytes;
    if (pose == null || pose.length < 16 || depthBytes == null) continue;
    final dw = frame.depthWidth;
    final dh = frame.depthHeight;
    if (dw <= 0 || dh <= 0) continue;

    final depthData = ByteData.sublistView(depthBytes);
    final scaleX = dw / math.max(1, frame.origWidth);
    final scaleY = dh / math.max(1, frame.origHeight);
    final fx = (frame.fx > 1 ? frame.fx : frame.origWidth * 0.85) * scaleX;
    final fy = (frame.fy > 1 ? frame.fy : frame.origWidth * 0.85) * scaleY;
    final cx = (frame.cx > 0 ? frame.cx : frame.origWidth * 0.5) * scaleX;
    final cy = (frame.cy > 0 ? frame.cy : frame.origHeight * 0.5) * scaleY;

    for (var dy = 0; dy < dh; dy += 8) {
      final rowOff = dy * frame.depthRowStride;
      for (var dx = 0; dx < dw; dx += 8) {
        final off = rowOff + dx * frame.depthPixelStride;
        if (off + 1 >= depthBytes.lengthInBytes) continue;
        final mm = depthData.getUint16(off, Endian.little);
        if (mm < 120 || mm > 3500) continue;
        final zM = mm * 0.001;
        final xCam = ((dx + 0.5) - cx) * zM / fx;
        final yCam = -((dy + 0.5) - cy) * zM / fy;
        final zCam = -zM;
        final wx = pose[0] * xCam + pose[4] * yCam + pose[8] * zCam + pose[12];
        final wy = pose[1] * xCam + pose[5] * yCam + pose[9] * zCam + pose[13];
        final wz = pose[2] * xCam + pose[6] * yCam + pose[10] * zCam + pose[14];
        if (wx < minX) minX = wx;
        if (wy < minY) minY = wy;
        if (wz < minZ) minZ = wz;
        if (wx > maxX) maxX = wx;
        if (wy > maxY) maxY = wy;
        if (wz > maxZ) maxZ = wz;
        samples++;
      }
    }
  }

  if (samples < 8) return 0.012;
  final dx = maxX - minX;
  final dy = maxY - minY;
  final dz = maxZ - minZ;
  final diag = math.sqrt(dx * dx + dy * dy + dz * dz);
  return (diag / 115.0).clamp(0.010, 0.036);
}

// ---------------------------------------------------------------------------
// 2. ARCore Multi-View + Sparse Point Cloud (rgb_ar)
// ---------------------------------------------------------------------------

Model3D _reconstructRgbAr(List<DecodedFrameInput> frames) {
  final sampledFrames = _subsampleFrames(frames, maxFrames: 24);
  final fusion = _VoxelFusion(voxelSize: 0.012, maxVertices: 24000);
  final cameras = <CameraPose3D>[];

  for (final frame in sampledFrames) {
    final pose = frame.pose;
    if (pose == null || pose.length < 16) continue;
    cameras.add(_cameraFromPoseMatrix(frame.index, pose));
    _mergePointCloud(frame, fusion);
  }

  // Pairwise epipolar stereo matching between frames with baseline >= 2.5cm.
  final lumaCache = <int, Uint8List>{};
  Uint8List lumaOf(DecodedFrameInput f) =>
      lumaCache.putIfAbsent(f.index, () => _toLuma(f.rgba, f.rgbWidth, f.rgbHeight));

  for (var i = 0; i < sampledFrames.length - 1; i++) {
    final fA = sampledFrames[i];
    final poseA = fA.pose;
    if (poseA == null || poseA.length < 16) continue;

    // Find partner frame with sufficient baseline.
    DecodedFrameInput? fB;
    for (var j = i + 1; j < sampledFrames.length; j++) {
      final candidate = sampledFrames[j];
      final pB = candidate.pose;
      if (pB == null || pB.length < 16) continue;
      final dx = pB[12] - poseA[12];
      final dy = pB[13] - poseA[13];
      final dz = pB[14] - poseA[14];
      final dist = math.sqrt(dx * dx + dy * dy + dz * dz);
      if (dist >= 0.025) {
        fB = candidate;
        break;
      }
    }
    if (fB == null) continue;
    final poseB = fB.pose!;
    final invB = _invertRigidTransform(poseB);

    final lumaA = lumaOf(fA);
    final lumaB = lumaOf(fB);

    final wA = fA.rgbWidth;
    final hA = fA.rgbHeight;
    final wB = fB.rgbWidth;
    final hB = fB.rgbHeight;

    final sxA = wA / math.max(1, fA.origWidth);
    final syA = hA / math.max(1, fA.origHeight);
    final fxA = (fA.fx > 1 ? fA.fx : fA.origWidth * 0.85) * sxA;
    final fyA = (fA.fy > 1 ? fA.fy : fA.origWidth * 0.85) * syA;
    final cxA = (fA.cx > 0 ? fA.cx : fA.origWidth * 0.5) * sxA;
    final cyA = (fA.cy > 0 ? fA.cy : fA.origHeight * 0.5) * syA;

    final sxB = wB / math.max(1, fB.origWidth);
    final syB = hB / math.max(1, fB.origHeight);
    final fxB = (fB.fx > 1 ? fB.fx : fB.origWidth * 0.85) * sxB;
    final fyB = (fB.fy > 1 ? fB.fy : fB.origWidth * 0.85) * syB;
    final cxB = (fB.cx > 0 ? fB.cx : fB.origWidth * 0.5) * sxB;
    final cyB = (fB.cy > 0 ? fB.cy : fB.origHeight * 0.5) * syB;

    const step = 4;
    final gw = math.max(1, (wA - 12) ~/ step);
    final gh = math.max(1, (hA - 12) ~/ step);
    final gridIds = Int32List(gw * gh)..fillRange(0, gw * gh, -1);
    final gridDepth = Float32List(gw * gh);

    const depthSteps = 22;
    const invZMin = 1.0 / 3.0;
    const invZMax = 1.0 / 0.25;

    for (var gy = 0; gy < gh; gy++) {
      final py = 6 + gy * step;
      for (var gx = 0; gx < gw; gx++) {
        final px = 6 + gx * step;
        if (_patchGradient(lumaA, wA, px, py) < 10) continue;

        var bestCost = 1e9;
        var secondBest = 1e9;
        var bestZ = 0.0;

        for (var s = 0; s < depthSteps; s++) {
          final invZ = invZMin + (invZMax - invZMin) * (s / (depthSteps - 1));
          final zM = 1.0 / invZ;

          final xCam = (px - cxA) * zM / fxA;
          final yCam = -(py - cyA) * zM / fyA;
          final zCam = -zM;

          final wx = poseA[0] * xCam + poseA[4] * yCam + poseA[8] * zCam + poseA[12];
          final wy = poseA[1] * xCam + poseA[5] * yCam + poseA[9] * zCam + poseA[13];
          final wz = poseA[2] * xCam + poseA[6] * yCam + poseA[10] * zCam + poseA[14];

          final bx = invB[0] * wx + invB[4] * wy + invB[8] * wz + invB[12];
          final by = invB[1] * wx + invB[5] * wy + invB[9] * wz + invB[13];
          final bz = invB[2] * wx + invB[6] * wy + invB[10] * wz + invB[14];
          if (bz >= -0.15) continue;

          final uB = (bx * fxB / -bz + cxB).round();
          final vB = (-by * fyB / -bz + cyB).round();
          if (uB < 3 || uB >= wB - 3 || vB < 3 || vB >= hB - 3) continue;

          final cost = _patchSad(lumaA, wA, px, py, lumaB, wB, uB, vB);
          if (cost < bestCost) {
            secondBest = bestCost;
            bestCost = cost;
            bestZ = zM;
          } else if (cost < secondBest) {
            secondBest = cost;
          }
        }

        if (bestZ > 0 && bestCost < 28.0 && bestCost < secondBest * 0.78) {
          final xCam = (px - cxA) * bestZ / fxA;
          final yCam = -(py - cyA) * bestZ / fyA;
          final zCam = -bestZ;
          final wx = poseA[0] * xCam + poseA[4] * yCam + poseA[8] * zCam + poseA[12];
          final wy = poseA[1] * xCam + poseA[5] * yCam + poseA[9] * zCam + poseA[13];
          final wz = poseA[2] * xCam + poseA[6] * yCam + poseA[10] * zCam + poseA[14];
          final color = _sampleRgba(fA.rgba, wA, px, py);
          final vId = fusion.addPoint(
            wx,
            wy,
            wz,
            -poseA[8],
            -poseA[9],
            -poseA[10],
            color,
          );
          if (vId >= 0) {
            final cell = gy * gw + gx;
            gridIds[cell] = vId;
            gridDepth[cell] = bestZ;
          }
        }
      }
    }

    _emitGridTriangles(
      fusion: fusion,
      gridVertexIds: gridIds,
      gridDepthM: gridDepth,
      gw: gw,
      gh: gh,
      step: step,
      fx: fxA,
      maxTriangleCount: 35000,
    );
  }

  return fusion.buildModel(
    cameras: cameras,
    method: ReconstructionMethod.arcoreMultiView,
    sourceFrameCount: frames.length,
  );
}

// ---------------------------------------------------------------------------
// 3. CameraX / AVFoundation RGB + IMU Photogrammetry (rgb_camera)
// ---------------------------------------------------------------------------

Model3D _reconstructRgbCamera(List<DecodedFrameInput> frames) {
  final sampledFrames = _subsampleFrames(frames, maxFrames: 24);
  final fusion = _VoxelFusion(voxelSize: 0.012, maxVertices: 22000);
  final cameras = <CameraPose3D>[];
  final poses = _estimateOrbitalPoses(sampledFrames);

  final lumaList = [
    for (final f in sampledFrames) _toLuma(f.rgba, f.rgbWidth, f.rgbHeight),
  ];

  for (var i = 0; i < sampledFrames.length; i++) {
    final frame = sampledFrames[i];
    final pose = poses[i];
    cameras.add(_cameraFromPoseMatrix(frame.index, pose));

    final w = frame.rgbWidth;
    final h = frame.rgbHeight;
    final luma = lumaList[i];
    final nextLuma = sampledFrames.length > 1
        ? lumaList[(i + 1) % sampledFrames.length]
        : null;
    final nextFrame = sampledFrames.length > 1
        ? sampledFrames[(i + 1) % sampledFrames.length]
        : null;

    final sx = w / math.max(1, frame.origWidth);
    final sy = h / math.max(1, frame.origHeight);
    final fx = (frame.fx > 1 ? frame.fx : frame.origWidth * 0.866) * sx;
    final fy = (frame.fy > 1 ? frame.fy : frame.origWidth * 0.866) * sy;
    final cx = (frame.cx > 0 ? frame.cx : frame.origWidth * 0.5) * sx;
    final cy = (frame.cy > 0 ? frame.cy : frame.origHeight * 0.5) * sy;

    const step = 3;
    final gw = math.max(2, (w - 8) ~/ step);
    final gh = math.max(2, (h - 8) ~/ step);
    final gridIds = Int32List(gw * gh)..fillRange(0, gw * gh, -1);
    final gridDepth = Float32List(gw * gh);

    // Estimate median frame-to-frame motion so foreground parallax stands out.
    final globalShift = (nextLuma != null && nextFrame != null)
        ? _estimateGlobalShift(luma, w, h, nextLuma, nextFrame.rgbWidth, nextFrame.rgbHeight)
        : const _Shift(0, 0);

    for (var gy = 0; gy < gh; gy++) {
      final py = 4 + gy * step;
      final ny = (py - cy) / (h * 0.5);
      for (var gx = 0; gx < gw; gx++) {
        final px = 4 + gx * step;
        final nx = (px - cx) / (w * 0.5);
        final radial2 = nx * nx + ny * ny;

        final grad = _patchGradient(luma, w, px, py);
        final lum = luma[py * w + px] / 255.0;

        // Parallax cue relative to global motion when multi-frame is available.
        var parallaxBoost = 0.0;
        if (nextLuma != null &&
            nextFrame != null &&
            px >= 8 &&
            px < w - 8 &&
            py >= 8 &&
            py < h - 8 &&
            grad >= 6) {
          final localFlow = _localPatchFlow(
            luma,
            w,
            h,
            px,
            py,
            nextLuma,
            nextFrame.rgbWidth,
            nextFrame.rgbHeight,
            globalShift.dx,
            globalShift.dy,
          );
          final relDisp = math.sqrt(
            (localFlow.dx - globalShift.dx) * (localFlow.dx - globalShift.dx) +
                (localFlow.dy - globalShift.dy) * (localFlow.dy - globalShift.dy),
          );
          parallaxBoost = (relDisp / 6.0).clamp(0.0, 0.25);
        }

        // Foreground object sits near orbit center (0.85m from camera).
        // Skip very flat far-edge background regions on multi-frame scans so
        // the centered object stands out cleanly in 3D.
        final centerWeight = math.exp(-radial2 * 1.15);
        if (sampledFrames.length > 1 && radial2 > 0.95 && grad < 8) {
          continue;
        }

        final edgeRelief = (grad / 45.0).clamp(0.0, 0.14);
        final relief = (0.14 * centerWeight) + edgeRelief + (0.08 * lum) + parallaxBoost;
        final zM = (0.98 - relief).clamp(0.42, 1.15);

        final xCamRaw = (px - cx) * zM / fx;
        final yCamRaw = -(py - cy) * zM / fy;
        final double xCam;
        final double yCam;
        switch (frame.rotationDegrees % 360) {
          case 90:
            xCam = yCamRaw;
            yCam = -xCamRaw;
          case 180:
            xCam = -xCamRaw;
            yCam = -yCamRaw;
          case 270:
            xCam = -yCamRaw;
            yCam = xCamRaw;
          default:
            xCam = xCamRaw;
            yCam = yCamRaw;
        }
        final zCam = -zM;

        final wx = pose[0] * xCam + pose[4] * yCam + pose[8] * zCam + pose[12];
        final wy = pose[1] * xCam + pose[5] * yCam + pose[9] * zCam + pose[13];
        final wz = pose[2] * xCam + pose[6] * yCam + pose[10] * zCam + pose[14];

        final color = _sampleRgba(frame.rgba, w, px, py);
        final vId = fusion.addPoint(
          wx,
          wy,
          wz,
          -pose[8],
          -pose[9],
          -pose[10],
          color,
        );
        if (vId >= 0) {
          final cell = gy * gw + gx;
          gridIds[cell] = vId;
          gridDepth[cell] = zM;
        }
      }
    }

    _emitGridTriangles(
      fusion: fusion,
      gridVertexIds: gridIds,
      gridDepthM: gridDepth,
      gw: gw,
      gh: gh,
      step: step,
      fx: fx,
      maxTriangleCount: 38000,
    );
  }

  return fusion.buildModel(
    cameras: cameras,
    method: ReconstructionMethod.photogrammetryEstimate,
    sourceFrameCount: frames.length,
  );
}

List<Float64List> _estimateOrbitalPoses(List<DecodedFrameInput> frames) {
  const orbitRadius = 0.85;
  final count = frames.length;
  final rotations = <Float64List>[];

  Float64List? baseInv;
  var maxYawSpread = 0.0;
  var prevFwdX = 0.0;
  var prevFwdZ = -1.0;

  for (var i = 0; i < count; i++) {
    final o = frames[i].orientation;
    if (o != null && o.length == 4) {
      final rot = _quatToMat3(o[0], o[1], o[2], o[3]);
      baseInv ??= _transposeMat3(rot);
      final rel = _mulMat3(baseInv, rot);
      rotations.add(rel);
      final fx = -rel[6];
      final fz = -rel[8];
      if (i > 0) {
        final dot = (fx * prevFwdX + fz * prevFwdZ).clamp(-1.0, 1.0);
        maxYawSpread += math.acos(dot);
      }
      prevFwdX = fx;
      prevFwdZ = fz;
    }
  }

  final useImu = rotations.length == count && maxYawSpread > 0.14;
  final result = <Float64List>[];
  for (var i = 0; i < count; i++) {
    final mat = Float64List(16);
    if (useImu) {
      final r = rotations[i];
      // Camera looks along -Z in camera space (column 2 = -forward).
      final fwdX = -r[6];
      final fwdY = -r[7];
      final fwdZ = -r[8];
      mat[0] = r[0];
      mat[1] = r[1];
      mat[2] = r[2];
      mat[4] = r[3];
      mat[5] = r[4];
      mat[6] = r[5];
      mat[8] = r[6];
      mat[9] = r[7];
      mat[10] = r[8];
      mat[12] = -fwdX * orbitRadius;
      mat[13] = -fwdY * orbitRadius;
      mat[14] = -fwdZ * orbitRadius;
      mat[15] = 1.0;
    } else {
      // Smooth orbital arc fallback when IMU is absent or static (e.g. emulator).
      final span = count > 8 ? math.pi * 1.1 : math.pi * 0.45;
      final t = count <= 1 ? 0.5 : i / (count - 1);
      final angle = -span * 0.5 + span * t;
      final c = math.cos(angle);
      final s = math.sin(angle);
      // Camera rotated by `angle` around Y, placed at (sin*R, 0, cos*R).
      mat[0] = c;
      mat[1] = 0;
      mat[2] = -s;
      mat[4] = 0;
      mat[5] = 1;
      mat[6] = 0;
      mat[8] = s;
      mat[9] = 0;
      mat[10] = c;
      mat[12] = s * orbitRadius;
      mat[13] = 0;
      mat[14] = c * orbitRadius;
      mat[15] = 1.0;
    }
    result.add(mat);
  }
  return result;
}

// ---------------------------------------------------------------------------
// 4. Sample Procedural 3D Scan (for devices without camera / instant testing)
// ---------------------------------------------------------------------------

Model3D buildSampleModel3D() {
  const rings = 44;
  const segments = 56;
  final positions = <double>[];
  final normals = <double>[];
  final colors = <int>[];
  final indices = <int>[];

  // Lathe sculpture / artifact on a circular plinth.
  for (var r = 0; r <= rings; r++) {
    final v = r / rings;
    final y = -0.18 + v * 0.42;
    double radius;
    if (v < 0.14) {
      // Plinth base
      radius = 0.16;
    } else if (v < 0.18) {
      radius = 0.16 - (v - 0.14) * 1.5;
    } else {
      // Organic fluted vessel silhouette
      final t = (v - 0.18) / 0.82;
      radius =
          0.075 +
          0.075 * math.sin(t * math.pi * 1.12) +
          0.015 * math.cos(t * math.pi * 5.0);
    }

    for (var s = 0; s <= segments; s++) {
      final u = s / segments;
      final theta = u * math.pi * 2.0;
      final flute = v >= 0.18 ? 0.008 * math.sin(theta * 12.0 + v * 6.0) : 0.0;
      final rad = math.max(0.015, radius + flute);
      final x = rad * math.cos(theta);
      final z = rad * math.sin(theta);

      positions.addAll([x, y, z]);
      final nx = math.cos(theta);
      final nz = math.sin(theta);
      normals.addAll([nx, 0.15, nz]);

      int argb;
      if (v < 0.16) {
        argb = 0xFF334155; // slate plinth
      } else {
        final hueMix = 0.5 + 0.5 * math.sin(theta * 2.0 + v * 4.0);
        final cr = (42 + 65 * hueMix).round().clamp(0, 255);
        final cg = (180 + 55 * (1.0 - v * 0.4)).round().clamp(0, 255);
        final cb = (195 + 45 * (1.0 - hueMix)).round().clamp(0, 255);
        argb = (0xFF << 24) | (cr << 16) | (cg << 8) | cb;
      }
      colors.add(argb);
    }
  }

  final stride = segments + 1;
  for (var r = 0; r < rings; r++) {
    for (var s = 0; s < segments; s++) {
      final a = r * stride + s;
      final b = a + 1;
      final c = (r + 1) * stride + s;
      final d = c + 1;
      indices.addAll([a, c, b, b, c, d]);
    }
  }

  final cameras = <CameraPose3D>[];
  const camCount = 14;
  for (var i = 0; i < camCount; i++) {
    final angle = (i / camCount) * math.pi * 2.0;
    final cx = 0.58 * math.cos(angle);
    final cz = 0.58 * math.sin(angle);
    final cy = 0.14 + 0.05 * math.sin(angle * 2.0);
    final len = math.sqrt(cx * cx + cy * cy + cz * cz);
    cameras.add(
      CameraPose3D(
        frameIndex: i + 1,
        positionX: cx,
        positionY: cy,
        positionZ: cz,
        forwardX: -cx / len,
        forwardY: -cy / len,
        forwardZ: -cz / len,
        upX: 0,
        upY: 1,
        upZ: 0,
      ),
    );
  }

  return Model3D(
    positions: Float32List.fromList(positions),
    normals: Float32List.fromList(normals),
    colors: Uint32List.fromList(colors),
    indices: Int32List.fromList(indices),
    cameras: cameras,
    method: ReconstructionMethod.sampleModel,
    sourceFrameCount: camCount,
  );
}

// ---------------------------------------------------------------------------
// Shared Voxel Fusion & Geometry Helpers
// ---------------------------------------------------------------------------

class _VoxelFusion {
  _VoxelFusion({required this.voxelSize, required this.maxVertices});

  final double voxelSize;
  final int maxVertices;
  final Map<int, int> _voxelToId = <int, int>{};

  final List<double> _sumX = <double>[];
  final List<double> _sumY = <double>[];
  final List<double> _sumZ = <double>[];
  final List<double> _sumNx = <double>[];
  final List<double> _sumNy = <double>[];
  final List<double> _sumNz = <double>[];
  final List<int> _sumR = <int>[];
  final List<int> _sumG = <int>[];
  final List<int> _sumB = <int>[];
  final List<int> _counts = <int>[];
  final List<int> _triIndices = <int>[];
  final Set<int> _seenTris = <int>{};

  int get vertexCount => _counts.length;
  int get triangleCount => _triIndices.length ~/ 3;

  int addPoint(
    double x,
    double y,
    double z,
    double nx,
    double ny,
    double nz,
    int argb,
  ) {
    if (!x.isFinite || !y.isFinite || !z.isFinite) return -1;
    final gx = (x / voxelSize).floor();
    final gy = (y / voxelSize).floor();
    final gz = (z / voxelSize).floor();
    final key = _packGridKey(gx, gy, gz);

    final existing = _voxelToId[key];
    final r = (argb >> 16) & 0xFF;
    final g = (argb >> 8) & 0xFF;
    final b = argb & 0xFF;

    if (existing != null) {
      _sumX[existing] += x;
      _sumY[existing] += y;
      _sumZ[existing] += z;
      _sumNx[existing] += nx;
      _sumNy[existing] += ny;
      _sumNz[existing] += nz;
      _sumR[existing] += r;
      _sumG[existing] += g;
      _sumB[existing] += b;
      _counts[existing] += 1;
      return existing;
    }

    if (_counts.length >= maxVertices) return -1;

    final id = _counts.length;
    _voxelToId[key] = id;
    _sumX.add(x);
    _sumY.add(y);
    _sumZ.add(z);
    _sumNx.add(nx);
    _sumNy.add(ny);
    _sumNz.add(nz);
    _sumR.add(r);
    _sumG.add(g);
    _sumB.add(b);
    _counts.add(1);
    return id;
  }

  bool _withinEdgeLimit(int a, int b, int c, double limit) {
    final limit2 = limit * limit;
    final ax = _sumX[a] / _counts[a];
    final ay = _sumY[a] / _counts[a];
    final az = _sumZ[a] / _counts[a];
    final bx = _sumX[b] / _counts[b];
    final by = _sumY[b] / _counts[b];
    final bz = _sumZ[b] / _counts[b];
    final cx = _sumX[c] / _counts[c];
    final cy = _sumY[c] / _counts[c];
    final cz = _sumZ[c] / _counts[c];

    final ab2 = (ax - bx) * (ax - bx) + (ay - by) * (ay - by) + (az - bz) * (az - bz);
    if (ab2 > limit2) return false;
    final bc2 = (bx - cx) * (bx - cx) + (by - cy) * (by - cy) + (bz - cz) * (bz - cz);
    if (bc2 > limit2) return false;
    final ca2 = (cx - ax) * (cx - ax) + (cy - ay) * (cy - ay) + (cz - az) * (cz - az);
    return ca2 <= limit2;
  }

  void addTriangle(int a, int b, int c, {double edgeLimit = 0.25}) {
    if (a < 0 || b < 0 || c < 0) return;
    if (a == b || b == c || a == c) return;
    if (!_withinEdgeLimit(a, b, c, edgeLimit)) return;
    // Canonicalize order for deduplication across overlapping frames.
    final minV = math.min(a, math.min(b, c));
    final maxV = math.max(a, math.max(b, c));
    final midV = a + b + c - minV - maxV;
    final triKey = (minV << 40) | (midV << 20) | maxV;
    if (!_seenTris.add(triKey)) return;

    _triIndices.add(a);
    _triIndices.add(b);
    _triIndices.add(c);

    // Accumulate face normal into vertices.
    final ax = _sumX[a] / _counts[a];
    final ay = _sumY[a] / _counts[a];
    final az = _sumZ[a] / _counts[a];
    final bx = _sumX[b] / _counts[b];
    final by = _sumY[b] / _counts[b];
    final bz = _sumZ[b] / _counts[b];
    final cx = _sumX[c] / _counts[c];
    final cy = _sumY[c] / _counts[c];
    final cz = _sumZ[c] / _counts[c];

    final ux = bx - ax;
    final uy = by - ay;
    final uz = bz - az;
    final vx = cx - ax;
    final vy = cy - ay;
    final vz = cz - az;
    final fnx = uy * vz - uz * vy;
    final fny = uz * vx - ux * vz;
    final fnz = ux * vy - uy * vx;

    for (final v in [a, b, c]) {
      _sumNx[v] += fnx;
      _sumNy[v] += fny;
      _sumNz[v] += fnz;
    }
  }

  Model3D buildModel({
    required List<CameraPose3D> cameras,
    required ReconstructionMethod method,
    required int sourceFrameCount,
  }) {
    final n = _counts.length;
    final positions = Float32List(n * 3);
    final normals = Float32List(n * 3);
    final colors = Uint32List(n);

    for (var i = 0; i < n; i++) {
      final inv = 1.0 / _counts[i];
      final p = i * 3;
      positions[p] = _sumX[i] * inv;
      positions[p + 1] = _sumY[i] * inv;
      positions[p + 2] = _sumZ[i] * inv;

      final nx = _sumNx[i];
      final ny = _sumNy[i];
      final nz = _sumNz[i];
      final len = math.sqrt(nx * nx + ny * ny + nz * nz);
      if (len > 1e-6) {
        normals[p] = nx / len;
        normals[p + 1] = ny / len;
        normals[p + 2] = nz / len;
      } else {
        normals[p] = 0;
        normals[p + 1] = 1;
        normals[p + 2] = 0;
      }

      final r = (_sumR[i] * inv).round().clamp(0, 255);
      final g = (_sumG[i] * inv).round().clamp(0, 255);
      final b = (_sumB[i] * inv).round().clamp(0, 255);
      colors[i] = (0xFF << 24) | (r << 16) | (g << 8) | b;
    }

    return Model3D(
      positions: positions,
      normals: normals,
      colors: colors,
      indices: Int32List.fromList(_triIndices),
      cameras: cameras,
      method: method,
      sourceFrameCount: sourceFrameCount,
    );
  }
}

int _packGridKey(int gx, int gy, int gz) {
  const bias = 1 << 19; // +/- ~5000m at 1cm voxel size
  const mask = (1 << 20) - 1;
  return (((gx + bias) & mask) << 40) |
      (((gy + bias) & mask) << 20) |
      ((gz + bias) & mask);
}

void _emitGridTriangles({
  required _VoxelFusion fusion,
  required Int32List gridVertexIds,
  required Float32List gridDepthM,
  required int gw,
  required int gh,
  required int step,
  required double fx,
  required int maxTriangleCount,
}) {
  final safeFx = math.max(1.0, fx);
  for (var y = 0; y < gh - 1; y++) {
    if (fusion.triangleCount >= maxTriangleCount) break;
    for (var x = 0; x < gw - 1; x++) {
      final i00 = y * gw + x;
      final i10 = i00 + 1;
      final i01 = i00 + gw;
      final i11 = i01 + 1;

      final v00 = gridVertexIds[i00];
      final v10 = gridVertexIds[i10];
      final v01 = gridVertexIds[i01];
      final v11 = gridVertexIds[i11];

      final z00 = gridDepthM[i00];
      final z10 = gridDepthM[i10];
      final z01 = gridDepthM[i01];
      final z11 = gridDepthM[i11];

      if (v00 >= 0 && v01 >= 0 && v10 >= 0) {
        final meanZ = (z00 + z01 + z10) / 3.0;
        final thresh = math.max(0.025, 0.038 * meanZ);
        final edgeLimit = math.max(
          fusion.voxelSize * 5.0,
          (step * meanZ / safeFx) * 3.5,
        );
        if ((z00 - z01).abs() < thresh &&
            (z00 - z10).abs() < thresh &&
            (z01 - z10).abs() < thresh) {
          fusion.addTriangle(v00, v01, v10, edgeLimit: edgeLimit);
        }
      }
      if (v10 >= 0 && v01 >= 0 && v11 >= 0) {
        final meanZ = (z10 + z01 + z11) / 3.0;
        final thresh = math.max(0.025, 0.038 * meanZ);
        final edgeLimit = math.max(
          fusion.voxelSize * 5.0,
          (step * meanZ / safeFx) * 3.5,
        );
        if ((z10 - z01).abs() < thresh &&
            (z10 - z11).abs() < thresh &&
            (z01 - z11).abs() < thresh) {
          fusion.addTriangle(v10, v01, v11, edgeLimit: edgeLimit);
        }
      }
    }
  }
}

void _mergePointCloud(DecodedFrameInput frame, _VoxelFusion fusion) {
  final cloud = frame.pointCloud;
  final pose = frame.pose;
  if (cloud == null || cloud.length < 4 || pose == null || pose.length < 16) {
    return;
  }
  final inv = _invertRigidTransform(pose);
  final sx = frame.rgbWidth / math.max(1, frame.origWidth);
  final sy = frame.rgbHeight / math.max(1, frame.origHeight);
  final fx = (frame.fx > 1 ? frame.fx : frame.origWidth * 0.85) * sx;
  final fy = (frame.fy > 1 ? frame.fy : frame.origWidth * 0.85) * sy;
  final cx = (frame.cx > 0 ? frame.cx : frame.origWidth * 0.5) * sx;
  final cy = (frame.cy > 0 ? frame.cy : frame.origHeight * 0.5) * sy;

  for (var i = 0; i + 3 < cloud.length; i += 4) {
    final wx = cloud[i];
    final wy = cloud[i + 1];
    final wz = cloud[i + 2];
    final conf = cloud[i + 3];
    if (conf < 0.15) continue;

    final cxCam = inv[0] * wx + inv[4] * wy + inv[8] * wz + inv[12];
    final cyCam = inv[1] * wx + inv[5] * wy + inv[9] * wz + inv[13];
    final czCam = inv[2] * wx + inv[6] * wy + inv[10] * wz + inv[14];
    var color = 0xFF5EEAD4;
    if (czCam < -0.1) {
      final u = (cxCam * fx / -czCam + cx).round();
      final v = (-cyCam * fy / -czCam + cy).round();
      if (u >= 0 && u < frame.rgbWidth && v >= 0 && v < frame.rgbHeight) {
        color = _sampleRgba(frame.rgba, frame.rgbWidth, u, v);
      }
    }
    fusion.addPoint(wx, wy, wz, -pose[8], -pose[9], -pose[10], color);
  }
}

List<DecodedFrameInput> _subsampleFrames(
  List<DecodedFrameInput> frames, {
  required int maxFrames,
}) {
  if (frames.length <= maxFrames) return frames;
  final result = <DecodedFrameInput>[];
  for (var i = 0; i < maxFrames; i++) {
    final idx = (i * (frames.length - 1) / (maxFrames - 1)).round();
    result.add(frames[idx]);
  }
  return result;
}

CameraPose3D _cameraFromPoseMatrix(int frameIndex, Float64List m) {
  return CameraPose3D(
    frameIndex: frameIndex,
    positionX: m[12],
    positionY: m[13],
    positionZ: m[14],
    forwardX: -m[8],
    forwardY: -m[9],
    forwardZ: -m[10],
    upX: m[4],
    upY: m[5],
    upZ: m[6],
  );
}

int _sampleRgba(Uint8List rgba, int width, int x, int y) {
  final off = (y * width + x) * 4;
  if (off + 3 >= rgba.lengthInBytes) return 0xFFFFFFFF;
  final r = rgba[off];
  final g = rgba[off + 1];
  final b = rgba[off + 2];
  return (0xFF << 24) | (r << 16) | (g << 8) | b;
}

Uint8List _toLuma(Uint8List rgba, int width, int height) {
  final out = Uint8List(width * height);
  for (var i = 0, p = 0; i < out.length; i++, p += 4) {
    out[i] = ((rgba[p] * 77 + rgba[p + 1] * 150 + rgba[p + 2] * 29) >> 8);
  }
  return out;
}

int _patchGradient(Uint8List luma, int width, int x, int y) {
  final idx = y * width + x;
  final gx = (luma[idx + 1] - luma[idx - 1]).abs();
  final gy = (luma[idx + width] - luma[idx - width]).abs();
  return (gx + gy) >> 1;
}

double _patchSad(
  Uint8List lumaA,
  int wA,
  int ax,
  int ay,
  Uint8List lumaB,
  int wB,
  int bx,
  int by,
) {
  var sumA = 0;
  var sumB = 0;
  for (var dy = -1; dy <= 1; dy++) {
    final rowA = (ay + dy) * wA + ax;
    final rowB = (by + dy) * wB + bx;
    for (var dx = -1; dx <= 1; dx++) {
      sumA += lumaA[rowA + dx];
      sumB += lumaB[rowB + dx];
    }
  }
  final meanDiff = (sumA - sumB) ~/ 9;
  var sad = 0;
  for (var dy = -1; dy <= 1; dy++) {
    final rowA = (ay + dy) * wA + ax;
    final rowB = (by + dy) * wB + bx;
    for (var dx = -1; dx <= 1; dx++) {
      sad += ((lumaA[rowA + dx] - lumaB[rowB + dx]) - meanDiff).abs();
    }
  }
  return sad / 9.0;
}

class _Shift {
  const _Shift(this.dx, this.dy);
  final int dx;
  final int dy;
}

_Shift _localPatchFlow(
  Uint8List lumaA,
  int wA,
  int hA,
  int ax,
  int ay,
  Uint8List lumaB,
  int wB,
  int hB,
  int hintDx,
  int hintDy,
) {
  var bestCost = 1 << 30;
  var bestDx = hintDx;
  var bestDy = hintDy;
  for (var dy = hintDy - 4; dy <= hintDy + 4; dy += 2) {
    final by = ay + dy;
    if (by < 2 || by >= hB - 2) continue;
    for (var dx = hintDx - 4; dx <= hintDx + 4; dx += 2) {
      final bx = ax + dx;
      if (bx < 2 || bx >= wB - 2) continue;
      final cost = _patchSad(lumaA, wA, ax, ay, lumaB, wB, bx, by);
      if (cost < bestCost) {
        bestCost = cost.round();
        bestDx = dx;
        bestDy = dy;
      }
    }
  }
  return _Shift(bestDx, bestDy);
}

_Shift _estimateGlobalShift(
  Uint8List lumaA,
  int wA,
  int hA,
  Uint8List lumaB,
  int wB,
  int hB,
) {
  final samplesX = [wA ~/ 4, wA ~/ 2, (3 * wA) ~/ 4];
  final samplesY = [hA ~/ 4, hA ~/ 2, (3 * hA) ~/ 4];
  var bestScore = 1e12;
  var bestDx = 0;
  var bestDy = 0;

  for (var dy = -8; dy <= 8; dy += 2) {
    for (var dx = -10; dx <= 10; dx += 2) {
      var total = 0.0;
      var count = 0;
      for (final py in samplesY) {
        final by = py + dy;
        if (by < 3 || by >= hB - 3) continue;
        for (final px in samplesX) {
          final bx = px + dx;
          if (bx < 3 || bx >= wB - 3) continue;
          total += _patchSad(lumaA, wA, px, py, lumaB, wB, bx, by);
          count++;
        }
      }
      if (count > 0 && total / count < bestScore) {
        bestScore = total / count;
        bestDx = dx;
        bestDy = dy;
      }
    }
  }
  return _Shift(bestDx, bestDy);
}

Float64List _invertRigidTransform(Float64List m) {
  final out = Float64List(16);
  // Transpose upper-left 3x3 rotation.
  out[0] = m[0];
  out[1] = m[4];
  out[2] = m[8];
  out[4] = m[1];
  out[5] = m[5];
  out[6] = m[9];
  out[8] = m[2];
  out[9] = m[6];
  out[10] = m[10];
  final tx = m[12];
  final ty = m[13];
  final tz = m[14];
  out[12] = -(out[0] * tx + out[4] * ty + out[8] * tz);
  out[13] = -(out[1] * tx + out[5] * ty + out[9] * tz);
  out[14] = -(out[2] * tx + out[6] * ty + out[10] * tz);
  out[15] = 1.0;
  return out;
}

Float64List _quatToMat3(double x, double y, double z, double w) {
  final norm = math.sqrt(x * x + y * y + z * z + w * w);
  if (norm < 1e-8) {
    return Float64List.fromList([1, 0, 0, 0, 1, 0, 0, 0, 1]);
  }
  final qx = x / norm;
  final qy = y / norm;
  final qz = z / norm;
  final qw = w / norm;

  final xx = qx * qx;
  final yy = qy * qy;
  final zz = qz * qz;
  final xy = qx * qy;
  final xz = qx * qz;
  final yz = qy * qz;
  final wx = qw * qx;
  final wy = qw * qy;
  final wz = qw * qz;

  // Column-major 3x3
  return Float64List.fromList([
    1 - 2 * (yy + zz),
    2 * (xy + wz),
    2 * (xz - wy),
    2 * (xy - wz),
    1 - 2 * (xx + zz),
    2 * (yz + wx),
    2 * (xz + wy),
    2 * (yz - wx),
    1 - 2 * (xx + yy),
  ]);
}

Float64List _transposeMat3(Float64List m) {
  return Float64List.fromList([
    m[0],
    m[3],
    m[6],
    m[1],
    m[4],
    m[7],
    m[2],
    m[5],
    m[8],
  ]);
}

Float64List _mulMat3(Float64List a, Float64List b) {
  final out = Float64List(9);
  for (var col = 0; col < 3; col++) {
    for (var row = 0; row < 3; row++) {
      out[col * 3 + row] =
          a[row] * b[col * 3] +
          a[3 + row] * b[col * 3 + 1] +
          a[6 + row] * b[col * 3 + 2];
    }
  }
  return out;
}
