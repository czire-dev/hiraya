import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:hiraya/firebase_options.dart';
import 'package:provider/provider.dart';

import 'core/theme.dart';
import 'data/booking_repository.dart';
import 'data/firebase_booking_repository.dart';
import 'data/in_memory_booking_repository.dart';
import 'features/auth/login_screen.dart';
import 'features/auth/auth_screens.dart';
import 'features/admin/admin_home.dart';
import 'features/instructor/instructor_home.dart';
import 'features/student/student_home.dart';
import 'models/app_user.dart';
import 'state/app_state.dart';

const _useMock = bool.fromEnvironment('USE_MOCK');
const _useEmulator = bool.fromEnvironment('USE_FIREBASE_EMULATOR');
// Mock mode only: seed a confirmed consultation whose reminder arrives ~1 minute after launch.
const _demoReminder = bool.fromEnvironment('DEMO_REMINDER');

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final BookingRepository repo;
  if (_useMock) {
    final mock = InMemoryBookingRepository();
    if (_demoReminder) mock.seedReminderDemo();
    // In Firebase mode the trusted worker sends reminders; the mock does it here.
    mock.sendDueReminders();
    Timer.periodic(
      const Duration(seconds: 15),
      (_) => mock.sendDueReminders(),
    );
    repo = mock;
  } else if (_useEmulator) {
    final app = await Firebase.initializeApp(
      name: 'hiraya-emulator',
      options: const FirebaseOptions(
        apiKey: 'demo-api-key',
        appId: '1:1234567890:web:0123456789abcdef',
        messagingSenderId: '1234567890',
        projectId: 'demo-hiraya',
        storageBucket: 'demo-hiraya.appspot.com',
      ),
    );
    const configuredHost = String.fromEnvironment('FIREBASE_EMULATOR_HOST');
    final host = configuredHost.isNotEmpty
        ? configuredHost
        : !kIsWeb && defaultTargetPlatform == TargetPlatform.android
        ? '10.0.2.2'
        : 'localhost';
    final auth = FirebaseAuth.instanceFor(app: app);
    await auth.useAuthEmulator(host, 9099);
    final db = FirebaseFirestore.instanceFor(app: app);
    db.useFirestoreEmulator(host, 8080);
    final storage = FirebaseStorage.instanceFor(app: app);
    await storage.useStorageEmulator(host, 9199);
    repo = FirebaseBookingRepository(
      auth: auth,
      db: db,
      storage: storage,
      storageEmulator: Uri(scheme: 'http', host: host, port: 9199),
    );
  } else {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
    repo = FirebaseBookingRepository();
  }

  runApp(
    ChangeNotifierProvider(
      create: (_) => AppState(repo)..restoreSession(),
      child: const ConsultApp(useMock: _useMock),
    ),
  );
}

class ConsultApp extends StatelessWidget {
  const ConsultApp({super.key, this.useMock = false});

  final bool useMock;

  @override
  Widget build(BuildContext context) {
    final appearance = context.select<AppState, AppAppearance>(
      (state) => state.appearance,
    );
    return MaterialApp(
      title: 'Student Consultation Appointment System',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      darkTheme: buildTheme(brightness: Brightness.dark),
      themeMode: switch (appearance) {
        AppAppearance.system => ThemeMode.system,
        AppAppearance.light => ThemeMode.light,
        AppAppearance.dark => ThemeMode.dark,
      },
      home: RootGate(useMock: useMock),
      // Use the available desktop space without stretching content indefinitely.
      builder: (context, child) {
        if (!kIsWeb) return child!;
        return ColoredBox(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1180),
              child: child,
            ),
          ),
        );
      },
    );
  }
}

/// Shows login, or the student/instructor home depending on who is logged in.
class RootGate extends StatelessWidget {
  const RootGate({super.key, required this.useMock});

  final bool useMock;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    if (state.booting) {
      return const Scaffold(
        body: Center(
          child: CircularProgressIndicator(semanticsLabel: 'Loading session'),
        ),
      );
    }
    if (state.sessionError case final message?) {
      return ProfileRecoveryScreen(message: message);
    }
    final user = state.user;
    if (user == null) {
      return useMock ? const LoginScreen() : const SignInScreen();
    }
    return KeyedSubtree(
      key: ValueKey(user.id),
      child: switch (user.role) {
        UserRole.student => const StudentHome(),
        UserRole.instructor => const InstructorHome(),
        UserRole.admin => const AdminHome(),
      },
    );
  }
}
