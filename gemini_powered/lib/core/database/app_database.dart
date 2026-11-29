import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart' show getDatabasesPath;

import 'tables.dart';

part 'app_database.g.dart';

@DriftDatabase(tables: [Conversations, Messages])
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor]) : super(executor ?? _openConnection());

  static final AppDatabase instance = AppDatabase();

  @override
  int get schemaVersion => 3;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (Migrator m) async {
      await m.createAll();
    },
    onUpgrade: (Migrator m, int from, int to) async {
      if (from < 2) {
        await m.addColumn(conversations, conversations.userId);
        await m.addColumn(conversations, conversations.syncStatus);
        await m.addColumn(conversations, conversations.syncedAt);
        await m.addColumn(conversations, conversations.deletedAt);
        await m.addColumn(messages, messages.syncStatus);
        await m.addColumn(messages, messages.syncedAt);
        await m.addColumn(messages, messages.deletedAt);
        await m.createIndex(idxConversationsUserId);
      }
      if (from < 3) {
        // Ensure ON DELETE CASCADE fires during upgrade before discarding
        // pre-v2 unowned conversations whose owner could not be established.
        await customStatement('PRAGMA foreign_keys = ON');
        await (delete(
          conversations,
        )..where((table) => table.userId.isNull())).go();
      }
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
    },
  );
}

QueryExecutor _openConnection() {
  return driftDatabase(
    name: 'aether_ai',

    native: DriftNativeOptions(
      databasePath: () async {
        // Preserve the existing database location on mobile.
        if (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS) {
          final databaseDirectory = await getDatabasesPath();

          return p.join(databaseDirectory, 'aether_ai.db');
        }

        // Use application support storage on desktop.
        final directory = await getApplicationSupportDirectory();

        return p.join(directory.path, 'aether_ai.db');
      },
    ),

    web: DriftWebOptions(
      sqlite3Wasm: Uri.parse('sqlite3.wasm'),
      driftWorker: Uri.parse('drift_worker.dart.js'),
    ),
  );
}
