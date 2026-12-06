import '../../../core/platform/scanner_models.dart';

enum ProjectStatus {
  capturing,
  captured,
  interrupted,
  failed;

  static ProjectStatus parse(Object? raw) {
    return switch (raw?.toString()) {
      'captured' => ProjectStatus.captured,
      'interrupted' => ProjectStatus.interrupted,
      'failed' => ProjectStatus.failed,
      _ => ProjectStatus.capturing,
    };
  }

  String get label => switch (this) {
    ProjectStatus.capturing => 'Capturing',
    ProjectStatus.captured => 'Captured',
    ProjectStatus.interrupted => 'Interrupted',
    ProjectStatus.failed => 'Failed',
  };

  bool get hasUsableCapture => this == ProjectStatus.captured;
}

class ScanProject {
  const ScanProject({
    required this.id,
    required this.name,
    required this.createdAt,
    required this.updatedAt,
    required this.status,
    required this.frameCount,
    required this.storagePath,
    this.captureMode = CaptureMode.depthAr,
    this.thumbnailPath,
  });

  factory ScanProject.fromMap(Map<String, Object?> map) {
    return ScanProject(
      id: map['id'] as String,
      name: map['name'] as String,
      createdAt: DateTime.fromMillisecondsSinceEpoch(map['created_at'] as int),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(map['updated_at'] as int),
      status: ProjectStatus.parse(map['status']),
      frameCount: (map['frame_count'] as num?)?.toInt() ?? 0,
      storagePath: map['storage_path'] as String,
      captureMode: CaptureMode.parse(map['capture_mode']),
      thumbnailPath: map['thumbnail_path'] as String?,
    );
  }

  final String id;
  final String name;
  final DateTime createdAt;
  final DateTime updatedAt;
  final ProjectStatus status;
  final int frameCount;
  final String storagePath;
  final CaptureMode captureMode;
  final String? thumbnailPath;

  Map<String, Object?> toMap() => {
    'id': id,
    'name': name,
    'created_at': createdAt.millisecondsSinceEpoch,
    'updated_at': updatedAt.millisecondsSinceEpoch,
    'status': status.name,
    'frame_count': frameCount,
    'storage_path': storagePath,
    'capture_mode': captureMode.nativeValue,
    'thumbnail_path': thumbnailPath,
  };
}
