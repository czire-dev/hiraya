import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiraya/data/booking_repository.dart';
import 'package:hiraya/data/in_memory_booking_repository.dart';
import 'package:hiraya/features/admin/admin_home.dart';
import 'package:hiraya/features/auth/auth_screens.dart';
import 'package:hiraya/features/auth/login_screen.dart';
import 'package:hiraya/features/instructor/instructor_home.dart';
import 'package:hiraya/features/student/student_home.dart';
import 'package:hiraya/main.dart';
import 'package:hiraya/models/app_user.dart';
import 'package:hiraya/state/app_state.dart';
import 'package:provider/provider.dart';

void main() {
  late _AuthRepository repo;

  Future<void> launch(WidgetTester tester, {bool mock = false}) async {
    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => AppState(repo)..restoreSession(),
        child: ConsultApp(useMock: mock),
      ),
    );
    await tester.pumpAndSettle();
  }

  final email = find.widgetWithText(TextFormField, 'Email address');
  final password = find.widgetWithText(TextFormField, 'Password');
  final submit = find.widgetWithText(FilledButton, 'Sign in');

  Future<void> fill(WidgetTester tester) async {
    await tester.enterText(email, 'person@example.test');
    await tester.enterText(password, 'example password');
  }

  setUp(() => repo = _AuthRepository());

  void setViewport(WidgetTester tester, Size size) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  for (final (device, size) in [
    ('phone', const Size(360, 640)),
    ('desktop', const Size(1280, 800)),
  ]) {
    testWidgets('auth pages align and keep the same header on $device', (
      tester,
    ) async {
      setViewport(tester, size);
      await launch(tester);
      final icon = find.byIcon(Icons.event_available_rounded);
      final brand = tester.getTopLeft(find.text('HIRAYA'));
      final heading = tester.getTopLeft(find.text('Sign in').first);
      final emailBounds = tester.getRect(email);
      final buttonBounds = tester.getRect(submit);
      final columnWidth = size.width < 448 ? size.width - 48 : 400.0;
      expect(emailBounds.width, columnWidth);
      expect(heading.dx, (size.width - columnWidth) / 2);
      expect(emailBounds.left, heading.dx);
      expect(tester.getCenter(icon).dx - 22, heading.dx);
      expect(buttonBounds.left, heading.dx);
      expect(buttonBounds.width, columnWidth);
      expect(buttonBounds.height, greaterThanOrEqualTo(48));
      expect(tester.getTopLeft(password).dy - emailBounds.bottom, 16);
      expect(
        tester.getRect(find.text('Forgot password?')).center.dx,
        greaterThan(emailBounds.center.dx),
      );

      await tester.tap(find.text('Forgot password?'));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('HIRAYA')), brand);
      expect(tester.getTopLeft(find.text('Reset password')), heading);
      expect(tester.getTopLeft(email).dx, heading.dx);
      final resetButton = find.widgetWithText(FilledButton, 'Send reset link');
      expect(tester.getRect(resetButton).width, columnWidth);
      expect(tester.getRect(resetButton).left, heading.dx);
      expect(tester.getRect(resetButton).height, greaterThanOrEqualTo(48));
      expect(
        find.text('Enter your account email to get a reset link.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Back to sign in'));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('Sign in').first), heading);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'Tab focuses Password with an outline and labels remain after typing',
    (tester) async {
      await launch(tester);
      await tester.enterText(email, 'person@example.test');
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      final decorator = tester.widget<InputDecorator>(
        find.descendant(of: password, matching: find.byType(InputDecorator)),
      );
      expect(decorator.isFocused, isTrue);
      final focusedBorder =
          decorator.decoration.focusedBorder! as OutlineInputBorder;
      expect(focusedBorder.borderSide.width, 2);
      expect(
        focusedBorder.borderSide.color,
        Theme.of(tester.element(password)).colorScheme.primary,
      );
      final button = tester.widget<FilledButton>(submit);
      final buttonShape =
          FilledButtonTheme.of(tester.element(submit)).style!.shape!.resolve({})
              as RoundedRectangleBorder;
      expect(buttonShape.borderRadius, focusedBorder.borderRadius);
      expect(button.onPressed, isNotNull);
      await tester.enterText(password, 'example password');
      expect(find.text('Email address'), findsOneWidget);
      expect(find.text('Password'), findsOneWidget);
    },
  );

  testWidgets(
    'long auth errors wrap and actions remain reachable with the keyboard open',
    (tester) async {
      const message =
          'Your request could not be completed because the service '
          'is temporarily unavailable. Check your internet connection, then '
          'return to this form and try again in a few moments.';
      setViewport(tester, const Size(360, 480));
      await launch(tester);
      await fill(tester);
      tester.view.viewInsets = const FakeViewPadding(bottom: 240);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();

      Future<void> expectVisibleFeedback(Finder action) async {
        final feedback = find.text(message);
        await tester.ensureVisible(feedback);
        await tester.pumpAndSettle();
        final bounds = tester.getRect(feedback);
        expect(bounds.height, greaterThan(40));
        expect(bounds.width, lessThanOrEqualTo(312));
        expect(bounds.top, greaterThanOrEqualTo(0));
        expect(bounds.bottom, lessThanOrEqualTo(240));
        await tester.ensureVisible(action);
        await tester.pumpAndSettle();
        expect(action.hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      }

      await tester.testTextInput.receiveAction(TextInputAction.done);
      repo.signIns.single.completeError(AuthFailure(message));
      await tester.pumpAndSettle();
      await expectVisibleFeedback(submit);

      final forgotPassword = find.text('Forgot password?');
      await tester.ensureVisible(forgotPassword);
      await tester.tap(forgotPassword);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextFormField>(email).controller!.text,
        'person@example.test',
      );
      final resetButton = find.widgetWithText(FilledButton, 'Send reset link');
      await tester.ensureVisible(resetButton);
      await tester.tap(resetButton);
      repo.resets.single.completeError(AuthFailure(message));
      await tester.pumpAndSettle();
      await expectVisibleFeedback(resetButton);
    },
  );

  testWidgets('Enter starts one sign-in and failure preserves the email', (
    tester,
  ) async {
    await launch(tester);
    await fill(tester);
    await tester.tap(find.byTooltip('Show password'));
    await tester.pump();
    expect(find.byTooltip('Hide password'), findsOneWidget);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();

    final pending = find.widgetWithText(FilledButton, 'Signing in…');
    expect(tester.widget<FilledButton>(pending).onPressed, isNull);
    await tester.tap(pending, warnIfMissed: false);
    expect(repo.signIns.length, 1);
    repo.signIns.single.completeError(AuthFailure('Wrong email or password.'));
    await tester.pumpAndSettle();
    expect(find.text('Wrong email or password.'), findsOneWidget);
    expect(
      tester.widget<TextFormField>(email).controller!.text,
      'person@example.test',
    );
    expect(tester.widget<FilledButton>(submit).onPressed, isNotNull);
  });

  testWidgets(
    'loads all three role homes, restores a session and allows account switching',
    (tester) async {
      await launch(tester);
      final accounts = [
        (repo.userById('s1')!, StudentHome),
        (repo.userById('i1')!, InstructorHome),
        (
          const AppUser(
            id: 'admin-fixture',
            name: 'Admin',
            role: UserRole.admin,
            department: '',
          ),
          AdminHome,
        ),
      ];
      for (final (account, home) in accounts) {
        await fill(tester);
        await tester.tap(submit);
        repo.signIns.last.complete(account);
        await tester.pumpAndSettle();
        expect(find.byType(home), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await launch(tester);
        expect(find.byType(home), findsOneWidget);
        await Provider.of<AppState>(
          tester.element(find.byType(home)),
          listen: false,
        ).logout();
        await tester.pumpAndSettle();
        expect(find.byType(SignInScreen), findsOneWidget);
        expect(find.byType(home), findsNothing);
      }
      expect(repo.signOutCount, 3);
    },
  );

  testWidgets('missing profile shows recovery, Retry and Sign out', (
    tester,
  ) async {
    repo.profileError = 'No profile is linked to this account.';
    await launch(tester);
    expect(find.text(repo.profileError!), findsOneWidget);
    expect(find.byType(SignInScreen), findsNothing);
    repo.profileError = 'This profile has an unsupported role.';
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text(repo.profileError!), findsOneWidget);
    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();
    expect(find.byType(SignInScreen), findsOneWidget);
  });

  testWidgets(
    'reset prefills editable email, allows retry and uses neutral confirmation',
    (tester) async {
      await launch(tester);
      await tester.enterText(email, 'person@example.test');
      await tester.tap(find.text('Forgot password?'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextFormField>(email).controller!.text,
        'person@example.test',
      );
      await tester.enterText(email, 'another@example.test');
      await tester.tap(find.text('Send reset link'));
      repo.resets.single.completeError(
        AuthFailure('Check your connection and try again.'),
      );
      await tester.pumpAndSettle();
      expect(find.text('Check your connection and try again.'), findsOneWidget);
      await tester.tap(find.text('Send reset link'));
      expect(repo.resetEmails, [
        'another@example.test',
        'another@example.test',
      ]);
      repo.resets.last.complete();
      await tester.pumpAndSettle();
      expect(find.text('Check your email'), findsOneWidget);
      expect(find.textContaining('If an account exists'), findsOneWidget);
      await tester.tap(find.text('Back to sign in'));
      await tester.pumpAndSettle();
      expect(find.byType(SignInScreen), findsOneWidget);
    },
  );

  testWidgets('explicit mock mode still opens the demo picker', (tester) async {
    await launch(tester, mock: true);
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.byType(SignInScreen), findsNothing);
    await tester.tap(find.text(repo.userById('s1')!.name));
    await tester.pumpAndSettle();
    expect(find.byType(StudentHome), findsOneWidget);
  });
}

class _AuthRepository extends InMemoryBookingRepository {
  final signIns = <Completer<AppUser>>[];
  final resets = <Completer<void>>[];
  final resetEmails = <String>[];
  AppUser? session;
  String? profileError;
  int signOutCount = 0;

  @override
  Future<AppUser?> restoreSession() async {
    if (profileError case final message?) throw ProfileFailure(message);
    if (session case final user?) return user;
    return super.restoreSession();
  }

  @override
  Future<AppUser> signIn(String email, String password) async {
    final request = Completer<AppUser>();
    signIns.add(request);
    return session = await request.future;
  }

  @override
  Future<void> sendPasswordReset(String email) {
    resetEmails.add(email);
    final request = Completer<void>();
    resets.add(request);
    return request.future;
  }

  @override
  Future<void> signOut() async {
    signOutCount++;
    session = null;
    profileError = null;
    await super.signOut();
  }
}
