import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:testing/core/theme/app_theme.dart';
import 'package:testing/features/chat/data/repositories/services/auth_service.dart';
import 'package:testing/features/chat/presentations/screens/chat_screen.dart';
import 'package:testing/features/chat/presentations/screens/login_screen.dart';
import 'package:testing/features/chat/presentations/screens/reset_password_screen.dart';

class AuthGate extends StatefulWidget {
  final Stream<AuthState>? authStateStream;
  final Session? Function()? initialSessionProvider;
  final AuthService? authService;
  final Widget Function(Session session)? authenticatedBuilder;

  const AuthGate({
    super.key,
    this.authStateStream,
    this.initialSessionProvider,
    this.authService,
    this.authenticatedBuilder,
  });

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  StreamSubscription<AuthState>? _authSubscription;
  Session? _session;
  bool _isPasswordRecovery = false;
  Object? _authError;

  @override
  void initState() {
    super.initState();

    final initialSessionProvider =
        widget.initialSessionProvider ??
        (() => Supabase.instance.client.auth.currentSession);
    _session = initialSessionProvider();

    final stream =
        widget.authStateStream ??
        Supabase.instance.client.auth.onAuthStateChange;

    _authSubscription = stream.listen(
      (authState) {
        if (!mounted) return;
        setState(() {
          _authError = null;
          _session = authState.session;
          if (authState.event == AuthChangeEvent.passwordRecovery) {
            _isPasswordRecovery = true;
          } else if (authState.event == AuthChangeEvent.signedOut ||
              authState.session == null) {
            _isPasswordRecovery = false;
          }
        });
      },
      onError: (Object error, StackTrace stackTrace) {
        debugPrint('AUTH GATE ERROR: $error');
        debugPrint('AUTH GATE STACK: $stackTrace');
        if (!mounted) return;
        setState(() {
          _authError = error;
        });
      },
    );
  }

  @override
  void dispose() {
    _authSubscription?.cancel();
    super.dispose();
  }

  void _completePasswordRecovery() {
    if (!mounted) return;
    setState(() {
      _isPasswordRecovery = false;
    });
  }

  Future<void> _cancelPasswordRecovery() async {
    try {
      final authService = widget.authService ?? AuthService();
      await authService.signOut();
    } catch (error) {
      debugPrint('Error cancelling password recovery: $error');
    }
    if (!mounted) return;
    setState(() {
      _isPasswordRecovery = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_authError != null) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.error_outline,
                  color: AppTheme.primary,
                  size: 40,
                ),
                const SizedBox(height: 12),
                const Text(
                  'Unable to verify your session. Please sign in again.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                ElevatedButton(
                  onPressed: () {
                    setState(() {
                      _authError = null;
                      _isPasswordRecovery = false;
                      _session = null;
                    });
                  },
                  child: const Text('Return to Sign In'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final session = _session;
    if (_isPasswordRecovery && session != null) {
      return ResetPasswordScreen(
        authService: widget.authService,
        onPasswordUpdated: _completePasswordRecovery,
        onCancel: _cancelPasswordRecovery,
      );
    }

    if (session != null) {
      return widget.authenticatedBuilder?.call(session) ??
          ChatScreen(key: ValueKey(session.user.id));
    }

    return LoginScreen(authService: widget.authService);
  }
}
