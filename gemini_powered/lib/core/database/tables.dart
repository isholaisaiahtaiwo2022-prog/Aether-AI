import 'package:drift/drift.dart';

@TableIndex(name: 'idx_conversations_user_id', columns: {#userId})
class Conversations extends Table {
  TextColumn get id => text()();

  // Nullable only for legacy pre-v2 rows whose owner could not be established;
  // new conversations always require an authenticated Supabase user ID.
  TextColumn get userId => text().named('user_id').nullable()();

  TextColumn get title => text()();

  TextColumn get createdAt => text().named('created_at')();

  TextColumn get updatedAt => text().named('updated_at')();

  TextColumn get syncStatus =>
      text().named('sync_status').withDefault(const Constant('pending'))();

  TextColumn get syncedAt => text().named('synced_at').nullable()();

  TextColumn get deletedAt => text().named('deleted_at').nullable()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

@TableIndex(name: 'idx_messages_conversation_id', columns: {#conversationId})
class Messages extends Table {
  TextColumn get id => text()();

  TextColumn get conversationId => text()
      .named('conversation_id')
      .references(Conversations, #id, onDelete: KeyAction.cascade)();

  TextColumn get content => text()();

  TextColumn get role => text()();

  TextColumn get createdAt => text().named('created_at')();

  TextColumn get status => text()();

  TextColumn get syncStatus =>
      text().named('sync_status').withDefault(const Constant('pending'))();

  TextColumn get syncedAt => text().named('synced_at').nullable()();

  TextColumn get deletedAt => text().named('deleted_at').nullable()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}
