import 'package:drift/drift.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:testing/core/database/app_database.dart';
import 'package:testing/features/chat/domain/models/chat_conversation.dart';
import 'package:testing/features/chat/domain/models/chat_message.dart';

typedef CurrentUserIdProvider = String? Function();

class ChatRepository {
  final AppDatabase _appDatabase;
  final CurrentUserIdProvider _currentUserIdProvider;

  ChatRepository({
    AppDatabase? appDatabase,
    CurrentUserIdProvider? currentUserIdProvider,
  }) : _appDatabase = appDatabase ?? AppDatabase.instance,
       _currentUserIdProvider =
           currentUserIdProvider ??
           (() => Supabase.instance.client.auth.currentUser?.id);

  String _requireUserId() {
    final userId = _currentUserIdProvider();
    if (userId == null || userId.trim().isEmpty) {
      throw StateError('An authenticated user is required to access chats.');
    }
    return userId;
  }

  // Create and save a new conversation owned by the current user.
  Future<void> createConversation(ChatConversation conversation) async {
    final userId = _requireUserId();

    if (conversation.userId != null && conversation.userId != userId) {
      throw StateError('Cannot create a conversation for another user.');
    }

    final createdAtUtc = conversation.createdAt.toUtc().toIso8601String();
    final updatedAtUtc = conversation.updatedAt.toUtc().toIso8601String();

    await _appDatabase.transaction(() async {
      final existing = await (_appDatabase.select(
        _appDatabase.conversations,
      )..where((table) => table.id.equals(conversation.id))).getSingleOrNull();

      if (existing != null) {
        if (existing.userId != userId) {
          throw StateError(
            'Cannot overwrite a conversation owned by another user.',
          );
        }

        await (_appDatabase.update(_appDatabase.conversations)..where(
              (table) =>
                  table.id.equals(conversation.id) &
                  table.userId.equals(userId),
            ))
            .write(
              ConversationsCompanion(
                title: Value(conversation.title),
                updatedAt: Value(updatedAtUtc),
                syncStatus: const Value('pending'),
              ),
            );
        return;
      }

      await _appDatabase
          .into(_appDatabase.conversations)
          .insert(
            ConversationsCompanion.insert(
              id: conversation.id,
              userId: Value(userId),
              title: conversation.title,
              createdAt: createdAtUtc,
              updatedAt: updatedAtUtc,
            ),
          );
    });
  }

  // Save a message only if the target conversation belongs to the current user.
  Future<void> saveMessage(String conversationId, ChatMessage message) async {
    final userId = _requireUserId();
    final createdAtUtc = message.createdAt.toUtc().toIso8601String();

    await _appDatabase.transaction(() async {
      final conversation =
          await (_appDatabase.select(_appDatabase.conversations)..where(
                (table) =>
                    table.id.equals(conversationId) & table.deletedAt.isNull(),
              ))
              .getSingleOrNull();

      if (conversation == null || conversation.userId != userId) {
        throw StateError('Conversation not found or access denied.');
      }

      final existingMessage = await (_appDatabase.select(
        _appDatabase.messages,
      )..where((table) => table.id.equals(message.id))).getSingleOrNull();

      if (existingMessage != null &&
          existingMessage.conversationId != conversationId) {
        throw StateError('Message belongs to a different conversation.');
      }

      await _appDatabase
          .into(_appDatabase.messages)
          .insertOnConflictUpdate(
            MessagesCompanion.insert(
              id: message.id,
              conversationId: conversationId,
              content: message.content,
              role: message.role.name,
              createdAt: createdAtUtc,
              status: message.status.name,
              syncStatus: const Value('pending'),
            ),
          );

      await (_appDatabase.update(_appDatabase.conversations)..where(
            (table) =>
                table.id.equals(conversationId) & table.userId.equals(userId),
          ))
          .write(
            ConversationsCompanion(
              updatedAt: Value(createdAtUtc),
              syncStatus: const Value('pending'),
            ),
          );
    });
  }

  // Retrieve all conversations owned by the current user, newest first.
  Future<List<ChatConversation>> getConversations() async {
    final userId = _requireUserId();

    final results =
        await (_appDatabase.select(_appDatabase.conversations)
              ..where(
                (table) =>
                    table.userId.equals(userId) & table.deletedAt.isNull(),
              )
              ..orderBy([(table) => OrderingTerm.desc(table.updatedAt)]))
            .get();

    return results.map(_mapConversation).toList();
  }

  // Retrieve a single conversation only if owned by the current user.
  Future<ChatConversation?> getConversation(String conversationId) async {
    final userId = _requireUserId();

    final result =
        await (_appDatabase.select(_appDatabase.conversations)..where(
              (table) =>
                  table.id.equals(conversationId) &
                  table.userId.equals(userId) &
                  table.deletedAt.isNull(),
            ))
            .getSingleOrNull();

    if (result == null) return null;
    return _mapConversation(result);
  }

  // Retrieve all messages belonging to a conversation owned by the current user.
  Future<List<ChatMessage>> getMessages(String conversationId) async {
    final userId = _requireUserId();

    final query =
        _appDatabase.select(_appDatabase.messages).join([
            innerJoin(
              _appDatabase.conversations,
              _appDatabase.conversations.id.equalsExp(
                _appDatabase.messages.conversationId,
              ),
            ),
          ])
          ..where(
            _appDatabase.conversations.id.equals(conversationId) &
                _appDatabase.conversations.userId.equals(userId) &
                _appDatabase.conversations.deletedAt.isNull() &
                _appDatabase.messages.deletedAt.isNull(),
          )
          ..orderBy([OrderingTerm.asc(_appDatabase.messages.createdAt)]);

    final rows = await query.get();

    return rows.map((row) {
      final message = row.readTable(_appDatabase.messages);
      return ChatMessage(
        id: message.id,
        content: message.content,
        role: MessageRole.values.byName(message.role),
        createdAt: DateTime.parse(message.createdAt),
        status: MessageStatus.values.byName(message.status),
      );
    }).toList();
  }

  // Delete a conversation only if owned by the current user.
  Future<void> deleteConversation(String conversationId) async {
    final userId = _requireUserId();

    await _appDatabase.transaction(() async {
      final existing = await (_appDatabase.select(
        _appDatabase.conversations,
      )..where((table) => table.id.equals(conversationId))).getSingleOrNull();

      if (existing == null) return;

      if (existing.userId != userId) {
        throw StateError('Conversation not found or access denied.');
      }

      await (_appDatabase.delete(_appDatabase.conversations)..where(
            (table) =>
                table.id.equals(conversationId) & table.userId.equals(userId),
          ))
          .go();
    });
  }

  ChatConversation _mapConversation(Conversation conversation) {
    return ChatConversation(
      id: conversation.id,
      userId: conversation.userId,
      title: conversation.title,
      createdAt: DateTime.parse(conversation.createdAt),
      updatedAt: DateTime.parse(conversation.updatedAt),
    );
  }
}
