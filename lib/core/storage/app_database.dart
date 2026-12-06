import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// SQLite is used only for project metadata. Frames and depth maps live in the
/// project directory (see ProjectPaths).
class AppDatabase {
  Database? _database;

  Future<Database> get database async => _database ??= await _open();

  Future<Database> _open() async {
    final databasePath = p.join(await getDatabasesPath(), 'scanforge.db');
    final database = await openDatabase(
      databasePath,
      version: 2,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE projects(
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            status TEXT NOT NULL,
            frame_count INTEGER NOT NULL DEFAULT 0,
            storage_path TEXT NOT NULL,
            capture_mode TEXT NOT NULL DEFAULT 'depth_ar',
            thumbnail_path TEXT
          )
        ''');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute(
            "ALTER TABLE projects ADD COLUMN capture_mode TEXT NOT NULL "
            "DEFAULT 'depth_ar'",
          );
        }
      },
    );

    // A process that dies mid-scan leaves status=capturing. On the next app
    // start the assets are kept but the project is clearly marked interrupted.
    await database.update(
      'projects',
      {
        'status': 'interrupted',
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'status = ?',
      whereArgs: ['capturing'],
    );

    return database;
  }
}

final appDatabaseProvider = Provider<AppDatabase>((ref) => AppDatabase());
