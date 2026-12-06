import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/platform/scanner_models.dart';
import '../../../core/storage/app_database.dart';
import '../../../core/storage/project_paths.dart';
import '../../viewer3d/data/reconstruction_math.dart';
import '../domain/scan_project.dart';

class ProjectRepository {
  ProjectRepository(this._database);

  final AppDatabase _database;

  Future<List<ScanProject>> list() async {
    final db = await _database.database;
    final rows = await db.query('projects', orderBy: 'updated_at DESC');
    return rows.map(ScanProject.fromMap).toList(growable: false);
  }

  Future<ScanProject?> getById(String id) async {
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

    final db = await _database.database;
    await db.insert('projects', project.toMap());
    return project;
  }

  Future<void> markCaptured(String id, int frameCount) async {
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
    final db = await _database.database;
    await db.delete('projects', where: 'id = ?', whereArgs: [id]);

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
