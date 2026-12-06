import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dd/app/app.dart';
import 'package:dd/app/router.dart';
import 'package:dd/core/platform/scanner_bridge.dart';
import 'package:dd/core/platform/scanner_models.dart';
import 'package:dd/core/storage/app_database.dart';
import 'package:dd/core/storage/project_paths.dart';
import 'package:dd/features/guide/presentation/how_to_use_screen.dart';
import 'package:dd/features/projects/data/project_repository.dart';
import 'package:dd/features/projects/domain/scan_project.dart';
import 'package:dd/features/viewer3d/data/reconstruction_engine.dart';
import 'package:dd/features/viewer3d/data/reconstruction_math.dart';
import 'package:dd/features/viewer3d/domain/mesh_3d.dart';
import 'package:dd/features/viewer3d/presentation/model_3d_screen.dart';
import 'package:dd/features/viewer3d/presentation/widgets/model_3d_viewport.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _InMemoryProjectRepository extends ProjectRepository {
  _InMemoryProjectRepository(this.rootDir) : super(AppDatabase());

  final Directory rootDir;
  final List<ScanProject> _items = [];

  @override
  Future<List<ScanProject>> list() async => List.unmodifiable(_items);

  @override
  Future<ScanProject?> getById(String id) async {
    for (final item in _items) {
      if (item.id == id) return item;
    }
    return null;
  }

  @override
  Future<ScanProject> create(String name, CaptureMode captureMode) async {
    final now = DateTime.now();
    final id = 'scan_${_items.length + 1}_${now.microsecondsSinceEpoch}';
    final dir = Directory('${rootDir.path}/$id');
    Directory('${dir.path}/images').createSync(recursive: true);
    Directory('${dir.path}/depth').createSync(recursive: true);
    final project = ScanProject(
      id: id,
      name: name.trim().isEmpty ? 'Untitled scan' : name.trim(),
      createdAt: now,
      updatedAt: now,
      status: ProjectStatus.capturing,
      frameCount: 0,
      storagePath: dir.path,
      captureMode: captureMode,
    );
    _items.insert(0, project);
    return project;
  }

  @override
  Future<ScanProject> createSample() async {
    final now = DateTime.now();
    final id = 'sample_${_items.length + 1}_${now.microsecondsSinceEpoch}';
    final dir = Directory('${rootDir.path}/$id');
    dir.createSync(recursive: true);
    final paths = ProjectPaths(dir.path);
    final sample = buildSampleModel3D();
    File(paths.model3dCache).writeAsBytesSync(sample.toBinaryBytes());
    File(paths.metadata).writeAsStringSync(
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
      storagePath: dir.path,
      captureMode: CaptureMode.depthAr,
    );
    _items.insert(0, project);
    return project;
  }

  @override
  Future<void> markCaptured(String id, int frameCount) async {
    for (var i = 0; i < _items.length; i++) {
      if (_items[i].id == id) {
        final old = _items[i];
        _items[i] = ScanProject(
          id: old.id,
          name: old.name,
          createdAt: old.createdAt,
          updatedAt: DateTime.now(),
          status: ProjectStatus.captured,
          frameCount: frameCount,
          storagePath: old.storagePath,
          captureMode: old.captureMode,
        );
      }
    }
  }

  @override
  Future<void> updateCaptureMode(String id, CaptureMode mode) async {
    for (var i = 0; i < _items.length; i++) {
      if (_items[i].id == id) {
        final old = _items[i];
        _items[i] = ScanProject(
          id: old.id,
          name: old.name,
          createdAt: old.createdAt,
          updatedAt: DateTime.now(),
          status: old.status,
          frameCount: old.frameCount,
          storagePath: old.storagePath,
          captureMode: mode,
        );
      }
    }
  }

  @override
  Future<void> delete(String id) async {
    _items.removeWhere((p) => p.id == id);
  }
}

class _FakeReconstructionEngine extends ReconstructionEngine {
  final Model3D _sample = buildSampleModel3D();

  @override
  Future<Model3D> loadOrReconstruct(
    ScanProject project, {
    bool forceRebuild = false,
  }) async {
    return _sample;
  }

  @override
  Future<String> exportPly(ScanProject project, Model3D model) async {
    final path = ProjectPaths(project.storagePath).plyExport;
    File(path).writeAsStringSync(model.toPlyString());
    return path;
  }

  @override
  Future<String> exportObj(ScanProject project, Model3D model) async {
    final path = ProjectPaths(project.storagePath).objExport;
    File(path).writeAsStringSync(model.toObjString());
    return path;
  }

  @override
  Future<List<File>> listCapturedImages(
    String storagePath, {
    int limit = 16,
  }) async => const [];

  @override
  Future<File?> findThumbnailFile(String storagePath) async => null;
}

class _FakeScannerBridge extends ScannerBridge {
  _FakeScannerBridge({this.failArCoreOnce = false});

  final bool failArCoreOnce;
  final _events = StreamController<ScannerEvent>.broadcast();
  CaptureMode? initializedMode;

  @override
  Stream<ScannerEvent> get events => _events.stream;

  @override
  Future<ScannerCapabilities> checkCapabilities() async {
    return const ScannerCapabilities(
      arcoreStatus: ArCoreStatus.installed,
      arcoreAvailable: true,
      arcoreInstalled: true,
      arcoreSessionUsable: true,
      depthSupported: true,
      depthProbeError: null,
      captureMode: CaptureMode.depthAr,
      availableModes: [
        CaptureMode.depthAr,
        CaptureMode.rgbAr,
        CaptureMode.rgbCamera,
      ],
      cameraPermissionGranted: true,
      cameraPresent: true,
      hasBackCamera: true,
      hasFrontCamera: true,
      totalMemoryMb: 4096,
      availableMemoryMb: 2048,
      lowRamDevice: false,
      memorySufficient: true,
      requiredMemoryMb: 2560,
      deviceModel: 'Test Phone',
      androidSdk: 34,
      arcoreVersion: '1.57.0',
    );
  }

  @override
  Future<void> initialize(CaptureMode mode) async {
    if (failArCoreOnce && mode.usesArCore) {
      throw const ScannerException(
        'arcore_initialize_failed',
        'Simulated ARCore failure on this device.',
      );
    }
    initializedMode = mode;
  }

  @override
  Future<ScanProgress> startScan({
    required String projectDirectory,
    required String projectId,
    required String projectName,
    int captureIntervalMs = 500,
  }) async {
    _events.add(
      const TrackingEvent(
        state: 'TRACKING',
        reason: 'NONE',
        depthAvailable: false,
        timestampMs: 1000,
      ),
    );
    const progress = ScanProgress(
      isActive: true,
      frameCount: 5,
      bytesWritten: 20480,
      elapsedMs: 2500,
    );
    _events.add(const CaptureEvent(progress));
    return progress;
  }

  @override
  Future<ScanProgress> pauseScan() async =>
      const ScanProgress(isActive: false, frameCount: 5);

  @override
  Future<ScanProgress> resumeScan() async =>
      const ScanProgress(isActive: true, frameCount: 6);

  @override
  Future<ScanSummary> finishScan() async {
    return const ScanSummary(
      status: 'captured',
      frameCount: 6,
      droppedFrames: 0,
      depthUnavailableFrames: 0,
      durationMs: 3000,
      bytesWritten: 24576,
    );
  }

  @override
  Future<ScanSummary> stopScan() async => finishScan();

  @override
  Future<void> disposeSession() async {}

  void dispose() {
    _events.close();
  }
}

Future<Uint8List> _createValidPng(int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = const Color(0xFF5EEAD4),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  late Directory tempDir;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          SystemChannels.platform_views,
          (call) async => null,
        );
    tempDir = await Directory.systemTemp.createTemp('scanforge_app_test_');
    appRouter.go('/');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  testWidgets(
    'Full app flow: sample 3D scan -> details 3D preview -> PLY/OBJ export -> full-screen 3D viewer',
    (tester) async {
      final repo = _InMemoryProjectRepository(tempDir);
      final bridge = _FakeScannerBridge();
      final engine = _FakeReconstructionEngine();
      addTearDown(bridge.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            projectRepositoryProvider.overrideWithValue(repo),
            scannerBridgeProvider.overrideWithValue(bridge),
            reconstructionEngineProvider.overrideWithValue(engine),
          ],
          child: const ScannerApp(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Scan your first object'), findsOneWidget);
      expect(find.text('Try sample 3D scan'), findsOneWidget);

      await tester.tap(find.text('Try sample 3D scan'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('Sample Sculpture 3D'), findsAtLeastNWidgets(1));
      expect(find.text('3D VIEW'), findsOneWidget);
      expect(find.byType(Model3DViewport), findsOneWidget);
      expect(find.text('Open Full 3D Viewer'), findsOneWidget);

      // Export .PLY and .OBJ files onto disk
      final plyFinder = find.text('Export .PLY');
      await tester.scrollUntilVisible(
        plyFinder,
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();
      await tester.tap(plyFinder);
      await tester.pump(const Duration(milliseconds: 100));
      final createdProject = (await repo.list()).single;
      final plyFile = File(ProjectPaths(createdProject.storagePath).plyExport);
      expect(plyFile.existsSync(), isTrue);
      expect(plyFile.readAsStringSync(), contains('end_header'));

      await tester.tap(find.text('Export .OBJ'));
      await tester.pump(const Duration(milliseconds: 100));
      final objFile = File(ProjectPaths(createdProject.storagePath).objExport);
      expect(objFile.existsSync(), isTrue);
      expect(objFile.readAsStringSync(), contains('v '));

      // Open full-screen 3D Viewer
      final open3DFinder = find.text('Open Full 3D Viewer');
      await tester.ensureVisible(open3DFinder);
      await tester.pump();
      await tester.tap(open3DFinder);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(Model3DScreen), findsOneWidget);
      expect(find.text('Mesh'), findsOneWidget);
      expect(find.text('Points'), findsOneWidget);
      expect(find.text('Wireframe'), findsOneWidget);

      await tester.tap(find.text('Points'));
      await tester.pump();
      expect(find.text('Point size'), findsOneWidget);

      await tester.tap(find.text('Wireframe'));
      await tester.pump();

      await tester.drag(
        find.descendant(
          of: find.byType(Model3DScreen),
          matching: find.byType(Model3DViewport),
        ),
        const Offset(40, 20),
      );
      await tester.pump(const Duration(milliseconds: 150));
    },
  );

  testWidgets(
    'Setup -> ScanScreen ARCore failure -> Use standard camera fallback -> Finish scan',
    (tester) async {
      final repo = _InMemoryProjectRepository(tempDir);
      final bridge = _FakeScannerBridge(failArCoreOnce: true);
      final engine = _FakeReconstructionEngine();
      addTearDown(bridge.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            projectRepositoryProvider.overrideWithValue(repo),
            scannerBridgeProvider.overrideWithValue(bridge),
            reconstructionEngineProvider.overrideWithValue(engine),
          ],
          child: const ScannerApp(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('New scan'));
      await tester.pumpAndSettle();

      expect(find.text('Test Phone'), findsOneWidget);
      final startFinder = find.text('Start scanning');
      await tester.scrollUntilVisible(
        startFinder,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(startFinder);
      await tester.pumpAndSettle();

      expect(find.text('Scanning could not start'), findsOneWidget);
      expect(find.text('Use standard camera'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Use standard camera'));
      await tester.pumpAndSettle();

      expect(bridge.initializedMode, CaptureMode.rgbCamera);
      expect(find.text('Pause'), findsOneWidget);
      expect(find.text('Finish'), findsOneWidget);

      await tester.tap(find.text('Pause'));
      await tester.pumpAndSettle();
      expect(find.text('Resume'), findsOneWidget);

      await tester.tap(find.text('Resume'));
      await tester.pumpAndSettle();
      expect(find.text('Pause'), findsOneWidget);

      await tester.tap(find.text('Finish'));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      final saved = (await repo.list()).single;
      expect(saved.status, ProjectStatus.captured);
      expect(saved.captureMode, CaptureMode.rgbCamera);
      expect(saved.frameCount, 6);
      expect(find.byType(Model3DViewport), findsOneWidget);

      // Pressing system back from ProjectDetailsScreen navigates to Home instead of closing
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('YOUR SCANS'), findsOneWidget);
    },
  );

  testWidgets(
    'How to use screen opens from Home and system back returns to Home',
    (tester) async {
      final repo = _InMemoryProjectRepository(tempDir);
      final bridge = _FakeScannerBridge();
      addTearDown(bridge.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            projectRepositoryProvider.overrideWithValue(repo),
            scannerBridgeProvider.overrideWithValue(bridge),
          ],
          child: const ScannerApp(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('How to use'));
      await tester.pumpAndSettle();

      expect(find.byType(HowToUseScreen), findsOneWidget);
      expect(find.text('STEP-BY-STEP GUIDE'), findsOneWidget);
      expect(find.text('CAPTURE MODES'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(find.text('Scan your first object'), findsOneWidget);
    },
  );

  testWidgets(
    'ReconstructionEngine caches model_3d.bin and reconstructs from frames.jsonl on disk',
    (tester) async {
      final model = await tester.runAsync(() async {
        final dir = Directory('${tempDir.path}/disk_scan');
        await Directory('${dir.path}/images').create(recursive: true);
        await Directory('${dir.path}/depth').create(recursive: true);
        final paths = ProjectPaths(dir.path);

        final pngBytes = await _createValidPng(16, 12);
        await File('${paths.images}/frame_000001.jpg').writeAsBytes(pngBytes);

        final depth = ByteData(16 * 12 * 2);
        for (var i = 0; i < 16 * 12; i++) {
          depth.setUint16(i * 2, 1000, Endian.little);
        }
        await File(
          '${paths.depth}/frame_000001.bin',
        ).writeAsBytes(depth.buffer.asUint8List());

        await File(paths.framesIndex).writeAsString(
          '${jsonEncode({
            'index': 1,
            'captureMode': 'depth_ar',
            'image': 'images/frame_000001.jpg',
            'imageWidth': 16,
            'imageHeight': 12,
            'pose': [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1],
            'intrinsics': {'fx': 16.0, 'fy': 16.0, 'cx': 8.0, 'cy': 6.0, 'width': 16, 'height': 12},
            'depthAvailable': true,
            'depth': {'file': 'depth/frame_000001.bin', 'width': 16, 'height': 12, 'rowStride': 32, 'pixelStride': 2},
          })}\n',
        );

        final project = ScanProject(
          id: 'disk_scan',
          name: 'Disk Scan',
          createdAt: DateTime.now(),
          updatedAt: DateTime.now(),
          status: ProjectStatus.captured,
          frameCount: 1,
          storagePath: dir.path,
          captureMode: CaptureMode.depthAr,
        );

        final engine = ReconstructionEngine();
        final built = await engine.loadOrReconstruct(project);
        expect(built.method, ReconstructionMethod.metricDepthFusion);
        expect(built.vertexCount, greaterThan(50));
        expect(built.triangleCount, greaterThan(20));
        expect(await File(paths.model3dCache).exists(), isTrue);

        final cached = await engine.loadCached(dir.path);
        expect(cached, isNotNull);
        expect(cached!.vertexCount, built.vertexCount);
        return built;
      });
      expect(model, isNotNull);
    },
  );
}
