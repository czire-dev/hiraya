import '../core/format.dart';
import 'booking.dart';
import 'slot.dart';

/// Consultation reminder rules. Keep in step with `tools/reminders.mjs`,
/// which the trusted worker uses in Firebase mode.
///
/// - One reminder per intended recipient (student and instructor) per
///   scheduled time, keyed by booking, slot and recipient.
/// - Only meetings that are on: confirmed, or a pending change/cancellation
///   of a confirmed booking.
/// - Cancellation suppresses; rescheduling uses the new slot's time.
const defaultReminderLead = Duration(minutes: 60);

bool isReminderEligible(Booking booking) => switch (booking.status) {
  BookingStatus.confirmed => true,
  BookingStatus.changeRequested =>
    booking.statusBeforeChange == BookingStatus.confirmed,
  BookingStatus.cancelRequested =>
    booking.statusBeforeCancel == BookingStatus.confirmed,
  _ => false,
};

/// Due when the meeting has not started and starts within [lead].
bool isReminderDue(
  DateTime start,
  DateTime now, {
  Duration lead = defaultReminderLead,
}) => start.isAfter(now) && start.difference(now) <= lead;

String reminderKey(String bookingId, String slotId, String userId) =>
    'reminder_${bookingId}_${slotId}_$userId';

class PlannedReminder {
  const PlannedReminder({
    required this.key,
    required this.booking,
    required this.slot,
    required this.userId,
    required this.otherUserId,
    required this.isStudent,
  });

  final String key;
  final Booking booking;
  final Slot slot;
  final String userId;
  final String otherUserId;
  final bool isStudent;
}

List<PlannedReminder> planDueReminders({
  required Iterable<Booking> bookings,
  required Slot? Function(String slotId) slotById,
  required DateTime now,
  Duration lead = defaultReminderLead,
}) {
  final planned = <PlannedReminder>[];
  for (final booking in bookings) {
    if (!isReminderEligible(booking)) continue;
    final slot = slotById(booking.slotId);
    if (slot == null || !isReminderDue(slot.start, now, lead: lead)) continue;
    final recipients = <String>{booking.studentId, booking.instructorId};
    for (final userId in recipients) {
      final isStudent = userId == booking.studentId;
      planned.add(
        PlannedReminder(
          key: reminderKey(booking.id, slot.id, userId),
          booking: booking,
          slot: slot,
          userId: userId,
          otherUserId: isStudent ? booking.instructorId : booking.studentId,
          isStudent: isStudent,
        ),
      );
    }
  }
  return planned;
}

String reminderMessage({
  required String otherName,
  required DateTime start,
  String? topic,
}) {
  final subject = topic == null || topic.trim().isEmpty ? '' : ' (${topic.trim()})';
  return 'Reminder: your consultation with $otherName$subject starts '
      '${fmtDate(start)} at ${fmtTime(start)}.';
}
