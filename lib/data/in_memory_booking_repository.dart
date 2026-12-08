import 'dart:async';
import 'dart:typed_data';

import '../core/format.dart';
import '../models/app_notification.dart';
import '../models/app_user.dart';
import '../models/booking.dart';
import '../models/booking_attachment.dart';
import '../models/booking_change_policy.dart';
import '../models/consultation_reminder.dart';
import '../models/instructor_availability.dart';
import '../models/slot.dart';
import 'availability_publication.dart';
import 'booking_repository.dart';

/// In-memory implementation with demo data. Resets when the app restarts.
class InMemoryBookingRepository implements BookingRepository {
  InMemoryBookingRepository() {
    _seed();
  }

  static const _password = 'demo123';
  static const _logins = {
    'ana@demo.test': 's1',
    'ben@demo.test': 's2',
    'carla@demo.test': 's3',
    'reyes@demo.test': 'i1',
    'santos@demo.test': 'i2',
    'delacruz@demo.test': 'i3',
  };

  final List<AppUser> _users = const [
    AppUser(
      id: 's1',
      name: 'Ana Villanueva',
      role: UserRole.student,
      department: 'BS Information Technology',
    ),
    AppUser(
      id: 's2',
      name: 'Ben Ramos',
      role: UserRole.student,
      department: 'BS Information Technology',
    ),
    AppUser(
      id: 's3',
      name: 'Carla Mendoza',
      role: UserRole.student,
      department: 'BS Information Technology',
    ),
    AppUser(
      id: 'i1',
      name: 'Prof. Reyes',
      role: UserRole.instructor,
      department: 'IT Department',
    ),
    AppUser(
      id: 'i2',
      name: 'Prof. Santos',
      role: UserRole.instructor,
      department: 'IT Department',
    ),
    AppUser(
      id: 'i3',
      name: 'Prof. Dela Cruz',
      role: UserRole.instructor,
      department: 'IT Department',
    ),
  ];

  final List<Slot> _slots = [];
  final List<Booking> _bookings = [];
  final Map<String, Uint8List> _attachments = {};
  final Map<String, String> _sessionNotes = {};
  final List<AppNotification> _notifications = [];
  final Set<String> _sentReminders = {};
  final Map<String, InstructorAvailability> _availability = {};
  final _changes = StreamController<void>.broadcast();
  AppUser? _current;
  int _idCounter = 100;

  String _nextId(String prefix) => '$prefix${_idCounter++}';

  // ---------------------------------------------------------------- auth

  @override
  Stream<void> get changes => _changes.stream;

  @override
  String? get loginHint =>
      'Demo logins (password: $_password):\n${_logins.keys.join(', ')}';

  @override
  Future<AppUser?> restoreSession() async => _current;

  @override
  Future<AppUser> signIn(String email, String password) async {
    final id = _logins[email.trim().toLowerCase()];
    if (id == null || password != _password) {
      throw AuthFailure('Wrong email or password.');
    }
    _current = userById(id);
    return _current!;
  }

  @override
  Future<AppUser> signInDemo(String userId) async {
    final user = userById(userId);
    if (user == null) throw AuthFailure('Demo account not found.');
    _current = user;
    return user;
  }

  @override
  Future<void> signOut() async => _current = null;

  @override
  Future<void> sendPasswordReset(String email) async {
    throw AuthFailure('Password reset is available in Firebase mode.');
  }

  // ---------------------------------------------------------------- seed

  void _seed() {
    final today = DateTime.now();
    for (final inst in instructors) {
      for (final schedule in InstructorAvailability.defaults(inst.id)) {
        _availability['${inst.id}_${schedule.weekday}'] = schedule;
      }

      for (var dayOffset = 1; dayOffset <= 28; dayOffset++) {
        final day = DateTime(today.year, today.month, today.day + dayOffset);
        final schedule = _availability['${inst.id}_${day.weekday}']!;
        if (!schedule.isAvailable) continue;

        for (
          var minute = schedule.startMinute;
          minute + schedule.slotMinutes <= schedule.endMinute;
          minute += schedule.slotMinutes
        ) {
          final start = DateTime(
            day.year,
            day.month,
            day.day,
            minute ~/ 60,
            minute % 60,
          );
          _slots.add(
            Slot(
              id: 'slot_${inst.id}_${dayOffset}_$minute',
              instructorId: inst.id,
              start: start,
              end: start.add(Duration(minutes: schedule.slotMinutes)),
            ),
          );
        }
      }
    }

    // Demo bookings so the queue and review screens aren't empty.
    _seedBooking(
      's2',
      _slotAt('i1', 1, 9 * 60),
      'Grade discussion for Quiz 2',
      BookingStatus.confirmed,
    );
    _seedBooking(
      's3',
      _slotAt('i1', 1, 9 * 60 + 30),
      'Excuse for missed assignment',
      BookingStatus.pending,
    );
    _seedBooking(
      's1',
      _slotAt('i1', 1, 10 * 60),
      'Follow-up consultation',
      BookingStatus.changeRequested,
      changeRequestedBy: 'i1',
      changeReason:
          'I have an urgent faculty commitment and need to cancel this appointment.',
    );
    _seedBooking(
      's1',
      _slotAt('i2', 2, 9 * 60),
      'Help with database normalization',
      BookingStatus.pending,
    );
    _seedBooking(
      's2',
      _slotAt('i2', 2, 9 * 60 + 30),
      'Project proposal review',
      BookingStatus.confirmed,
    );
    _seedBooking(
      's3',
      _slotAt('i3', 3, 9 * 60),
      'Guidance on mobile app testing',
      BookingStatus.pending,
    );
    _seedBooking(
      's1',
      _slotAt('i3', 3, 9 * 60 + 30),
      'Capstone project check-in',
      BookingStatus.confirmed,
    );
  }

  String _slotAt(String instructorId, int businessDayNumber, int minute) =>
      (_slots
              .where(
                (slot) =>
                    slot.instructorId == instructorId &&
                    slot.start.weekday <= DateTime.friday &&
                    slot.start.hour * 60 + slot.start.minute == minute,
              )
              .toList()
            ..sort((a, b) => a.start.compareTo(b.start)))
          .elementAt(businessDayNumber - 1)
          .id;

  Booking _seedBooking(
    String studentId,
    String slotId,
    String topic,
    BookingStatus status, {
    String? changeRequestedBy,
    String? changeReason,
  }) {
    final slot = slotById(slotId)!;
    slot.isLocked = true;
    slot.inQueue = true;
    final booking =
        Booking(
            id: _nextId('b'),
            studentId: studentId,
            instructorId: slot.instructorId,
            slotId: slotId,
            topic: topic,
            status: status,
            createdAt: DateTime.now(),
          )
          ..statusBeforeCancel = status == BookingStatus.cancelRequested
              ? BookingStatus.confirmed
              : status
          ..changeRequestedBy = changeRequestedBy
          ..changeReason = changeReason
          ..changeEmergency = status == BookingStatus.changeRequested && changeReason != null
          ..statusBeforeChange = status == BookingStatus.changeRequested
              ? BookingStatus.confirmed
              : status;
    _bookings.add(booking);
    if (status == BookingStatus.changeRequested &&
        changeRequestedBy != null &&
        changeReason != null) {
      final recipientId = changeRequestedBy == studentId
          ? slot.instructorId
          : studentId;
      _notify(
        recipientId,
        '${_name(changeRequestedBy)} requested to cancel the appointment. '
        'Reason: $changeReason',
      );
      _notify(
        changeRequestedBy,
        'Your cancellation request was sent to ${_name(recipientId)} for approval.',
      );
    }
    return booking;
  }

  // --------------------------------------------------------------- users

  @override
  List<AppUser> get users => List.unmodifiable(_users);

  @override
  List<AppUser> get instructors =>
      _users.where((u) => u.role == UserRole.instructor).toList();

  @override
  AppUser? userById(String id) => _users.where((u) => u.id == id).firstOrNull;

  String _name(String userId) => userById(userId)?.name ?? 'Unknown';

  // --------------------------------------------------------------- slots

  @override
  List<Slot> slotsFor(String instructorId, {bool onlyAvailable = false}) {
    final now = DateTime.now();
    final list = _slots.where((s) {
      if (s.instructorId != instructorId) return false;
      if (onlyAvailable) return !s.isLocked && s.start.isAfter(now);
      return true;
    }).toList();
    list.sort((a, b) => a.start.compareTo(b.start));
    return list;
  }

  @override
  Slot? slotById(String id) => _slots.where((s) => s.id == id).firstOrNull;

  @override
  List<InstructorAvailability> availabilityFor(String instructorId) =>
      List.unmodifiable([
        for (final fallback in InstructorAvailability.defaults(instructorId))
          _availability['${instructorId}_${fallback.weekday}'] ?? fallback,
      ]);

  @override
  Future<int> saveAvailability(InstructorAvailability availability) async {
    final plan = AvailabilityPublication(
      availability,
      DateTime.now(),
    ).plan(_slots);
    _slots.removeWhere(plan.remove.contains);
    _slots.addAll([
      for (final slot in plan.add)
        Slot(
          id: _nextId('slot_'),
          instructorId: availability.instructorId,
          start: slot.start,
          end: slot.end,
        ),
    ]);
    _availability['${availability.instructorId}_${availability.weekday}'] =
        availability;
    _changes.add(null);
    return plan.bookedCount;
  }

  @override
  Future<Slot> addSlot(
    String instructorId,
    DateTime start,
    DateTime end,
  ) async {
    final overlaps = _slots.any(
      (s) =>
          s.instructorId == instructorId &&
          s.start.isBefore(end) &&
          start.isBefore(s.end),
    );
    if (overlaps) {
      throw SlotUnavailableException('That time overlaps an existing slot.');
    }
    final slot = Slot(
      id: _nextId('slot_'),
      instructorId: instructorId,
      start: start,
      end: end,
    );
    _slots.add(slot);
    return slot;
  }

  @override
  Future<void> updateSlot(String slotId, DateTime start, DateTime end) async {
    final slot = slotById(slotId);
    if (slot == null) return;
    if (slot.isLocked) {
      throw SlotUnavailableException('This slot is booked. Cancel the booking first.');
    }
    final overlaps = _slots.any(
      (other) =>
          other.id != slotId &&
          other.instructorId == slot.instructorId &&
          other.start.isBefore(end) &&
          start.isBefore(other.end),
    );
    if (overlaps) {
      throw SlotUnavailableException('That time overlaps an existing slot.');
    }
    slot.start = start;
    slot.end = end;
  }

  @override
  Future<void> removeSlot(String slotId) async {
    final slot = slotById(slotId);
    if (slot == null) return;
    if (slot.isLocked) {
      throw SlotUnavailableException(
        'This slot is booked. Cancel the booking first.',
      );
    }
    _slots.remove(slot);
  }

  // ------------------------------------------------------------ bookings

  Booking _booking(String id) => _bookings.firstWhere((b) => b.id == id);

  DateTime _slotStart(Booking b) => slotById(b.slotId)?.start ?? b.createdAt;

  @override
  List<Booking> bookingsForStudent(String studentId) {
    final list = _bookings.where((b) => b.studentId == studentId).toList();
    list.sort((a, b) => _slotStart(a).compareTo(_slotStart(b)));
    return list;
  }

  @override
  List<Booking> bookingsForInstructor(String instructorId) {
    final list = _bookings
        .where((b) => b.instructorId == instructorId)
        .toList();
    list.sort((a, b) => _slotStart(a).compareTo(_slotStart(b)));
    return list;
  }

  @override
  String newBookingId() => _nextId('b');

  @override
  Future<Uint8List> readAttachment(Booking booking) async {
    final saved = _bookings
        .where((entry) => entry.id == booking.id)
        .firstOrNull;
    if (saved == null ||
        _current?.role != UserRole.instructor ||
        saved.instructorId != _current?.id) {
      throw const AttachmentFailure(
        'You do not have access to this attachment.',
      );
    }
    final bytes = _attachments[saved.id];
    if (bytes == null) {
      throw const AttachmentFailure('This booking has no attachment.');
    }
    return Uint8List.fromList(bytes);
  }

  @override
  Future<Booking> book({
    required String studentId,
    required String slotId,
    required String topic,
    String? requestId,
    BookingAttachment? attachment,
  }) async {
    final existing = _bookings
        .where((booking) => booking.id == requestId)
        .firstOrNull;
    if (existing != null) {
      if (existing.studentId == studentId) return existing;
      throw SlotUnavailableException();
    }
    final slot = slotById(slotId);
    if (slot == null || slot.isLocked) throw SlotUnavailableException();
    slot.isLocked = true;
    slot.inQueue = true;
    final bookingId = requestId ?? newBookingId();
    final booking = Booking(
      id: bookingId,
      studentId: studentId,
      instructorId: slot.instructorId,
      slotId: slotId,
      topic: topic,
      fileName: attachment?.name,
      attachmentPath: attachment == null ? null : 'mock-attachments/$bookingId',
      createdAt: DateTime.now(),
    );
    _bookings.add(booking);
    if (attachment != null) {
      _attachments[booking.id] = Uint8List.fromList(attachment.bytes);
    }
    _notify(
      slot.instructorId,
      'New request from ${_name(studentId)} for ${fmtDateTime(slot.start)}.',
    );
    _notify(
      studentId,
      'Request sent to ${_name(slot.instructorId)} for ${fmtDateTime(slot.start)}. Waiting for approval.',
    );
    return booking;
  }

  @override
  Future<void> requestBookingChange({
    required String bookingId,
    required String requesterId,
    required String reason,
    String? proposedSlotId,
    bool emergency = false,
    String? counterProposalSlotId,
  }) async {
    final b = _booking(bookingId);
    final counter = counterProposalSlotId != null;
    if (counter ? (b.status != BookingStatus.changeRequested ||
        b.proposedSlotId != counterProposalSlotId || b.changeRequestedBy == requesterId ||
        proposedSlotId == null || proposedSlotId == counterProposalSlotId)
        : (b.status != BookingStatus.pending && b.status != BookingStatus.confirmed)) {
      throw StateError('This booking cannot be changed right now.');
    }
    if (requesterId != b.studentId && requesterId != b.instructorId) {
      throw StateError('Only the student or instructor can request a change.');
    }
    final reasonError = bookingChangeReasonError(reason);
    if (reasonError != null) throw StateError(reasonError);
    final currentSlot = slotById(b.slotId);
    if (currentSlot == null || (proposedSlotId == null
        ? !canRequestCancellation(currentSlot.start, emergency: emergency)
        : emergency || !isBeforeBookingChangeCutoff(currentSlot.start))) {
      throw StateError(proposedSlotId == null ? cancellationPolicyMessage :
        'Rescheduling must be requested more than 3 hours before the appointment.');
    }
    final oldProposal = counterProposalSlotId == null ? null : slotById(counterProposalSlotId);
    if (counter && (oldProposal == null || !oldProposal.isLocked || oldProposal.inQueue)) {
      throw StateError('The previous proposal is no longer reserved.');
    }

    Slot? proposedSlot;
    if (proposedSlotId != null) {
      proposedSlot = slotById(proposedSlotId);
      if (proposedSlot == null ||
          proposedSlot.instructorId != b.instructorId ||
          proposedSlot.isLocked ||
          !isBeforeBookingChangeCutoff(proposedSlot.start)) {
        throw SlotUnavailableException(
          'That instructor time is no longer available.',
        );
      }
      proposedSlot.isLocked = true;
      proposedSlot.inQueue = false;
    }

    if (oldProposal != null) _release(oldProposal);
    if (!counter) b.statusBeforeChange = b.status;
    b.status = BookingStatus.changeRequested;
    b.changeRequestedBy = requesterId;
    b.changeReason = reason.trim();
    b.changeEmergency = emergency;
    b.proposedSlotId = proposedSlotId;
    final recipientId = requesterId == b.studentId
        ? b.instructorId
        : b.studentId;
    final action = proposedSlot == null
        ? (emergency ? 'cancel the appointment due to an emergency' : 'cancel the appointment')
        : 'reschedule to ${fmtDateTime(proposedSlot.start)}';
    _notify(
      recipientId,
      '${_name(requesterId)} requested to $action. Reason: ${b.changeReason}',
    );
    _notify(
      requesterId,
      'Your request to $action was sent to ${_name(recipientId)} for approval.',
    );
  }

  @override
  Future<void> reviewBookingChange({
    required String bookingId,
    required String reviewerId,
    required bool approve,
    String? expectedSlotId,
    bool verifyProposal = false,
  }) async {
    final b = _booking(bookingId);
    if (b.status != BookingStatus.changeRequested) {
      throw StateError('There is no pending booking change to review.');
    }
    if (reviewerId != b.studentId && reviewerId != b.instructorId ||
        reviewerId == b.changeRequestedBy) {
      throw StateError('Only the other participant can review this request.');
    }
    if (verifyProposal && b.proposedSlotId != expectedSlotId) {
      throw StateError('The proposal has changed. Review the new time first.');
    }
    final currentSlot = slotById(b.slotId);
    if (currentSlot == null) {
      throw StateError('The original appointment slot could not be found.');
    }
    final proposedSlot = b.proposedSlotId == null
        ? null
        : slotById(b.proposedSlotId!);
    if (b.proposedSlotId != null && proposedSlot == null) {
      throw StateError('The proposed appointment slot could not be found.');
    }
    if (approve && (proposedSlot == null
        ? !canRequestCancellation(currentSlot.start, emergency: b.changeEmergency)
        : !isBeforeBookingChangeCutoff(currentSlot.start) ||
          !isBeforeBookingChangeCutoff(proposedSlot.start))) {
      throw StateError(proposedSlot == null ? cancellationPolicyMessage :
        'Rescheduling requires more than 3 hours before both appointments.');
    }

    final requesterId = b.changeRequestedBy!;
    final action = proposedSlot == null
        ? 'cancellation'
        : 'reschedule to ${fmtDateTime(proposedSlot.start)}';
    if (approve) {
      if (proposedSlot == null) {
        b.status = BookingStatus.canceled;
        b.cancellationReason = b.changeReason;
        _release(currentSlot);
      } else {
        _release(currentSlot);
        b.slotId = proposedSlot.id;
        b.status = BookingStatus.confirmed;
        proposedSlot.inQueue = true;
      }
    } else {
      if (proposedSlot != null) _release(proposedSlot);
      b.status = b.statusBeforeChange;
    }
    b.changeRequestedBy = null;
    b.changeReason = null;
    b.changeEmergency = false;
    b.proposedSlotId = null;

    final response = approve ? 'approved' : 'declined';
    final message = '${_name(reviewerId)} $response your $action request.';
    _notify(requesterId, message);
    _notify(reviewerId, 'You $response the $action request.');
  }

  // --------------------------------------------------- instructor actions

  void _release(Slot slot) {
    slot.isLocked = false;
    slot.inQueue = false;
  }

  @override
  Future<void> reviewRequest(String bookingId, {required bool approve}) async {
    final b = _booking(bookingId);
    if (b.status != BookingStatus.pending) return;
    final slot = slotById(b.slotId)!;
    if (approve) {
      b.status = BookingStatus.confirmed;
      _notify(
        b.studentId,
        '${_name(b.instructorId)} approved your consultation on ${fmtDateTime(slot.start)}.',
      );
    } else {
      b.status = BookingStatus.rejected;
      _release(slot);
      _notify(
        b.studentId,
        '${_name(b.instructorId)} declined your request for ${fmtDateTime(slot.start)}.',
      );
    }
  }

  @override
  Future<void> reviewCancellation(
    String bookingId, {
    required bool approve,
  }) async {
    final b = _booking(bookingId);
    if (b.status != BookingStatus.cancelRequested) return;
    final slot = slotById(b.slotId)!;
    if (approve && !canCancelNormally(slot.start)) throw StateError(cancellationPolicyMessage);
    if (approve) {
      b.status = BookingStatus.canceled;
      _release(slot);
      _notify(
        b.studentId,
        '${_name(b.instructorId)} approved your cancellation for ${fmtDateTime(slot.start)}.',
      );
      _notify(
        b.instructorId,
        'You approved ${_name(b.studentId)} cancellation for ${fmtDateTime(slot.start)}.',
      );
    } else {
      b.status = b.statusBeforeCancel;
      _notify(
        b.studentId,
        '${_name(b.instructorId)} declined your cancellation for ${fmtDateTime(slot.start)}. The booking stays.',
      );
      _notify(
        b.instructorId,
        'You declined ${_name(b.studentId)} cancellation for ${fmtDateTime(slot.start)}.',
      );
    }
  }

  @override
  Future<void> cancelConsultation(String bookingId, {required String reason}) async {
    final b = _booking(bookingId);
    if (_current?.role != UserRole.instructor || _current?.id != b.instructorId) {
      throw StateError('Only the assigned instructor can cancel this consultation.');
    }
    final normalized = reason.trim();
    final error = bookingChangeReasonError(normalized);
    if (error != null) throw StateError(error);
    if (b.status == BookingStatus.canceled && b.cancellationReason != null) return;
    if (b.status != BookingStatus.confirmed) {
      throw StateError('Only confirmed consultations can be canceled directly.');
    }
    final slot = slotById(b.slotId);
    if (slot == null || !slot.isLocked || !slot.inQueue || slot.instructorId != b.instructorId) {
      throw StateError('The consultation slot is no longer reserved for this booking.');
    }
    if (!canCancelNormally(slot.start)) {
      throw StateError(cancellationPolicyMessage);
    }
    b.status = BookingStatus.canceled;
    b.cancellationReason = normalized;
    _release(slot);
    _notify(b.studentId, 'Your instructor canceled your consultation. Reason: $normalized');
  }

  @override
  Future<void> markCompleted(String bookingId, {required String notes}) async {
    final b = _booking(bookingId);
    _requireAssignedInstructor(b);
    if (b.status == BookingStatus.completed) return;
    if (b.status != BookingStatus.confirmed) {
      throw StateError('Only confirmed consultations can be completed.');
    }
    final text = notes.trim();
    if (text.length > maxSessionNotesLength) {
      throw ArgumentError('Session notes are too long.');
    }
    _sessionNotes[b.id] = text;
    b.status = BookingStatus.completed;
    slotById(b.slotId)?.inQueue = false;
    _notify(
      b.studentId,
      'Your consultation with ${_name(b.instructorId)} is marked completed.',
    );
  }

  @override
  Future<String?> readSessionNotes(String bookingId) async {
    _requireAssignedInstructor(_booking(bookingId));
    return _sessionNotes[bookingId];
  }

  void _requireAssignedInstructor(Booking booking) {
    if (_current?.role != UserRole.instructor || _current?.id != booking.instructorId) {
      throw StateError('Only the assigned instructor can access session notes.');
    }
  }

  // --------------------------------------------------------------- queue

  @override
  List<Slot> queueFor(String instructorId, DateTime day) {
    final list = _bookings
        .where(
          (b) =>
              b.instructorId == instructorId &&
              b.status.isActive &&
              sameDay(_slotStart(b), day),
        )
        .map((b) => slotById(b.slotId))
        .whereType<Slot>()
        .toList();
    list.sort((a, b) => a.start.compareTo(b.start));
    return list;
  }

  @override
  int queuePosition(String bookingId) {
    final b = _booking(bookingId);
    if (!b.status.isActive) return 0;
    final slot = slotById(b.slotId);
    if (slot == null) return 0;
    final queue = queueFor(b.instructorId, slot.start);
    return queue.indexWhere((s) => s.id == slot.id) + 1;
  }

  // ------------------------------------------------------------ reminders

  /// Mock stand-in for `tools/reminder_worker.mjs`: sends each due reminder
  /// once per recipient as an in-app notification. Returns how many were sent.
  /// `main.dart` calls this periodically in mock mode; tests pass [now].
  int sendDueReminders({DateTime? now, Duration lead = defaultReminderLead}) {
    final at = now ?? DateTime.now();
    var sent = 0;
    for (final plan in planDueReminders(
      bookings: _bookings,
      slotById: slotById,
      now: at,
      lead: lead,
    )) {
      if (!_sentReminders.add(plan.key)) continue;
      _notifications.add(
        AppNotification(
          id: plan.key,
          userId: plan.userId,
          message: reminderMessage(
            otherName: _name(plan.otherUserId),
            start: plan.slot.start,
            topic: plan.booking.topic,
          ),
          createdAt: at,
          kind: NotificationKind.reminder,
          bookingId: plan.booking.id,
        ),
      );
      sent++;
    }
    if (sent > 0) _changes.add(null);
    return sent;
  }

  /// Demo helper: a confirmed consultation for Ana with Prof. Santos that
  /// starts [startsIn] from now, so its reminder arrives shortly after launch.
  Booking seedReminderDemo({
    Duration startsIn = const Duration(minutes: 61),
  }) {
    final start = DateTime.now().add(startsIn);
    final slot = Slot(
      id: _nextId('slot_demo_reminder_'),
      instructorId: 'i2',
      start: start,
      end: start.add(const Duration(minutes: 30)),
    );
    _slots.add(slot);
    return _seedBooking(
      's1',
      slot.id,
      'Reminder demo consultation',
      BookingStatus.confirmed,
    );
  }

  // -------------------------------------------------------- notifications

  void _notify(String userId, String message) {
    _notifications.add(
      AppNotification(
        id: _nextId('n'),
        userId: userId,
        message: message,
        createdAt: DateTime.now(),
      ),
    );
  }

  @override
  List<AppNotification> notificationsFor(String userId) {
    final list = _notifications.where((n) => n.userId == userId).toList();
    list.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return list;
  }

  @override
  int unreadCount(String userId) =>
      _notifications.where((n) => n.userId == userId && !n.read).length;

  @override
  Future<void> markAllRead(String userId) async {
    for (final n in _notifications) {
      if (n.userId == userId) n.read = true;
    }
  }

}
