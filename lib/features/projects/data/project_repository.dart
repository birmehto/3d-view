import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../core/platform/scanner_models.dart';
import '../../../core/storage/app_database.dart';
import '../../../core/storage/project_paths.dart';
import '../../viewer3d/data/reconstruction_math.dart';
import '../domain/scan_project.dart';

class ProjectRepository {
  ProjectRepository(this._database);

  final AppDatabase _database;
  bool _recoveredInterrupted = false;

  static bool get _useSqflite =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.macOS);

  Future<File> _indexFile() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'projects'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return File(p.join(dir.path, 'projects_index.json'));
  }

  Future<List<ScanProject>> _readJsonIndex() async {
    final file = await _indexFile();
    if (!await file.exists()) return [];
    try {
      final raw = jsonDecode(await file.readAsString());
      if (raw is! List) return [];
      var changed = false;
      final items = <ScanProject>[];
      for (final entry in raw) {
        if (entry is Map) {
          var proj = ScanProject.fromMap(Map<String, Object?>.from(entry));
          if (!_recoveredInterrupted && proj.status == ProjectStatus.capturing) {
            proj = ScanProject(
              id: proj.id,
              name: proj.name,
              createdAt: proj.createdAt,
              updatedAt: DateTime.now(),
              status: ProjectStatus.interrupted,
              frameCount: proj.frameCount,
              storagePath: proj.storagePath,
              captureMode: proj.captureMode,
              thumbnailPath: proj.thumbnailPath,
            );
            changed = true;
          }
          items.add(proj);
        }
      }
      _recoveredInterrupted = true;
      items.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      if (changed) await _writeJsonIndex(items);
      return items;
    } catch (_) {
      return [];
    }
  }

  Future<void> _writeJsonIndex(List<ScanProject> items) async {
    final file = await _indexFile();
    await file.writeAsString(
      jsonEncode([for (final p in items) p.toMap()]),
    );
  }

  Future<List<ScanProject>> list() async {
    if (!_useSqflite) return _readJsonIndex();
    final db = await _database.database;
    final rows = await db.query('projects', orderBy: 'updated_at DESC');
    return rows.map(ScanProject.fromMap).toList(growable: false);
  }

  Future<ScanProject?> getById(String id) async {
    if (!_useSqflite) {
      final items = await _readJsonIndex();
      for (final item in items) {
        if (item.id == id) return item;
      }
      return null;
    }
    final db = await _database.database;
    final rows = await db.query(
      'projects',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : ScanProject.fromMap(rows.first);
  }

  Future<ScanProject> create(String name, CaptureMode captureMode) async {
    final now = DateTime.now();
    final id = 'scan_${now.microsecondsSinceEpoch}';
    final paths = await ProjectPaths.create(id);
    final project = ScanProject(
      id: id,
      name: name.trim().isEmpty ? 'Untitled scan' : name.trim(),
      createdAt: now,
      updatedAt: now,
      status: ProjectStatus.capturing,
      frameCount: 0,
      storagePath: paths.root,
      captureMode: captureMode,
    );

    if (!_useSqflite) {
      final items = await _readJsonIndex();
      await _writeJsonIndex([project, ...items]);
      return project;
    }
    final db = await _database.database;
    await db.insert('projects', project.toMap());
    return project;
  }

  /// Creates an explicit sample 3D scan project so users on any device
  /// (including desktops or camera-less devices) can inspect the 3D viewer.
  Future<ScanProject> createSample() async {
    final now = DateTime.now();
    final id = 'sample_${now.microsecondsSinceEpoch}';
    final paths = await ProjectPaths.create(id);
    final sample = buildSampleModel3D();
    await File(paths.model3dCache).writeAsBytes(sample.toBinaryBytes());
    await File(paths.metadata).writeAsString(
      jsonEncode({
        'schemaVersion': 1,
        'projectId': id,
        'name': 'Sample Sculpture 3D',
        'status': 'captured',
        'captureMode': CaptureMode.depthAr.nativeValue,
        'frameCount': sample.sourceFrameCount,
        'isSample': true,
      }),
    );

    final project = ScanProject(
      id: id,
      name: 'Sample Sculpture 3D',
      createdAt: now,
      updatedAt: now,
      status: ProjectStatus.captured,
      frameCount: sample.sourceFrameCount,
      storagePath: paths.root,
      captureMode: CaptureMode.depthAr,
    );

    if (!_useSqflite) {
      final items = await _readJsonIndex();
      await _writeJsonIndex([project, ...items]);
      return project;
    }
    final db = await _database.database;
    await db.insert('projects', project.toMap());
    return project;
  }

  Future<void> markCaptured(String id, int frameCount) async {
    if (!_useSqflite) {
      final items = await _readJsonIndex();
      final updated = [
        for (final item in items)
          if (item.id == id)
            ScanProject(
              id: item.id,
              name: item.name,
              createdAt: item.createdAt,
              updatedAt: DateTime.now(),
              status: ProjectStatus.captured,
              frameCount: frameCount,
              storagePath: item.storagePath,
              captureMode: item.captureMode,
              thumbnailPath: item.thumbnailPath,
            )
          else
            item,
      ];
      await _writeJsonIndex(updated);
      return;
    }
    final db = await _database.database;
    await db.update(
      'projects',
      {
        'status': ProjectStatus.captured.name,
        'frame_count': frameCount,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> markFailed(String id, {int frameCount = 0}) async {
    if (!_useSqflite) {
      final items = await _readJsonIndex();
      final updated = [
        for (final item in items)
          if (item.id == id)
            ScanProject(
              id: item.id,
              name: item.name,
              createdAt: item.createdAt,
              updatedAt: DateTime.now(),
              status: ProjectStatus.failed,
              frameCount: frameCount,
              storagePath: item.storagePath,
              captureMode: item.captureMode,
              thumbnailPath: item.thumbnailPath,
            )
          else
            item,
      ];
      await _writeJsonIndex(updated);
      return;
    }
    final db = await _database.database;
    await db.update(
      'projects',
      {
        'status': ProjectStatus.failed.name,
        'frame_count': frameCount,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> updateCaptureMode(String id, CaptureMode mode) async {
    if (!_useSqflite) {
      final items = await _readJsonIndex();
      final updated = [
        for (final item in items)
          if (item.id == id)
            ScanProject(
              id: item.id,
              name: item.name,
              createdAt: item.createdAt,
              updatedAt: DateTime.now(),
              status: item.status,
              frameCount: item.frameCount,
              storagePath: item.storagePath,
              captureMode: mode,
              thumbnailPath: item.thumbnailPath,
            )
          else
            item,
      ];
      await _writeJsonIndex(updated);
      return;
    }
    final db = await _database.database;
    await db.update(
      'projects',
      {
        'capture_mode': mode.nativeValue,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> delete(String id) async {
    final project = await getById(id);
    if (!_useSqflite) {
      final items = await _readJsonIndex();
      await _writeJsonIndex(items.where((item) => item.id != id).toList());
    } else {
      final db = await _database.database;
      await db.delete('projects', where: 'id = ?', whereArgs: [id]);
    }

    if (project != null) {
      // The row is authoritative. If a directory cannot be removed, an orphan
      // stays on disk rather than leaving a project that cannot be deleted.
      try {
        await ProjectPaths.forStoragePath(project.storagePath).delete();
      } catch (_) {
        // Best effort; storage can be cleaned by the OS.
      }
    }
  }

  Future<int> storageSize(ScanProject project) =>
      ProjectPaths.forStoragePath(project.storagePath).sizeBytes();
}

final projectRepositoryProvider = Provider<ProjectRepository>(
  (ref) => ProjectRepository(ref.watch(appDatabaseProvider)),
);
