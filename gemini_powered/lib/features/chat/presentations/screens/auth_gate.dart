import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:testing/features/chat/presentations/screens/chat_screen.dart';
import 'package:testing/features/chat/presentations/screens/login_screen.dart';

class AuthGate extends StatelessWidget {
  const AuthGate({super.key});

  @override
  Widget build(BuildContext context) {
    final supabase = Supabase.instance.client;

    return StreamBuilder<AuthState>(
      stream: supabase.auth.onAuthStateChange,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          debugPrint('AUTH GATE ERROR: ${snapshot.error}');
          debugPrint('AUTH GATE STACK: ${snapshot.stackTrace}');

          return Scaffold(
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: SelectableText(
                  'Authentication Error:\n\n${snapshot.error}',
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          );
        }
        // Use the latest auth event, or the existing session
        // when the stream has not emitted an event yet.
        final session = snapshot.data?.session ?? supabase.auth.currentSession;

        if (session != null) {
          return ChatScreen(key: ValueKey(session.user.id));
        }

        return const LoginScreen();
      },
    );
  }
}
