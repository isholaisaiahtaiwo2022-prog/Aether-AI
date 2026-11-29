import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:testing/core/theme/app_theme.dart';
import 'package:testing/core/validation/auth_validators.dart';
import 'package:testing/features/chat/data/repositories/services/auth_service.dart';
import 'package:testing/features/chat/presentations/screens/auth_gate.dart';
import 'package:testing/features/chat/presentations/screens/login_screen.dart';
import 'package:testing/features/chat/presentations/screens/reset_password_screen.dart';
import 'package:testing/features/chat/presentations/screens/signup_screen.dart';
import 'package:testing/main.dart';

class _FakeAuthService implements AuthService {
  final StreamController<AuthState> _controller =
      StreamController<AuthState>.broadcast();

  AuthResponse? nextSignUpResponse;
  String? lastResentEmail;
  String? lastUpdatedPassword;
  String? lastResetEmail;
  bool signedOutCalled = false;

  @override
  User? get currentUser => null;

  @override
  Stream<AuthState> get authStateChanges => _controller.stream;

  @override
  Future<AuthResponse> signUp({
    required String fullName,
    required String email,
    required String password,
  }) async {
    return nextSignUpResponse ?? AuthResponse();
  }

  @override
  Future<void> resendVerificationEmail({required String email}) async {
    lastResentEmail = email;
  }

  @override
  Future<AuthResponse> signIn({
    required String email,
    required String password,
  }) async {
    return AuthResponse();
  }

  @override
  Future<bool> signInWithGoogle() async => true;

  @override
  Future<void> signOut() async {
    signedOutCalled = true;
  }

  @override
  Future<void> resetPassword({required String email}) async {
    lastResetEmail = email;
  }

  @override
  Future<UserResponse> updatePassword({required String newPassword}) async {
    lastUpdatedPassword = newPassword;
    return UserResponse.fromJson({'id': 'user-1'});
  }

  void dispose() {
    _controller.close();
  }
}

Session _fakeSession(String userId) {
  return Session(
    accessToken: 'fake-access-token',
    tokenType: 'bearer',
    user: User(
      id: userId,
      appMetadata: const {},
      userMetadata: const {},
      aud: 'authenticated',
      createdAt: '2026-11-28T00:00:00.000Z',
    ),
  );
}

void main() {
  group('AuthValidators', () {
    test('validates emails consistently', () {
      expect(AuthValidators.validateEmail(''), isNotNull);
      expect(AuthValidators.validateEmail('not-an-email'), isNotNull);
      expect(AuthValidators.validateEmail('user@example.com'), isNull);
    });

    test('enforces all 5 password strength rules', () {
      expect(AuthValidators.isPasswordStrong('weak'), isFalse);
      expect(AuthValidators.isPasswordStrong('Abcdefg1'), isFalse);
      expect(AuthValidators.isPasswordStrong('Abcdef1!'), isTrue);
      expect(AuthValidators.validateNewPassword('Abcdef1!'), isNull);
      expect(
        AuthValidators.validateConfirmPassword('Abcdef1!', 'Abcdef1!'),
        isNull,
      );
      expect(
        AuthValidators.validateConfirmPassword('Mismatch1!', 'Abcdef1!'),
        'Passwords do not match.',
      );
    });
  });

  testWidgets('ConfigurationErrorApp renders safe configuration message', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const ConfigurationErrorApp());
    expect(find.text('App configuration is missing.'), findsOneWidget);
    expect(find.textContaining('SUPABASE_URL'), findsOneWidget);
  });

  testWidgets(
    'AuthGate routes unauthenticated, authenticated, passwordRecovery, and sanitized error states',
    (WidgetTester tester) async {
      final controller = StreamController<AuthState>.broadcast();
      addTearDown(controller.close);
      final fakeAuth = _FakeAuthService();
      addTearDown(fakeAuth.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: AuthGate(
            authStateStream: controller.stream,
            initialSessionProvider: () => null,
            authService: fakeAuth,
            authenticatedBuilder: (session) =>
                Scaffold(body: Text('Authenticated:${session.user.id}')),
          ),
        ),
      );

      expect(find.byType(LoginScreen), findsOneWidget);

      // Recovery link arrives -> routes to ResetPasswordScreen instead of chat.
      final session = _fakeSession('user-recovery-1');
      controller.add(AuthState(AuthChangeEvent.passwordRecovery, session));
      await tester.pump();

      expect(find.byType(ResetPasswordScreen), findsOneWidget);
      expect(find.text('Authenticated:user-recovery-1'), findsNothing);

      // Complete password update -> exits recovery into authenticated view.
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Create a new password'),
        'StrongPass1!',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Confirm your new password'),
        'StrongPass1!',
      );
      await tester.ensureVisible(find.text('Update Password'));
      await tester.tap(find.text('Update Password'));
      await tester.pumpAndSettle();

      expect(fakeAuth.lastUpdatedPassword, 'StrongPass1!');
      expect(find.text('Authenticated:user-recovery-1'), findsOneWidget);

      // Stream error shows sanitized message without raw error text.
      controller.addError(Exception('internal_token_leak_details'));
      await tester.pumpAndSettle();

      expect(
        find.text('Unable to verify your session. Please sign in again.'),
        findsOneWidget,
      );
      expect(find.textContaining('internal_token_leak_details'), findsNothing);
    },
  );

  testWidgets(
    'SignupScreen pops on immediate session and offers resend when verification is required',
    (WidgetTester tester) async {
      final fakeAuth = _FakeAuthService();
      addTearDown(fakeAuth.dispose);

      // Case 1: email confirmation required (session == null).
      fakeAuth.nextSignUpResponse = AuthResponse();
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => SignupScreen(authService: fakeAuth),
                    ),
                  );
                },
                child: const Text('Go Signup'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Go Signup'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Enter your full name'),
        'Jane Doe',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Enter your email address'),
        'Jane@Example.com',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Create a password'),
        'StrongPass1!',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Confirm your password'),
        'StrongPass1!',
      );

      await tester.ensureVisible(find.text('Create Account'));
      await tester.tap(find.text('Create Account'));
      await tester.pumpAndSettle();

      expect(find.byType(SignupScreen), findsOneWidget);
      expect(find.text('Resend'), findsOneWidget);

      await tester.tap(find.text('Resend'));
      await tester.pumpAndSettle();
      expect(fakeAuth.lastResentEmail, 'jane@example.com');

      // Case 2: immediate session returned -> pops back to root route.
      fakeAuth.nextSignUpResponse = AuthResponse(
        session: _fakeSession('user-new'),
      );
      await tester.ensureVisible(find.text('Create Account'));
      await tester.tap(find.text('Create Account'));
      await tester.pumpAndSettle();

      expect(find.byType(SignupScreen), findsNothing);
      expect(find.text('Go Signup'), findsOneWidget);
    },
  );
}
