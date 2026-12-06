import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Filesystem layout for one scan.
///
/// `projects/<id>/`
///   metadata.json        written by the native capture engine
///   frames.jsonl         one line per captured frame (pose, intrinsics, depth)
///   images/frame_NNNNNN.jpg
///   depth/frame_NNNNNN.bin
///   depth/frame_NNNNNN.confidence.bin   (only when ARCore exposes it)
///
/// SQLite stores only searchable metadata; pixels and depth stay on disk and
/// are read one frame at a time by later reconstruction stages.
class ProjectPaths {
  const ProjectPaths(this.root);

  final String root;

  String get images => p.join(root, 'images');
  String get depth => p.join(root, 'depth');
  String get framesIndex => p.join(root, 'frames.jsonl');
  String get metadata => p.join(root, 'metadata.json');
  String get model3dCache => p.join(root, 'model_3d.bin');
  String get plyExport => p.join(root, 'model.ply');
  String get objExport => p.join(root, 'model.obj');

  static Future<ProjectPaths> create(String projectId) async {
    final documents = await getApplicationDocumentsDirectory();
    final paths = ProjectPaths(p.join(documents.path, 'projects', projectId));
    await Directory(paths.images).create(recursive: true);
    await Directory(paths.depth).create(recursive: true);
    return paths;
  }

  static ProjectPaths forStoragePath(String storagePath) =>
      ProjectPaths(storagePath);

  Future<int> sizeBytes() async {
    final directory = Directory(root);
    if (!await directory.exists()) return 0;

    var total = 0;
    await for (final entity in directory.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is File) {
        total += await entity.length();
      }
    }
    return total;
  }

  Future<void> delete() async {
    final directory = Directory(root);
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }
}
