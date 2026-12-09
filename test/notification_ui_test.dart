import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiraya/data/in_memory_booking_repository.dart';
import 'package:hiraya/features/notifications/notifications_screen.dart';
import 'package:hiraya/state/app_state.dart';
import 'package:provider/provider.dart';

void main() {
  testWidgets('filters reminders and unread alerts, then marks them read', (tester) async {
    final repo = InMemoryBookingRepository();
    final demo = repo.seedReminderDemo(startsIn: const Duration(minutes: 20));
    expect(repo.sendDueReminders(), 2);
    final state = AppState(repo);
    addTearDown(state.dispose);
    await state.signInDemo(repo.userById('s1')!);
    final reminder = repo.notificationsFor('s1').firstWhere(
      (item) => item.isReminder && item.bookingId == demo.id,
    );
    final instructorReminder = repo.notificationsFor('i2').firstWhere(
      (item) => item.isReminder && item.bookingId == demo.id,
    );

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: const MaterialApp(home: Scaffold(body: NotificationsScreen())),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(ChoiceChip, 'Reminders'));
    await tester.pumpAndSettle();
    expect(find.text(reminder.message), findsOneWidget);
    expect(find.text('Booking update'), findsNothing);

    await tester.tap(find.widgetWithText(ChoiceChip, 'Unread'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mark all as read'));
    await tester.pumpAndSettle();
    expect(state.unreadCount, 0);
    expect(find.text('No unread notifications.'), findsOneWidget);
    expect(reminder.read, isTrue);
    expect(instructorReminder.read, isFalse);

    await tester.tap(find.widgetWithText(ChoiceChip, 'Reminders'));
    await tester.pumpAndSettle();
    expect(find.text(reminder.message), findsOneWidget);
    expect(find.byIcon(Icons.alarm), findsOneWidget);
  });
}
