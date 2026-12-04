import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:testing/core/database/app_database.dart';
import 'package:testing/core/theme/app_theme.dart';
import 'package:testing/features/chat/data/repositories/chat_repository.dart';
import 'package:testing/features/chat/data/repositories/services/ai_service.dart';
import 'package:testing/features/chat/domain/models/chat_conversation.dart';
import 'package:testing/features/chat/domain/models/chat_message.dart';
import 'package:testing/features/chat/presentations/screens/chat_screen.dart';

class _FakeAiService implements AiService {
  _FakeAiService(this._streamFactory);

  final Stream<String> Function(List<ChatMessage> messages) _streamFactory;

  @override
  Stream<String> streamResponse({required List<ChatMessage> messages}) {
    return _streamFactory(messages);
  }
}

void main() {
  testWidgets(
    'ChatScreen scopes visible history per authenticated user and restores on re-login',
    (WidgetTester tester) async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(() async => database.close());

      String? activeUserId = 'user-a';
      final repository = ChatRepository(
        appDatabase: database,
        currentUserIdProvider: () => activeUserId,
      );

      final now = DateTime.utc(2026, 11, 28, 5, 0, 0);
      await repository.createConversation(
        ChatConversation(
          id: 'conv-user-a',
          title: 'User A Private Topic',
          createdAt: now,
          updatedAt: now,
        ),
      );

      // Render ChatScreen for User A.
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: ChatScreen(
            key: ValueKey(activeUserId),
            chatRepository: repository,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));

      await tester.tap(find.byTooltip('Chat history'));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('User A Private Topic'), findsOneWidget);

      // Switch to User B (simulating logout + login with another account).
      activeUserId = 'user-b';
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: ChatScreen(
            key: ValueKey(activeUserId),
            chatRepository: repository,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));

      await tester.tap(find.byTooltip('Chat history'));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('User A Private Topic'), findsNothing);
      expect(find.text('Your conversations will appear here.'), findsOneWidget);

      // Log back in as User A.
      activeUserId = 'user-a';
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: ChatScreen(
            key: ValueKey(activeUserId),
            chatRepository: repository,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));

      await tester.tap(find.byTooltip('Chat history'));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('User A Private Topic'), findsOneWidget);
    },
  );

  testWidgets(
    'ChatScreen streams multi-turn replies, renders Markdown cleanly, and persists messages',
    (WidgetTester tester) async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(() async => database.close());

      final repository = ChatRepository(
        appDatabase: database,
        currentUserIdProvider: () => 'user-a',
      );

      final turn1Controller = StreamController<String>();
      final turn2Controller = StreamController<String>();
      addTearDown(() async {
        if (!turn1Controller.isClosed) await turn1Controller.close();
        if (!turn2Controller.isClosed) await turn2Controller.close();
      });

      var callCount = 0;
      List<ChatMessage>? secondTurnHistory;
      final fakeAi = _FakeAiService((history) {
        callCount++;
        if (callCount == 1) return turn1Controller.stream;
        secondTurnHistory = history;
        return turn2Controller.stream;
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: ChatScreen(chatRepository: repository, aiService: fakeAi),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));

      // Turn 1: send first message.
      await tester.enterText(find.byType(TextField), 'Which AI is this?');
      await tester.tap(find.byTooltip('Send message'));
      await tester.pump(const Duration(milliseconds: 50));

      expect(
        find.text('Which AI is this?', findRichText: true),
        findsOneWidget,
      );
      expect(find.byTooltip('Stop generating'), findsOneWidget);

      turn1Controller.add('I am ');
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.textContaining('I am', findRichText: true), findsOneWidget);

      turn1Controller.add('Aether AI.');
      await turn1Controller.close();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('I am Aether AI.', findRichText: true), findsOneWidget);
      expect(find.byTooltip('Send message'), findsOneWidget);

      // Turn 2: send a follow-up message in the same chat with **bold** reply.
      await tester.enterText(find.byType(TextField), 'Say hello cleanly');
      await tester.tap(find.byTooltip('Send message'));
      await tester.pump(const Duration(milliseconds: 50));

      turn2Controller.add('Hello from **Aether AI**!');
      await turn2Controller.close();
      await tester.pump(const Duration(milliseconds: 50));

      expect(secondTurnHistory?.length, 3);
      expect(
        find.text('Hello from Aether AI!', findRichText: true),
        findsOneWidget,
      );
      expect(find.textContaining('**', findRichText: true), findsNothing);

      // Verify all 4 messages were persisted to Drift in the same conversation.
      final conversations = await repository.getConversations();
      expect(conversations.length, 1);

      final savedMessages = await repository.getMessages(
        conversations.first.id,
      );
      expect(savedMessages.length, 4);
      expect(savedMessages[0].role, MessageRole.user);
      expect(savedMessages[1].role, MessageRole.assistant);
      expect(savedMessages[1].content, 'I am Aether AI.');
      expect(savedMessages[2].role, MessageRole.user);
      expect(savedMessages[2].content, 'Say hello cleanly');
      expect(savedMessages[3].role, MessageRole.assistant);
      expect(savedMessages[3].content, 'Hello from **Aether AI**!');
      expect(savedMessages[3].status, MessageStatus.sent);
    },
  );
}
