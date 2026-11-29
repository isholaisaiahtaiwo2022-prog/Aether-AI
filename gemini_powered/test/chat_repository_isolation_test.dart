import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:testing/core/database/app_database.dart';
import 'package:testing/features/chat/data/repositories/chat_repository.dart';
import 'package:testing/features/chat/domain/models/chat_conversation.dart';
import 'package:testing/features/chat/domain/models/chat_message.dart';

class _LegacyV1Database extends GeneratedDatabase {
  _LegacyV1Database(super.executor);

  @override
  int get schemaVersion => 1;

  @override
  Iterable<TableInfo<Table, Object?>> get allTables => const [];

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (Migrator m) async {
      await customStatement('''
        CREATE TABLE conversations (
          id TEXT NOT NULL PRIMARY KEY,
          title TEXT NOT NULL,
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL
        )
      ''');

      await customStatement('''
        CREATE TABLE messages (
          id TEXT NOT NULL PRIMARY KEY,
          conversation_id TEXT NOT NULL REFERENCES conversations (id) ON DELETE CASCADE,
          content TEXT NOT NULL,
          role TEXT NOT NULL,
          created_at TEXT NOT NULL,
          status TEXT NOT NULL
        )
      ''');

      await customStatement('''
        CREATE INDEX idx_messages_conversation_id ON messages (conversation_id)
      ''');
    },
  );
}

class _LegacyV2Database extends GeneratedDatabase {
  _LegacyV2Database(super.executor);

  @override
  int get schemaVersion => 2;

  @override
  Iterable<TableInfo<Table, Object?>> get allTables => const [];

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (Migrator m) async {
      await customStatement('''
        CREATE TABLE conversations (
          id TEXT NOT NULL PRIMARY KEY,
          user_id TEXT NULL,
          title TEXT NOT NULL,
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL,
          sync_status TEXT NOT NULL DEFAULT 'pending',
          synced_at TEXT NULL,
          deleted_at TEXT NULL
        )
      ''');

      await customStatement('''
        CREATE TABLE messages (
          id TEXT NOT NULL PRIMARY KEY,
          conversation_id TEXT NOT NULL REFERENCES conversations (id) ON DELETE CASCADE,
          content TEXT NOT NULL,
          role TEXT NOT NULL,
          created_at TEXT NOT NULL,
          status TEXT NOT NULL,
          sync_status TEXT NOT NULL DEFAULT 'pending',
          synced_at TEXT NULL,
          deleted_at TEXT NULL
        )
      ''');

      await customStatement('''
        CREATE INDEX idx_conversations_user_id ON conversations (user_id)
      ''');
      await customStatement('''
        CREATE INDEX idx_messages_conversation_id ON messages (conversation_id)
      ''');
    },
  );
}

void main() {
  group('ChatRepository local user isolation', () {
    late AppDatabase database;
    late String? activeUserId;
    late ChatRepository repository;

    setUp(() {
      database = AppDatabase(NativeDatabase.memory());
      activeUserId = 'user-a';
      repository = ChatRepository(
        appDatabase: database,
        currentUserIdProvider: () => activeUserId,
      );
    });

    tearDown(() async {
      await database.close();
    });

    test('User A can access their own conversations and messages', () async {
      final createdAt = DateTime.utc(2026, 11, 28, 4, 0, 0);
      final conv = ChatConversation(
        id: 'conv-a-1',
        title: 'User A chat',
        createdAt: createdAt,
        updatedAt: createdAt,
      );
      final msg = ChatMessage(
        id: 'msg-a-1',
        content: 'Hello from User A',
        role: MessageRole.user,
        createdAt: createdAt.add(const Duration(seconds: 5)),
        status: MessageStatus.sent,
      );

      await repository.createConversation(conv);
      await repository.saveMessage(conv.id, msg);

      final conversations = await repository.getConversations();
      expect(conversations, hasLength(1));
      expect(conversations.first.id, 'conv-a-1');
      expect(conversations.first.userId, 'user-a');
      expect(conversations.first.title, 'User A chat');

      final fetched = await repository.getConversation('conv-a-1');
      expect(fetched, isNotNull);
      expect(fetched!.userId, 'user-a');

      final messages = await repository.getMessages('conv-a-1');
      expect(messages, hasLength(1));
      expect(messages.first.id, 'msg-a-1');
      expect(messages.first.content, 'Hello from User A');
    });

    test(
      'User B cannot read, modify, or delete User A conversations or messages',
      () async {
        final now = DateTime.utc(2026, 11, 28, 4, 10, 0);
        final convA = ChatConversation(
          id: 'conv-a-1',
          title: 'Private User A chat',
          createdAt: now,
          updatedAt: now,
        );
        final msgA = ChatMessage(
          id: 'msg-a-1',
          content: 'Secret A',
          role: MessageRole.user,
          createdAt: now.add(const Duration(seconds: 1)),
          status: MessageStatus.sent,
        );

        await repository.createConversation(convA);
        await repository.saveMessage(convA.id, msgA);

        // Switch active account to User B.
        activeUserId = 'user-b';

        expect(await repository.getConversations(), isEmpty);
        expect(await repository.getConversation(convA.id), isNull);
        expect(await repository.getMessages(convA.id), isEmpty);

        // Attempt to overwrite User A's conversation ID.
        await expectLater(
          () => repository.createConversation(
            ChatConversation(
              id: convA.id,
              title: 'Hijacked',
              createdAt: now,
              updatedAt: now,
            ),
          ),
          throwsStateError,
        );

        // Attempt to append or overwrite a message in User A's conversation.
        await expectLater(
          () => repository.saveMessage(
            convA.id,
            ChatMessage(
              id: 'msg-b-inject',
              content: 'Injected',
              role: MessageRole.user,
              createdAt: now,
              status: MessageStatus.sent,
            ),
          ),
          throwsStateError,
        );

        // Attempt to delete User A's conversation.
        await expectLater(
          () => repository.deleteConversation(convA.id),
          throwsStateError,
        );

        // Switch back to User A and confirm data is completely untouched.
        activeUserId = 'user-a';
        final conversations = await repository.getConversations();
        expect(conversations, hasLength(1));
        expect(conversations.first.title, 'Private User A chat');

        final messages = await repository.getMessages(convA.id);
        expect(messages, hasLength(1));
        expect(messages.first.content, 'Secret A');
      },
    );

    test(
      'Logout blocks access and logging back in restores User A conversations',
      () async {
        final now = DateTime.utc(2026, 11, 28, 4, 20, 0);
        await repository.createConversation(
          ChatConversation(
            id: 'conv-a-persist',
            title: 'Persisted chat',
            createdAt: now,
            updatedAt: now,
          ),
        );
        await repository.saveMessage(
          'conv-a-persist',
          ChatMessage(
            id: 'msg-a-persist',
            content: 'Remember me',
            role: MessageRole.user,
            createdAt: now.add(const Duration(seconds: 2)),
            status: MessageStatus.sent,
          ),
        );

        // Simulate logout.
        activeUserId = null;
        await expectLater(
          () => repository.getConversations(),
          throwsStateError,
        );
        await expectLater(
          () => repository.getMessages('conv-a-persist'),
          throwsStateError,
        );

        // Simulate another user logging in.
        activeUserId = 'user-b';
        expect(await repository.getConversations(), isEmpty);

        // Log back into User A's original account.
        activeUserId = 'user-a';
        final conversations = await repository.getConversations();
        expect(conversations, hasLength(1));
        expect(conversations.first.id, 'conv-a-persist');

        final messages = await repository.getMessages('conv-a-persist');
        expect(messages, hasLength(1));
        expect(messages.first.content, 'Remember me');
      },
    );

    test('Deleting a conversation does not affect another user data', () async {
      final now = DateTime.utc(2026, 11, 28, 4, 30, 0);

      // User A creates a conversation + message.
      activeUserId = 'user-a';
      await repository.createConversation(
        ChatConversation(
          id: 'conv-a',
          title: 'A Chat',
          createdAt: now,
          updatedAt: now,
        ),
      );
      await repository.saveMessage(
        'conv-a',
        ChatMessage(
          id: 'msg-a',
          content: 'A message',
          role: MessageRole.user,
          createdAt: now,
          status: MessageStatus.sent,
        ),
      );

      // User B creates and deletes their own conversation + message.
      activeUserId = 'user-b';
      await repository.createConversation(
        ChatConversation(
          id: 'conv-b',
          title: 'B Chat',
          createdAt: now,
          updatedAt: now,
        ),
      );
      await repository.saveMessage(
        'conv-b',
        ChatMessage(
          id: 'msg-b',
          content: 'B message',
          role: MessageRole.user,
          createdAt: now,
          status: MessageStatus.sent,
        ),
      );

      await repository.deleteConversation('conv-b');
      expect(await repository.getConversations(), isEmpty);

      // Verify User A's conversation and message are still intact.
      activeUserId = 'user-a';
      expect(await repository.getConversations(), hasLength(1));
      expect(await repository.getMessages('conv-a'), hasLength(1));
    });

    test(
      'Creating a conversation with mismatched explicit userId throws StateError',
      () async {
        final now = DateTime.utc(2026, 11, 28, 4, 40, 0);
        await expectLater(
          () => repository.createConversation(
            ChatConversation(
              id: 'conv-spoof',
              userId: 'user-b',
              title: 'Spoofed',
              createdAt: now,
              updatedAt: now,
            ),
          ),
          throwsStateError,
        );
      },
    );
  });

  group('Database migrations (v1/v2 -> v3)', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('aether_db_migration_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'v1 -> v3 adds user_id/sync schema, creates index, and discards unowned legacy rows',
      () async {
        final dbFile = File('${tempDir.path}/aether_ai_v1_to_v3.db');

        // 1. Seed a v1 database without user_id or sync columns.
        final v1Db = _LegacyV1Database(NativeDatabase(dbFile));
        await v1Db.customStatement(
          '''
          INSERT INTO conversations (id, title, created_at, updated_at)
          VALUES (?, ?, ?, ?)
          ''',
          [
            'legacy-conv-1',
            'Legacy Conversation',
            '2026-10-18T10:00:00.000Z',
            '2026-10-18T10:05:00.000Z',
          ],
        );
        await v1Db.customStatement(
          '''
          INSERT INTO messages (id, conversation_id, content, role, created_at, status)
          VALUES (?, ?, ?, ?, ?, ?)
          ''',
          [
            'legacy-msg-1',
            'legacy-conv-1',
            'Legacy message content',
            'user',
            '2026-10-18T10:05:00.000Z',
            'sent',
          ],
        );
        await v1Db.close();

        // 2. Open with v3 AppDatabase and trigger v1 -> v3 migration.
        final v3Db = AppDatabase(NativeDatabase(dbFile));
        addTearDown(() async => v3Db.close());

        final versionRows = await v3Db
            .customSelect('PRAGMA user_version')
            .get();
        expect(versionRows.single.read<int>('user_version'), 3);

        // Verify index on conversations(user_id) was created.
        final indexRows = await v3Db
            .customSelect(
              "SELECT name FROM sqlite_master WHERE type = 'index' AND name = 'idx_conversations_user_id'",
            )
            .get();
        expect(indexRows, hasLength(1));

        // Verify unowned legacy conversation & cascaded message were discarded.
        final convRows = await v3Db
            .customSelect('SELECT id FROM conversations')
            .get();
        expect(convRows, isEmpty);

        final msgRows = await v3Db
            .customSelect('SELECT id FROM messages')
            .get();
        expect(msgRows, isEmpty);

        // New user-owned conversations work normally and cascade-delete.
        String? activeUser = 'first-user-to-login';
        final repo = ChatRepository(
          appDatabase: v3Db,
          currentUserIdProvider: () => activeUser,
        );

        final now = DateTime.utc(2026, 11, 28, 5, 0, 0);
        await repo.createConversation(
          ChatConversation(
            id: 'new-conv-1',
            title: 'Owned Conversation',
            createdAt: now,
            updatedAt: now,
          ),
        );
        await repo.saveMessage(
          'new-conv-1',
          ChatMessage(
            id: 'new-msg-1',
            content: 'Hello',
            role: MessageRole.user,
            createdAt: now,
            status: MessageStatus.sent,
          ),
        );
        expect(await repo.getConversations(), hasLength(1));

        await repo.deleteConversation('new-conv-1');
        expect(await repo.getConversations(), isEmpty);

        final cascadedMessages = await v3Db
            .customSelect(
              'SELECT id FROM messages WHERE id = ?',
              variables: [Variable.withString('new-msg-1')],
            )
            .get();
        expect(cascadedMessages, isEmpty);
      },
    );

    test(
      'v2 -> v3 discards unowned rows while preserving owned conversations and messages',
      () async {
        final dbFile = File('${tempDir.path}/aether_ai_v2_to_v3.db');

        final v2Db = _LegacyV2Database(NativeDatabase(dbFile));
        await v2Db.customStatement(
          '''
          INSERT INTO conversations (id, user_id, title, created_at, updated_at)
          VALUES (?, NULL, ?, ?, ?)
          ''',
          [
            'unowned-conv',
            'Unowned Chat',
            '2026-10-18T10:00:00.000Z',
            '2026-10-18T10:05:00.000Z',
          ],
        );
        await v2Db.customStatement(
          '''
          INSERT INTO messages (id, conversation_id, content, role, created_at, status)
          VALUES (?, ?, ?, ?, ?, ?)
          ''',
          [
            'unowned-msg',
            'unowned-conv',
            'Orphaned',
            'user',
            '2026-10-18T10:05:00.000Z',
            'sent',
          ],
        );
        await v2Db.customStatement(
          '''
          INSERT INTO conversations (id, user_id, title, created_at, updated_at)
          VALUES (?, ?, ?, ?, ?)
          ''',
          [
            'owned-conv',
            'user-a',
            'User A Owned Chat',
            '2026-11-28T04:00:00.000Z',
            '2026-11-28T04:05:00.000Z',
          ],
        );
        await v2Db.customStatement(
          '''
          INSERT INTO messages (id, conversation_id, content, role, created_at, status)
          VALUES (?, ?, ?, ?, ?, ?)
          ''',
          [
            'owned-msg',
            'owned-conv',
            'Keep me',
            'user',
            '2026-11-28T04:05:00.000Z',
            'sent',
          ],
        );
        await v2Db.close();

        final v3Db = AppDatabase(NativeDatabase(dbFile));
        addTearDown(() async => v3Db.close());

        final versionRows = await v3Db
            .customSelect('PRAGMA user_version')
            .get();
        expect(versionRows.single.read<int>('user_version'), 3);

        final repo = ChatRepository(
          appDatabase: v3Db,
          currentUserIdProvider: () => 'user-a',
        );

        final conversations = await repo.getConversations();
        expect(conversations, hasLength(1));
        expect(conversations.first.id, 'owned-conv');
        expect(conversations.first.title, 'User A Owned Chat');

        final messages = await repo.getMessages('owned-conv');
        expect(messages, hasLength(1));
        expect(messages.first.content, 'Keep me');

        final remainingUnowned = await v3Db
            .customSelect('SELECT id FROM conversations WHERE user_id IS NULL')
            .get();
        expect(remainingUnowned, isEmpty);

        final remainingUnownedMsgs = await v3Db
            .customSelect(
              'SELECT id FROM messages WHERE id = ?',
              variables: [Variable.withString('unowned-msg')],
            )
            .get();
        expect(remainingUnownedMsgs, isEmpty);
      },
    );
  });
}
