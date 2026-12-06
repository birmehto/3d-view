import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../../core/platform/scanner_models.dart';
import '../../../core/storage/project_paths.dart';
import '../../projects/application/projects_controller.dart';
import '../../projects/domain/scan_project.dart';
import '../domain/mesh_3d.dart';
import 'reconstruction_math.dart';

class CapturedFrameThumb {
  const CapturedFrameThumb({
    required this.file,
    required this.rotationDegrees,
  });

  final File file;
  final int rotationDegrees;
}

class ReconstructionEngine {
  Future<Model3D?> loadCached(String storagePath) async {
    final paths = ProjectPaths.forStoragePath(storagePath);
    final cacheFile = File(paths.model3dCache);
    if (!await cacheFile.exists()) return null;
    try {
      final bytes = await cacheFile.readAsBytes();
      return Model3D.fromBinaryBytes(bytes);
    } catch (_) {
      return null;
    }
  }

  Future<bool> hasCachedModel(String storagePath) async {
    final paths = ProjectPaths.forStoragePath(storagePath);
    return File(paths.model3dCache).exists();
  }

  Future<Model3D> loadOrReconstruct(
    ScanProject project, {
    bool forceRebuild = false,
  }) async {
    if (!forceRebuild) {
      final cached = await loadCached(project.storagePath);
      if (cached != null && !cached.isEmpty) return cached;
    }

    final paths = ProjectPaths.forStoragePath(project.storagePath);
    final indexFile = File(paths.framesIndex);

    // Check if this is a sample project without frames.jsonl.
    final metaFile = File(paths.metadata);
    if (!await indexFile.exists()) {
      if (await metaFile.exists()) {
        try {
          final meta = jsonDecode(await metaFile.readAsString());
          if (meta is Map && meta['isSample'] == true) {
            final sample = buildSampleModel3D();
            await File(paths.model3dCache).writeAsBytes(sample.toBinaryBytes());
            return sample;
          }
        } catch (_) {}
      }
      return Model3D(
        positions: Float32List(0),
        normals: Float32List(0),
        colors: Uint32List(0),
        indices: Int32List(0),
        cameras: const [],
        method: ReconstructionMethod.photogrammetryEstimate,
        sourceFrameCount: 0,
      );
    }

    final lines = await indexFile.readAsLines();
    final records = <Map<String, dynamic>>[];
    for (final raw in lines) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map<String, dynamic>) {
          records.add(decoded);
        }
      } catch (_) {
        // Ignore trailing partial line if a scan was interrupted mid-write.
      }
    }

    if (records.isEmpty) {
      return reconstructFromDecodedFrames(const [], project.captureMode);
    }

    final selected = _subsampleRecords(records, maxFrames: 28);
    final decodedInputs = <DecodedFrameInput>[];

    for (final rec in selected) {
      final input = await _decodeRecord(paths, rec, project.captureMode);
      if (input != null) decodedInputs.add(input);
    }

    final mode = project.captureMode;
    final model = await Isolate.run(
      () => reconstructFromDecodedFrames(decodedInputs, mode),
    );

    if (!model.isEmpty) {
      try {
        await File(paths.model3dCache).writeAsBytes(model.toBinaryBytes());
      } catch (_) {
        // Non-fatal if cache write fails.
      }
    }

    return model;
  }

  Future<String> exportPly(ScanProject project, Model3D model) async {
    final paths = ProjectPaths.forStoragePath(project.storagePath);
    final file = File(paths.plyExport);
    await file.writeAsString(model.toPlyString());
    return file.path;
  }

  Future<String> exportObj(ScanProject project, Model3D model) async {
    final paths = ProjectPaths.forStoragePath(project.storagePath);
    final file = File(paths.objExport);
    await file.writeAsString(model.toObjString());
    return file.path;
  }

  Future<List<CapturedFrameThumb>> listCapturedFrameThumbs(
    String storagePath, {
    int limit = 16,
  }) async {
    final paths = ProjectPaths.forStoragePath(storagePath);
    final rotations = <String, int>{};
    final indexFile = File(paths.framesIndex);
    if (await indexFile.exists()) {
      try {
        for (final raw in await indexFile.readAsLines()) {
          final trimmed = raw.trim();
          if (trimmed.isEmpty) continue;
          final rec = jsonDecode(trimmed);
          if (rec is Map) {
            final img = rec['image'] as String?;
            if (img == null) continue;
            final rot = (rec['rotationDegrees'] as num?)?.toInt();
            if (rot != null) {
              rotations[p.basename(img)] = rot;
            } else {
              final w = (rec['imageWidth'] as num?)?.toInt() ?? 0;
              final h = (rec['imageHeight'] as num?)?.toInt() ?? 0;
              final mode = rec['captureMode']?.toString() ?? '';
              if (w > h && (mode == 'depth_ar' || mode == 'rgb_ar')) {
                rotations[p.basename(img)] = 90;
              }
            }
          }
        }
      } catch (_) {}
    }

    final files = await listCapturedImages(storagePath, limit: limit);
    return [
      for (final f in files)
        CapturedFrameThumb(
          file: f,
          rotationDegrees: rotations[p.basename(f.path)] ?? 0,
        ),
    ];
  }

  Future<CapturedFrameThumb?> findThumbnailThumb(String storagePath) async {
    final thumbs = await listCapturedFrameThumbs(storagePath, limit: 3);
    if (thumbs.isEmpty) return null;
    return thumbs[thumbs.length ~/ 2];
  }

  Future<List<File>> listCapturedImages(
    String storagePath, {
    int limit = 16,
  }) async {
    final dir = Directory(ProjectPaths.forStoragePath(storagePath).images);
    if (!await dir.exists()) return const [];
    final files = <File>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is File && entity.path.toLowerCase().endsWith('.jpg')) {
        files.add(entity);
      }
    }
    files.sort((a, b) => a.path.compareTo(b.path));
    if (files.length <= limit) return files;
    final sampled = <File>[];
    for (var i = 0; i < limit; i++) {
      final idx = (i * (files.length - 1) / (limit - 1)).round();
      sampled.add(files[idx]);
    }
    return sampled;
  }

  Future<File?> findThumbnailFile(String storagePath) async {
    final dir = Directory(ProjectPaths.forStoragePath(storagePath).images);
    if (!await dir.exists()) return null;
    final files = <File>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is File && entity.path.toLowerCase().endsWith('.jpg')) {
        files.add(entity);
      }
    }
    if (files.isEmpty) return null;
    files.sort((a, b) => a.path.compareTo(b.path));
    return files[files.length ~/ 2];
  }

  Future<DecodedFrameInput?> _decodeRecord(
    ProjectPaths paths,
    Map<String, dynamic> rec,
    CaptureMode fallbackMode,
  ) async {
    final relImage = rec['image'] as String?;
    if (relImage == null || relImage.isEmpty) return null;
    final imageFile = File(p.join(paths.root, relImage));
    if (!await imageFile.exists()) return null;

    final jpegBytes = await imageFile.readAsBytes();
    final decoded = await _decodeImageRgba(jpegBytes, targetWidth: 192);
    if (decoded == null) return null;

    final origWidth = (rec['imageWidth'] as num?)?.toInt() ?? decoded.width;
    final origHeight = (rec['imageHeight'] as num?)?.toInt() ?? decoded.height;
    final intr = rec['intrinsics'] as Map<String, dynamic>? ?? const {};
    final fx = (intr['fx'] as num?)?.toDouble() ?? origWidth * 0.866;
    final fy = (intr['fy'] as num?)?.toDouble() ?? fx;
    final cx = (intr['cx'] as num?)?.toDouble() ?? origWidth * 0.5;
    final cy = (intr['cy'] as num?)?.toDouble() ?? origHeight * 0.5;

    Float64List? pose;
    final rawPose = rec['pose'];
    if (rawPose is List && rawPose.length == 16) {
      pose = Float64List.fromList([
        for (final v in rawPose) (v as num).toDouble(),
      ]);
    }

    List<double>? orientation;
    final rawOrient = rec['orientation'];
    if (rawOrient is Map) {
      final ox = (rawOrient['x'] as num?)?.toDouble();
      final oy = (rawOrient['y'] as num?)?.toDouble();
      final oz = (rawOrient['z'] as num?)?.toDouble();
      final ow = (rawOrient['w'] as num?)?.toDouble();
      if (ox != null && oy != null && oz != null && ow != null) {
        orientation = [ox, oy, oz, ow];
      }
    }

    Uint8List? depthBytes;
    var depthWidth = 0;
    var depthHeight = 0;
    var depthRowStride = 0;
    var depthPixelStride = 2;
    final depthMeta = rec['depth'];
    if (depthMeta is Map<String, dynamic>) {
      final relDepth = depthMeta['file'] as String?;
      if (relDepth != null) {
        final depthFile = File(p.join(paths.root, relDepth));
        if (await depthFile.exists()) {
          depthBytes = await depthFile.readAsBytes();
          depthWidth = (depthMeta['width'] as num?)?.toInt() ?? 0;
          depthHeight = (depthMeta['height'] as num?)?.toInt() ?? 0;
          depthRowStride =
              (depthMeta['rowStride'] as num?)?.toInt() ?? depthWidth * 2;
          depthPixelStride = (depthMeta['pixelStride'] as num?)?.toInt() ?? 2;
        }
      }
    }

    Uint8List? confidenceBytes;
    var confWidth = 0;
    var confHeight = 0;
    var confRowStride = 0;
    var confPixelStride = 1;
    final confMeta = rec['confidence'];
    if (confMeta is Map<String, dynamic>) {
      final relConf = confMeta['file'] as String?;
      if (relConf != null) {
        final confFile = File(p.join(paths.root, relConf));
        if (await confFile.exists()) {
          confidenceBytes = await confFile.readAsBytes();
          confWidth = (confMeta['width'] as num?)?.toInt() ?? 0;
          confHeight = (confMeta['height'] as num?)?.toInt() ?? 0;
          confRowStride =
              (confMeta['rowStride'] as num?)?.toInt() ?? confWidth;
          confPixelStride = (confMeta['pixelStride'] as num?)?.toInt() ?? 1;
        }
      }
    }

    Float32List? pointCloud;
    final rawCloud = rec['pointCloud'];
    if (rawCloud is List && rawCloud.length >= 4) {
      pointCloud = Float32List.fromList([
        for (final v in rawCloud) (v as num).toDouble(),
      ]);
    }

    return DecodedFrameInput(
      index: (rec['index'] as num?)?.toInt() ?? 0,
      captureMode: CaptureMode.parse(rec['captureMode'] ?? fallbackMode.nativeValue),
      rgba: decoded.rgba,
      rgbWidth: decoded.width,
      rgbHeight: decoded.height,
      origWidth: origWidth,
      origHeight: origHeight,
      fx: fx,
      fy: fy,
      cx: cx,
      cy: cy,
      rotationDegrees: (rec['rotationDegrees'] as num?)?.toInt() ?? 0,
      pose: pose,
      orientation: orientation,
      depthBytes: depthBytes,
      depthWidth: depthWidth,
      depthHeight: depthHeight,
      depthRowStride: depthRowStride,
      depthPixelStride: depthPixelStride,
      confidenceBytes: confidenceBytes,
      confidenceWidth: confWidth,
      confidenceHeight: confHeight,
      confidenceRowStride: confRowStride,
      confidencePixelStride: confPixelStride,
      pointCloud: pointCloud,
    );
  }

  Future<_DecodedRgba?> _decodeImageRgba(
    Uint8List bytes, {
    required int targetWidth,
  }) async {
    try {
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: targetWidth,
      );
      final frameInfo = await codec.getNextFrame();
      final image = frameInfo.image;
      final byteData = await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      final width = image.width;
      final height = image.height;
      image.dispose();
      codec.dispose();
      if (byteData == null) return null;
      return _DecodedRgba(
        rgba: byteData.buffer.asUint8List(
          byteData.offsetInBytes,
          byteData.lengthInBytes,
        ),
        width: width,
        height: height,
      );
    } catch (_) {
      return null;
    }
  }

  List<Map<String, dynamic>> _subsampleRecords(
    List<Map<String, dynamic>> records, {
    required int maxFrames,
  }) {
    if (records.length <= maxFrames) return records;
    final out = <Map<String, dynamic>>[];
    for (var i = 0; i < maxFrames; i++) {
      final idx = (i * (records.length - 1) / (maxFrames - 1)).round();
      out.add(records[idx]);
    }
    return out;
  }
}

class _DecodedRgba {
  const _DecodedRgba({
    required this.rgba,
    required this.width,
    required this.height,
  });

  final Uint8List rgba;
  final int width;
  final int height;
}

final reconstructionEngineProvider = Provider<ReconstructionEngine>(
  (ref) => ReconstructionEngine(),
);

final projectModel3DProvider = FutureProvider.autoDispose
    .family<Model3D, String>((ref, projectId) async {
      final project = await ref.watch(projectByIdProvider(projectId).future);
      if (project == null) {
        return reconstructFromDecodedFrames(const [], CaptureMode.none);
      }
      return ref.watch(reconstructionEngineProvider).loadOrReconstruct(project);
    });
