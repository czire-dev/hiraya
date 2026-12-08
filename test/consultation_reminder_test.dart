import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:hiraya/data/in_memory_booking_repository.dart';
import 'package:hiraya/features/notifications/notifications_screen.dart';
import 'package:hiraya/models/app_notification.dart';
import 'package:hiraya/models/booking.dart';
import 'package:hiraya/models/booking_change_policy.dart';
import 'package:hiraya/models/consultation_reminder.dart';
import 'package:hiraya/models/slot.dart';
import 'package:hiraya/state/app_state.dart';

void main() {
  group('reminder rules', () {
    final now = DateTime(2026, 12, 8, 14);

    test('due only before the start and within the lead time', () {
      expect(isReminderDue(now.add(const Duration(minutes: 60)), now), isTrue);
      expect(isReminderDue(now.add(const Duration(minutes: 61)), now), isFalse);
      expect(isReminderDue(now.add(const Duration(minutes: 1)), now), isTrue);
      expect(isReminderDue(now, now), isFalse);
      expect(isReminderDue(now.subtract(const Duration(minutes: 1)), now), isFalse);
    });

    test('only meetings that are on are eligible', () {
      Booking booking(BookingStatus status) => Booking(
        id: 'b',
        studentId: 's',
        instructorId: 'i',
        slotId: 'x',
        topic: 't',
        createdAt: now,
        status: status,
      );
      expect(isReminderEligible(booking(BookingStatus.confirmed)), isTrue);
      expect(isReminderEligible(booking(BookingStatus.pending)), isFalse);
      expect(isReminderEligible(booking(BookingStatus.canceled)), isFalse);
      expect(isReminderEligible(booking(BookingStatus.completed)), isFalse);
      expect(isReminderEligible(booking(BookingStatus.rejected)), isFalse);
      expect(
        isReminderEligible(
          booking(BookingStatus.changeRequested)
            ..statusBeforeChange = BookingStatus.confirmed,
        ),
        isTrue,
      );
      expect(
        isReminderEligible(
          booking(BookingStatus.changeRequested)
            ..statusBeforeChange = BookingStatus.pending,
        ),
        isFalse,
      );
    });
  });

  group('mock reminder delivery', () {
    late InMemoryBookingRepository repo;
    late Slot slot;
    late Booking booking;

    List<AppNotification> remindersFor(String userId, [Booking? only]) => repo
        .notificationsFor(userId)
        .where((n) => n.isReminder && n.bookingId == (only ?? booking).id)
        .toList();

    setUp(() async {
      repo = InMemoryBookingRepository();
      slot = repo
          .slotsFor('i1', onlyAvailable: true)
          .firstWhere((s) => canCancelNormally(s.start));
      booking = await repo.book(
        studentId: 's1',
        slotId: slot.id,
        topic: 'Reminder test',
      );
    });

    test('pending bookings get no reminder', () {
      repo.sendDueReminders(now: slot.start.subtract(const Duration(minutes: 30)));
      expect(remindersFor('s1'), isEmpty);
      expect(remindersFor('i1'), isEmpty);
    });

    test('sends exactly one reminder per intended recipient', () async {
      await repo.reviewRequest(booking.id, approve: true);
      final before = slot.start.subtract(const Duration(minutes: 90));
      repo.sendDueReminders(now: before);
      expect(remindersFor('s1'), isEmpty, reason: 'not yet within the lead time');

      final due = slot.start.subtract(const Duration(minutes: 30));
      repo.sendDueReminders(now: due);
      repo.sendDueReminders(now: due.add(const Duration(minutes: 10)));
      repo.sendDueReminders(now: due.add(const Duration(minutes: 20)));

      expect(remindersFor('s1'), hasLength(1));
      expect(remindersFor('i1'), hasLength(1));
      expect(remindersFor('s2'), isEmpty);
      expect(remindersFor('s1').single.message, contains('Prof. Reyes'));
      expect(remindersFor('s1').single.message, contains('Reminder test'));
      expect(remindersFor('i1').single.message, contains('Ana Villanueva'));
      expect(remindersFor('s1').single.read, isFalse);
    });

    test('cancellation suppresses the reminder', () async {
      await repo.reviewRequest(booking.id, approve: true);
      await repo.signInDemo('i1');
      await repo.cancelConsultation(
        booking.id,
        reason: 'Instructor has a scheduling conflict.',
      );
      repo.sendDueReminders(now: slot.start.subtract(const Duration(minutes: 30)));
      expect(remindersFor('s1'), isEmpty);
      expect(remindersFor('i1'), isEmpty);
    });

    test('rescheduling uses the new time', () async {
      await repo.reviewRequest(booking.id, approve: true);
      final newSlot = repo
          .slotsFor('i1', onlyAvailable: true)
          .firstWhere((s) => s.start.isAfter(slot.start.add(const Duration(hours: 2))));
      await repo.requestBookingChange(
        bookingId: booking.id,
        requesterId: 's1',
        reason: 'I have a class schedule conflict.',
        proposedSlotId: newSlot.id,
      );
      await repo.reviewBookingChange(
        bookingId: booking.id,
        reviewerId: 'i1',
        approve: true,
      );
      expect(booking.slotId, newSlot.id);

      repo.sendDueReminders(now: slot.start.subtract(const Duration(minutes: 30)));
      expect(remindersFor('s1'), isEmpty, reason: 'the old time is not reminded');

      repo.sendDueReminders(now: newSlot.start.subtract(const Duration(minutes: 30)));
      expect(remindersFor('s1'), hasLength(1));
      expect(remindersFor('i1'), hasLength(1));
      expect(
        remindersFor('s1').single.id,
        reminderKey(booking.id, newSlot.id, 's1'),
      );
    });

    test('demo consultation is reminded shortly after launch', () {
      final demo = repo.seedReminderDemo();
      expect(repo.sendDueReminders(), 0);
      repo.sendDueReminders(now: DateTime.now().add(const Duration(minutes: 2)));
      expect(remindersFor('s1', demo), hasLength(1));
      expect(remindersFor('i2', demo), hasLength(1));
    });
  });

  testWidgets('Alerts shows an upcoming-consultation reminder', (tester) async {
    final repo = InMemoryBookingRepository();
    final demo = repo.seedReminderDemo(startsIn: const Duration(minutes: 20));
    expect(repo.sendDueReminders(), 2);
    final state = AppState(repo);
    addTearDown(state.dispose);
    await state.signInDemo(repo.userById('s1')!);

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: const MaterialApp(home: Scaffold(body: NotificationsScreen())),
      ),
    );
    await tester.pumpAndSettle();

    final reminder = repo
        .notificationsFor('s1')
        .firstWhere((n) => n.isReminder && n.bookingId == demo.id);
    expect(find.text(reminder.message), findsOneWidget);
    expect(find.byIcon(Icons.alarm_on), findsOneWidget);
    expect(find.textContaining('Upcoming consultation'), findsOneWidget);
  });
}
