import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

part 'converter.dart';
part 'generated/database.g.dart';
part 'profiles.dart';
part 'table_ext.dart';

@DriftDatabase(tables: [Profiles], daos: [ProfilesDao])
class Database extends _$Database {
  Database([QueryExecutor? executor])
    : _filePath = executor == null ? _appDatabasePath : null,
      super(executor ?? _openConnection());

  @visibleForTesting
  Database.onFile(File file)
    : _filePath = (() async => file.path),
      super(_openFile(file));

  final Future<String> Function()? _filePath;
  Future<String?>? _resolvedPath;

  static Future<String> _appDatabasePath() => appPath.databasePath;

  @override
  int get schemaVersion => 1;

  static QueryExecutor _openFile(File file) {
    return NativeDatabase.createInBackground(
      file,
      setup: (raw) {
        raw.execute('PRAGMA journal_mode = WAL');
        raw.execute('PRAGMA busy_timeout = 5000');
      },
    );
  }

  static LazyDatabase _openConnection() {
    return LazyDatabase(() async {
      final databaseFile = File(await appPath.databasePath);
      return _openFile(databaseFile);
    });
  }

  Future<T> readApart<T>(Future<T> Function(Database db) read) async {
    final filePath = _filePath;
    if (filePath == null) {
      return read(this);
    }
    final path = await (_resolvedPath ??= _resolvePath(filePath));
    if (path == null) {
      return read(this);
    }
    return Isolate.run(() => _readFile(path, read));
  }

  Future<String?> _resolvePath(Future<String> Function() filePath) async {
    await doWhenOpened((_) {});
    return filePath();
  }

  @override
  MigrationStrategy get migration {
    return MigrationStrategy(onCreate: (m) => m.createAll());
  }

  Future<void> clearAll() async {
    await delete(profiles).go();
  }
}

Future<T> _readFile<T>(
  String path,
  Future<T> Function(Database db) read,
) async {
  final db = Database(
    NativeDatabase(
      File(path),
      setup: (raw) {
        raw.execute('PRAGMA query_only = ON');
        raw.execute('PRAGMA busy_timeout = 5000');
      },
    ),
  );
  try {
    return await read(db);
  } finally {
    await db.close();
  }
}

Database database = Database();
