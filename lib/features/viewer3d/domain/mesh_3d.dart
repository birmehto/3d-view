import 'dart:math' as math;
import 'dart:typed_data';

enum ReconstructionMethod {
  metricDepthFusion,
  arcoreMultiView,
  photogrammetryEstimate,
  sampleModel;

  String get label => switch (this) {
    ReconstructionMethod.metricDepthFusion => 'Metric Depth Fusion',
    ReconstructionMethod.arcoreMultiView => 'ARCore Multi-View',
    ReconstructionMethod.photogrammetryEstimate => 'Photogrammetry Estimate',
    ReconstructionMethod.sampleModel => 'Sample 3D Object',
  };

  bool get isMetric =>
      this == ReconstructionMethod.metricDepthFusion ||
      this == ReconstructionMethod.arcoreMultiView;
}

class CameraPose3D {
  const CameraPose3D({
    required this.frameIndex,
    required this.positionX,
    required this.positionY,
    required this.positionZ,
    required this.forwardX,
    required this.forwardY,
    required this.forwardZ,
    required this.upX,
    required this.upY,
    required this.upZ,
  });

  final int frameIndex;
  final double positionX;
  final double positionY;
  final double positionZ;
  final double forwardX;
  final double forwardY;
  final double forwardZ;
  final double upX;
  final double upY;
  final double upZ;
}

/// Compact typed-array 3D point cloud + triangle mesh + camera trajectory.
class Model3D {
  Model3D({
    required this.positions,
    required this.normals,
    required this.colors,
    required this.indices,
    required this.cameras,
    required this.method,
    required this.sourceFrameCount,
  }) {
    _computeBounds();
  }

  static const int _magic = 0x53463344; // "SF3D"
  static const int _binaryVersion = 1;

  final Float32List positions;
  final Float32List normals;
  final Uint32List colors;
  final Int32List indices;
  final List<CameraPose3D> cameras;
  final ReconstructionMethod method;
  final int sourceFrameCount;

  late final double minX;
  late final double minY;
  late final double minZ;
  late final double maxX;
  late final double maxY;
  late final double maxZ;
  late final double centerX;
  late final double centerY;
  late final double centerZ;
  late final double radius;

  int get vertexCount => positions.length ~/ 3;
  int get triangleCount => indices.length ~/ 3;
  bool get hasMesh => triangleCount > 0;
  bool get isEmpty => vertexCount == 0;

  double get extentX => maxX - minX;
  double get extentY => maxY - minY;
  double get extentZ => maxZ - minZ;

  void _computeBounds() {
    if (positions.isEmpty) {
      minX = minY = minZ = 0;
      maxX = maxY = maxZ = 0;
      centerX = centerY = centerZ = 0;
      radius = 1;
      return;
    }

    var lx = double.infinity;
    var ly = double.infinity;
    var lz = double.infinity;
    var hx = -double.infinity;
    var hy = -double.infinity;
    var hz = -double.infinity;

    for (var i = 0; i < positions.length; i += 3) {
      final x = positions[i];
      final y = positions[i + 1];
      final z = positions[i + 2];
      if (x < lx) lx = x;
      if (y < ly) ly = y;
      if (z < lz) lz = z;
      if (x > hx) hx = x;
      if (y > hy) hy = y;
      if (z > hz) hz = z;
    }

    minX = lx;
    minY = ly;
    minZ = lz;
    maxX = hx;
    maxY = hy;
    maxZ = hz;
    centerX = (lx + hx) * 0.5;
    centerY = (ly + hy) * 0.5;
    centerZ = (lz + hz) * 0.5;

    final dx = hx - lx;
    final dy = hy - ly;
    final dz = hz - lz;
    final diag = math.sqrt(dx * dx + dy * dy + dz * dz);
    radius = math.max(diag * 0.5, 0.05);
  }

  /// Serializes the model to a compact binary cache (`model_3d.bin`).
  Uint8List toBinaryBytes() {
    final vCount = vertexCount;
    final tCount = triangleCount;
    final cCount = cameras.length;
    final headerBytes = 24;
    final vertexBytes = vCount * (3 * 4 + 3 * 4 + 4); // pos + norm + color
    final indexBytes = tCount * 3 * 4;
    final cameraBytes = cCount * (10 * 4);
    final total = headerBytes + vertexBytes + indexBytes + cameraBytes;

    final data = ByteData(total);
    var offset = 0;
    data.setUint32(offset, _magic, Endian.little);
    offset += 4;
    data.setUint32(offset, _binaryVersion, Endian.little);
    offset += 4;
    data.setUint32(offset, method.index, Endian.little);
    offset += 4;
    data.setUint32(offset, sourceFrameCount, Endian.little);
    offset += 4;
    data.setUint32(offset, vCount, Endian.little);
    offset += 4;
    data.setUint32(offset, tCount, Endian.little);
    offset += 4;

    // Store camera count right after index buffer; actually embed via header?
    // Wait: we know exact length from `data.lengthInBytes`, so derive cCount:
    for (var i = 0; i < positions.length; i++) {
      data.setFloat32(offset, positions[i], Endian.little);
      offset += 4;
    }
    for (var i = 0; i < normals.length; i++) {
      data.setFloat32(offset, normals[i], Endian.little);
      offset += 4;
    }
    for (var i = 0; i < colors.length; i++) {
      data.setUint32(offset, colors[i], Endian.little);
      offset += 4;
    }
    for (var i = 0; i < indices.length; i++) {
      data.setInt32(offset, indices[i], Endian.little);
      offset += 4;
    }
    for (final cam in cameras) {
      data.setInt32(offset, cam.frameIndex, Endian.little);
      offset += 4;
      data.setFloat32(offset, cam.positionX, Endian.little);
      offset += 4;
      data.setFloat32(offset, cam.positionY, Endian.little);
      offset += 4;
      data.setFloat32(offset, cam.positionZ, Endian.little);
      offset += 4;
      data.setFloat32(offset, cam.forwardX, Endian.little);
      offset += 4;
      data.setFloat32(offset, cam.forwardY, Endian.little);
      offset += 4;
      data.setFloat32(offset, cam.forwardZ, Endian.little);
      offset += 4;
      data.setFloat32(offset, cam.upX, Endian.little);
      offset += 4;
      data.setFloat32(offset, cam.upY, Endian.little);
      offset += 4;
      data.setFloat32(offset, cam.upZ, Endian.little);
      offset += 4;
    }

    return data.buffer.asUint8List();
  }

  static Model3D? fromBinaryBytes(Uint8List bytes) {
    if (bytes.lengthInBytes < 24) return null;
    final data = ByteData.sublistView(bytes);
    var offset = 0;
    final magic = data.getUint32(offset, Endian.little);
    offset += 4;
    final version = data.getUint32(offset, Endian.little);
    offset += 4;
    if (magic != _magic || version != _binaryVersion) return null;

    final methodIdx = data.getUint32(offset, Endian.little);
    offset += 4;
    final sourceFrameCount = data.getUint32(offset, Endian.little);
    offset += 4;
    final vCount = data.getUint32(offset, Endian.little);
    offset += 4;
    final tCount = data.getUint32(offset, Endian.little);
    offset += 4;

    if (methodIdx >= ReconstructionMethod.values.length) return null;
    final minExpected = 24 + vCount * 28 + tCount * 12;
    if (bytes.lengthInBytes < minExpected) return null;

    final positions = Float32List(vCount * 3);
    for (var i = 0; i < positions.length; i++) {
      positions[i] = data.getFloat32(offset, Endian.little);
      offset += 4;
    }
    final normals = Float32List(vCount * 3);
    for (var i = 0; i < normals.length; i++) {
      normals[i] = data.getFloat32(offset, Endian.little);
      offset += 4;
    }
    final colors = Uint32List(vCount);
    for (var i = 0; i < colors.length; i++) {
      colors[i] = data.getUint32(offset, Endian.little);
      offset += 4;
    }
    final indices = Int32List(tCount * 3);
    for (var i = 0; i < indices.length; i++) {
      indices[i] = data.getInt32(offset, Endian.little);
      offset += 4;
    }

    final remaining = bytes.lengthInBytes - offset;
    final cCount = remaining ~/ 40;
    final cameras = <CameraPose3D>[];
    for (var i = 0; i < cCount; i++) {
      final frameIndex = data.getInt32(offset, Endian.little);
      offset += 4;
      final px = data.getFloat32(offset, Endian.little);
      offset += 4;
      final py = data.getFloat32(offset, Endian.little);
      offset += 4;
      final pz = data.getFloat32(offset, Endian.little);
      offset += 4;
      final fx = data.getFloat32(offset, Endian.little);
      offset += 4;
      final fy = data.getFloat32(offset, Endian.little);
      offset += 4;
      final fz = data.getFloat32(offset, Endian.little);
      offset += 4;
      final ux = data.getFloat32(offset, Endian.little);
      offset += 4;
      final uy = data.getFloat32(offset, Endian.little);
      offset += 4;
      final uz = data.getFloat32(offset, Endian.little);
      offset += 4;
      cameras.add(
        CameraPose3D(
          frameIndex: frameIndex,
          positionX: px,
          positionY: py,
          positionZ: pz,
          forwardX: fx,
          forwardY: fy,
          forwardZ: fz,
          upX: ux,
          upY: uy,
          upZ: uz,
        ),
      );
    }

    return Model3D(
      positions: positions,
      normals: normals,
      colors: colors,
      indices: indices,
      cameras: cameras,
      method: ReconstructionMethod.values[methodIdx],
      sourceFrameCount: sourceFrameCount,
    );
  }

  /// Exports a standard ASCII PLY file compatible with Blender / MeshLab.
  String toPlyString() {
    final buf = StringBuffer()
      ..writeln('ply')
      ..writeln('format ascii 1.0')
      ..writeln('comment Generated by ScanForge (${method.label})')
      ..writeln('element vertex $vertexCount')
      ..writeln('property float x')
      ..writeln('property float y')
      ..writeln('property float z')
      ..writeln('property float nx')
      ..writeln('property float ny')
      ..writeln('property float nz')
      ..writeln('property uchar red')
      ..writeln('property uchar green')
      ..writeln('property uchar blue');
    if (triangleCount > 0) {
      buf
        ..writeln('element face $triangleCount')
        ..writeln('property list uchar int vertex_indices');
    }
    buf.writeln('end_header');

    for (var i = 0; i < vertexCount; i++) {
      final p = i * 3;
      final argb = colors[i];
      final r = (argb >> 16) & 0xFF;
      final g = (argb >> 8) & 0xFF;
      final b = argb & 0xFF;
      buf.writeln(
        '${positions[p].toStringAsFixed(5)} '
        '${positions[p + 1].toStringAsFixed(5)} '
        '${positions[p + 2].toStringAsFixed(5)} '
        '${normals[p].toStringAsFixed(4)} '
        '${normals[p + 1].toStringAsFixed(4)} '
        '${normals[p + 2].toStringAsFixed(4)} '
        '$r $g $b',
      );
    }

    for (var i = 0; i < indices.length; i += 3) {
      buf.writeln('3 ${indices[i]} ${indices[i + 1]} ${indices[i + 2]}');
    }
    return buf.toString();
  }

  /// Exports a Wavefront OBJ file with per-vertex RGB extension.
  String toObjString() {
    final buf = StringBuffer()
      ..writeln('# Generated by ScanForge (${method.label})')
      ..writeln('# Vertices: $vertexCount, Faces: $triangleCount');
    for (var i = 0; i < vertexCount; i++) {
      final p = i * 3;
      final argb = colors[i];
      final r = ((argb >> 16) & 0xFF) / 255.0;
      final g = ((argb >> 8) & 0xFF) / 255.0;
      final b = (argb & 0xFF) / 255.0;
      buf.writeln(
        'v ${positions[p].toStringAsFixed(5)} '
        '${positions[p + 1].toStringAsFixed(5)} '
        '${positions[p + 2].toStringAsFixed(5)} '
        '${r.toStringAsFixed(4)} ${g.toStringAsFixed(4)} ${b.toStringAsFixed(4)}',
      );
    }
    for (var i = 0; i < vertexCount; i++) {
      final p = i * 3;
      buf.writeln(
        'vn ${normals[p].toStringAsFixed(4)} '
        '${normals[p + 1].toStringAsFixed(4)} '
        '${normals[p + 2].toStringAsFixed(4)}',
      );
    }
    for (var i = 0; i < indices.length; i += 3) {
      final a = indices[i] + 1;
      final b = indices[i + 1] + 1;
      final c = indices[i + 2] + 1;
      buf.writeln('f $a//$a $b//$b $c//$c');
    }
    return buf.toString();
  }
}
