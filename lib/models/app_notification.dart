/// What produced the notification. Reminders are written by the trusted
/// reminder worker (`tools/reminder_worker.mjs`) or the mock repository.
enum NotificationKind { update, reminder }

class AppNotification {
  AppNotification({
    required this.id,
    required this.userId,
    required this.message,
    required this.createdAt,
    this.read = false,
    this.kind = NotificationKind.update,
    this.bookingId,
  });

  final String id;
  final String userId;
  final String message;
  final DateTime createdAt;
  final NotificationKind kind;
  final String? bookingId;
  bool read;

  bool get isReminder => kind == NotificationKind.reminder;
}
