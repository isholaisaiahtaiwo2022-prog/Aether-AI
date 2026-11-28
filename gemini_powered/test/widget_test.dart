import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:testing/core/database/app_database.dart';
import 'package:testing/core/theme/app_theme.dart';
import 'package:testing/features/chat/data/repositories/chat_repository.dart';
import 'package:testing/features/chat/domain/models/chat_conversation.dart';
import 'package:testing/features/chat/presentations/screens/chat_screen.dart';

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
}
