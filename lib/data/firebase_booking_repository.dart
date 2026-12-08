import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;

import '../core/format.dart';
import '../models/app_notification.dart';
import '../models/app_user.dart';
import '../models/booking.dart';
import '../models/booking_attachment.dart';
import '../models/booking_change_policy.dart';
import '../models/instructor_availability.dart';
import '../models/slot.dart';
import 'availability_publication.dart';
import 'booking_repository.dart';

/// Firebase (Auth + Cloud Firestore) implementation.
///
/// After login it opens Firestore listeners and keeps the results in memory,
/// so the synchronous reads in the contract stay instant. Every snapshot
/// emits on [changes], which makes AppState refresh the screens.
///
/// Collections: users, slots, bookings, notifications (see firestore.rules).
/// Times are stored as UTC Timestamps; `Timestamp.toDate()` returns local time.
class FirebaseBookingRepository implements BookingRepository {
  FirebaseBookingRepository({
    FirebaseAuth? auth,
    FirebaseFirestore? db,
    FirebaseStorage? storage,
    Uri? storageEmulator,
  })
    : _auth = auth ?? FirebaseAuth.instance,
      _db = db ?? FirebaseFirestore.instance,
      _configuredStorage = storage,
      _storageOrigin = storageEmulator ?? Uri.https('firebasestorage.googleapis.com');

  final FirebaseAuth _auth;
  final FirebaseFirestore _db;
  final FirebaseStorage? _configuredStorage;
  final Uri _storageOrigin;
  FirebaseStorage get _storage => _configuredStorage ?? FirebaseStorage.instance;

  final _changes = StreamController<void>.broadcast();
  final List<StreamSubscription<dynamic>> _subs = [];

  List<AppUser> _users = [];
  List<Slot> _slots = [];
  List<Booking> _bookings = [];
  List<AppNotification> _notifications = [];
  List<InstructorAvailability> _availability = [];

  @override
  Stream<void> get changes => _changes.stream;

  @override
  String? get loginHint => null;

  // ---------------------------------------------------------------- auth

  @override
  Future<AppUser?> restoreSession() async {
    final fbUser = await _auth.authStateChanges().first;
    if (fbUser == null) {
      await _stopSync();
      return null;
    }
    return _loadProfile(fbUser);
  }

  @override
  Future<AppUser> signIn(String email, String password) async {
    try {
      final cred = await _auth.signInWithEmailAndPassword(email: email.trim(), password: password);
      return await _loadProfile(cred.user!);
    } on FirebaseAuthException catch (e) {
      throw AuthFailure(_authMessage(e.code));
    }
  }

  @override
  Future<void> signOut() async {
    await _stopSync();
    await _auth.signOut();
  }

  @override
  Future<void> sendPasswordReset(String email) async {
    try {
      await _auth.sendPasswordResetEmail(email: email.trim());
    } on FirebaseAuthException catch (error) {
      // SDKs without email-enumeration protection can report unknown accounts.
      if (error.code == 'user-not-found' || error.code == 'user-disabled') return;
      throw AuthFailure(switch (error.code) {
        'network-request-failed' => 'Check your connection and try again.',
        'too-many-requests' => 'Too many attempts. Wait a moment and try again.',
        'invalid-email' => 'Enter a valid email address.',
        _ => 'Could not send the reset email. Please try again.',
      });
    }
  }

  String _authMessage(String code) => switch (code) {
    'invalid-credential' ||
    'wrong-password' ||
    'user-not-found' ||
    'invalid-email' => 'Wrong email or password.',
    'user-disabled' => 'This account has been disabled.',
    'too-many-requests' => 'Too many attempts. Try again later.',
    'network-request-failed' => 'No connection. Check your internet and try again.',
    _ => 'Could not sign in. Please try again.',
  };

  Future<AppUser> _loadProfile(User fbUser) async {
    await _stopSync();
    try {
      const server = GetOptions(source: Source.server);
      final link = await _db.collection('authProfiles').doc(fbUser.uid).get(server);
      final profileId = link.data()?['profileId'];
      if (profileId is! String || profileId.isEmpty || profileId.contains('/')) {
        throw ProfileFailure('No profile is linked to this account. Contact your administrator.');
      }
      final doc = await _db.collection('users').doc(profileId).get(server);
      if (!doc.exists || doc.data()?['active'] == false) {
        throw ProfileFailure('This profile is missing or inactive. Contact your administrator.');
      }
      final me = _userFrom(doc, authUid: fbUser.uid);
      if (me == null) {
        throw ProfileFailure('This profile has an unsupported role. Contact your administrator.');
      }
      if (me.role != UserRole.admin) await _startSync(me);
      return me;
    } on ProfileFailure {
      rethrow;
    } catch (_) {
      await _stopSync();
      throw ProfileFailure('Could not load your profile. Check your connection and retry.');
    }
  }

  // ---------------------------------------------------------------- sync

  Future<void> _startSync(AppUser me) async {
    final byMe = me.role == UserRole.student ? 'studentId' : 'instructorId';
    final listeners = <Future<void>>[
      _listen(_db.collection('users'), (snap) {
        _users = snap.docs
            .where((d) => d.data()['active'] != false)
            .map(_userFrom)
            .whereType<AppUser>()
            .toList();
        _availability = [
          for (final doc in snap.docs)
            if (doc.data()['role'] == 'instructor')
              if (doc.data()['availabilitySchedules'] case final Map<String, dynamic> schedules)
                for (final entry in schedules.entries)
                  if (int.tryParse(entry.key) case final int weekday)
                    if (entry.value case final Map<String, dynamic> values)
                      if (weekday >= DateTime.monday && weekday <= DateTime.sunday)
                        _availabilityFrom(doc.id, weekday, values),
        ];
      }),
      _listen(_db.collection('slots'), (snap) {
        _slots = snap.docs.map(_slotFrom).toList();
      }),
      _listen(_db.collection('bookings').where(byMe, isEqualTo: me.id), (snap) {
        _bookings = snap.docs.map(_bookingFrom).toList();
      }),
      _listen(_db.collection('notifications').where('userId', isEqualTo: me.id), (snap) {
        _notifications = snap.docs.map(_notificationFrom).toList();
      }),
    ];
    await Future.wait(listeners, eagerError: true).timeout(const Duration(seconds: 20));
  }

  Future<void> _stopSync() async {
    final cancellations = _subs.map((sub) => sub.cancel()).toList();
    _subs.clear();
    _users = [];
    _slots = [];
    _bookings = [];
    _notifications = [];
    _availability = [];
    await Future.wait(cancellations);
  }

  /// Subscribes to a query. The returned future completes after the first
  /// snapshot, so login can wait until data is ready.
  Future<void> _listen(
    Query<Map<String, dynamic>> query,
    void Function(QuerySnapshot<Map<String, dynamic>> snap) apply,
  ) {
    final first = Completer<void>();
    _subs.add(
      query.snapshots(includeMetadataChanges: true).listen(
        (snap) {
          if (!first.isCompleted && snap.metadata.isFromCache) return;
          try {
            apply(snap);
            _changes.add(null);
            if (!first.isCompleted) first.complete();
          } catch (error, stackTrace) {
            if (!first.isCompleted) first.completeError(error, stackTrace);
          }
        },
        onError: (Object e) {
          debugPrint('Firestore listener error: $e');
          if (!first.isCompleted) first.completeError(e);
        },
      ),
    );
    return first.future;
  }

  // ------------------------------------------------------------- parsing

  AppUser? _userFrom(DocumentSnapshot<Map<String, dynamic>> d, {String? authUid}) {
    final m = d.data();
    if (m == null) return null;
    final role = switch (m['role']) {
      'student' => UserRole.student,
      'instructor' => UserRole.instructor,
      'admin' => UserRole.admin,
      _ => null,
    };
    if (role == null) return null;
    return AppUser(
      id: d.id,
      name: m['name'] as String? ?? 'Unknown',
      role: role,
      department: m['department'] as String? ?? '',
      authUid: authUid,
    );
  }

  Slot _slotFrom(DocumentSnapshot<Map<String, dynamic>> d) {
    final m = d.data()!;
    return Slot(
      id: d.id,
      instructorId: m['instructorId'] as String,
      start: (m['start'] as Timestamp).toDate(),
      end: (m['end'] as Timestamp).toDate(),
      isLocked: m['isLocked'] == true,
      inQueue: m['inQueue'] == true,
    );
  }

  BookingStatus _status(Object? v, BookingStatus fallback) =>
      BookingStatus.values.where((s) => s.name == v).firstOrNull ?? fallback;

  Booking _bookingFrom(DocumentSnapshot<Map<String, dynamic>> d) {
    final m = d.data()!;
    return Booking(
        id: d.id,
        studentId: m['studentId'] as String,
        instructorId: m['instructorId'] as String,
        slotId: m['slotId'] as String,
        topic: m['topic'] as String? ?? '',
        fileName: m['fileName'] as String?,
        attachmentPath: m['attachmentPath'] as String?,
        createdAt: (m['createdAt'] as Timestamp).toDate(),
        status: _status(m['status'], BookingStatus.pending),
      )
      ..statusBeforeCancel = _status(m['statusBeforeCancel'], BookingStatus.confirmed)
      ..cancellationReason = m['cancellationReason'] as String?
      ..changeRequestedBy = m['changeRequestedBy'] as String?
      ..changeReason = m['changeReason'] as String?
      ..changeEmergency = m['changeEmergency'] == true
      ..proposedSlotId = m['proposedSlotId'] as String?
      ..statusBeforeChange = _status(m['statusBeforeChange'], BookingStatus.confirmed);
  }

  InstructorAvailability _availabilityFrom(
    String instructorId,
    int weekday,
    Map<String, dynamic> data,
  ) {
    return InstructorAvailability(
      instructorId: instructorId,
      weekday: weekday,
      isAvailable: data['isAvailable'] as bool? ?? false,
      startMinute: data['startMinute'] as int? ?? InstructorAvailability.defaultStartMinute,
      endMinute: data['endMinute'] as int? ?? InstructorAvailability.defaultEndMinute,
      slotMinutes: data['slotMinutes'] as int? ?? InstructorAvailability.defaultSlotMinutes,
    );
  }

  AppNotification _notificationFrom(DocumentSnapshot<Map<String, dynamic>> d) {
    final m = d.data()!;
    return AppNotification(
      id: d.id,
      userId: m['userId'] as String,
      message: m['message'] as String? ?? '',
      createdAt: (m['createdAt'] as Timestamp).toDate(),
      read: m['read'] == true,
      kind: m['type'] == 'reminder'
          ? NotificationKind.reminder
          : NotificationKind.update,
      bookingId: m['bookingId'] as String?,
    );
  }

  // --------------------------------------------------------------- users

  @override
  List<AppUser> get users => List.unmodifiable(_users);

  @override
  List<AppUser> get instructors => _users.where((u) => u.role == UserRole.instructor).toList();

  @override
  AppUser? userById(String id) => _users.where((u) => u.id == id).firstOrNull;

  String _name(String userId) => userById(userId)?.name ?? 'Unknown';

  // --------------------------------------------------------------- slots

  DocumentReference<Map<String, dynamic>> _slotRef(String id) => _db.collection('slots').doc(id);

  DocumentReference<Map<String, dynamic>> _bookingRef(String id) =>
      _db.collection('bookings').doc(id);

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
  List<InstructorAvailability> availabilityFor(String instructorId) {
    final savedByDay = {
      for (final entry in _availability)
        if (entry.instructorId == instructorId) entry.weekday: entry,
    };
    return List.unmodifiable([
      for (final fallback in InstructorAvailability.defaults(instructorId))
        savedByDay[fallback.weekday] ?? fallback,
    ]);
  }

  @override
  Future<int> saveAvailability(InstructorAvailability availability) {
    final instructor = _db.collection('users').doc(availability.instructorId);
    final slots = _db.collection('slots');
    final publication = AvailabilityPublication(availability, DateTime.now());
    return _db.runTransaction((tx) async {
      // Read the instructor before discovering slots so another publication
      // invalidates this attempt and retries discovery with the new slots.
      await tx.get(instructor);
      final candidates = await slots
          .where('instructorId', isEqualTo: availability.instructorId)
          .get(const GetOptions(source: Source.server));
      // Re-read each candidate in the transaction to conflict with booking
      // writes, even if the slot looked open when the query ran.
      final current = <Slot>[];
      for (final doc in candidates.docs) {
        if (!publication.includes(_slotFrom(doc))) continue;
        final snapshot = await tx.get(doc.reference);
        if (snapshot.exists) current.add(_slotFrom(snapshot));
      }
      final plan = publication.plan(current);

      for (final slot in plan.remove) {
        tx.delete(slots.doc(slot.id));
      }
      for (final slot in plan.add) {
        tx.set(
          slots.doc(),
          _slotData(availability.instructorId, slot.start, slot.end),
        );
      }
      tx.update(instructor, {
        'availabilitySchedules.${availability.weekday}': {
          'isAvailable': availability.isAvailable,
          'startMinute': availability.startMinute,
          'endMinute': availability.endMinute,
          'slotMinutes': availability.slotMinutes,
        },
        // Force a new version even if the weekly settings stayed the same.
        'availabilityRevision': FieldValue.increment(1),
      });
      return plan.bookedCount;
    });
  }

  Map<String, dynamic> _slotData(
    String instructorId,
    DateTime start,
    DateTime end,
  ) => {
    'instructorId': instructorId,
    'start': Timestamp.fromDate(start.toUtc()),
    'end': Timestamp.fromDate(end.toUtc()),
    'isLocked': false,
    'inQueue': false,
  };

  @override
  Future<Slot> addSlot(String instructorId, DateTime start, DateTime end) async {
    final overlaps = _slots.any(
      (s) => s.instructorId == instructorId && s.start.isBefore(end) && start.isBefore(s.end),
    );
    if (overlaps) {
      throw SlotUnavailableException('That time overlaps an existing slot.');
    }
    final ref = _db.collection('slots').doc();
    await ref.set(_slotData(instructorId, start, end));
    final slot = Slot(id: ref.id, instructorId: instructorId, start: start, end: end);
    _slots.add(slot);
    _changes.add(null);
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
    await _slotRef(
      slotId,
    ).update({'start': Timestamp.fromDate(start.toUtc()), 'end': Timestamp.fromDate(end.toUtc())});
  }

  @override
  Future<void> removeSlot(String slotId) async {
    final slot = slotById(slotId);
    if (slot == null) return;
    if (slot.isLocked) {
      throw SlotUnavailableException('This slot is booked. Cancel the booking first.');
    }
    await _slotRef(slotId).delete();
    _slots.removeWhere((entry) => entry.id == slotId);
    _changes.add(null);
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
    final list = _bookings.where((b) => b.instructorId == instructorId).toList();
    list.sort((a, b) => _slotStart(a).compareTo(_slotStart(b)));
    return list;
  }

  Map<String, dynamic> _notif(String bookingId, String userId, String message) => {
    'userId': userId,
    'bookingId': bookingId,
    'message': message,
    'read': false,
    'createdAt': Timestamp.fromDate(DateTime.now().toUtc()),
  };

  DocumentReference<Map<String, dynamic>> _newNotifRef() => _db.collection('notifications').doc();

  /// Frees a slot (booking rejected, canceled or moved away).
  Map<String, dynamic> _freed(String bookingId) => {
    'isLocked': false, 'inQueue': false, 'bookingId': bookingId,
  };

  @override
  String newBookingId() => _db.collection('bookings').doc().id;

  @override
  Future<Uint8List> readAttachment(Booking booking) async {
    final path = booking.attachmentPath;
    if (path == null) {
      throw const AttachmentFailure('This booking has no attachment.');
    }

    // FlutterFire's web getData uses a bearer download URL internally. Fetch
    // media with the active Firebase ID token so Storage rules authorize it.
    final client = http.Client();
    const timeout = Duration(seconds: 30);
    try {
      final account = _auth.currentUser;
      if (account == null) {
        throw const AttachmentFailure('Sign in again to open attachments.');
      }
      const server = GetOptions(source: Source.server);
      final link = await _db.collection('authProfiles').doc(account.uid).get(server).timeout(timeout);
      final profileId = link.data()?['profileId'];
      if (profileId is! String || profileId != booking.instructorId) {
        throw const AttachmentFailure('You do not have access to this attachment.');
      }
      final profile = await _db.collection('users').doc(profileId).get(server).timeout(timeout);
      final saved = await _bookingRef(booking.id).get(server).timeout(timeout);
      if (profile.data()?['role'] != 'instructor' ||
          profile.data()?['active'] == false ||
          saved.data()?['instructorId'] != profileId ||
          saved.data()?['attachmentPath'] != path) {
        throw const AttachmentFailure('You do not have access to this attachment.');
      }
      final token = await account.getIdToken();
      if (token == null || _auth.currentUser?.uid != account.uid) {
        throw const AttachmentFailure('Sign in again to open attachments.');
      }
      final uri = _storageOrigin.replace(
        pathSegments: ['v0', 'b', _storage.bucket, 'o', path],
        queryParameters: {'alt': 'media'},
      );
      final request = http.Request('GET', uri)
        ..headers['Authorization'] = 'Firebase $token'
        ..followRedirects = false;
      final response = await client.send(request).timeout(timeout);
      if (response.statusCode != 200) {
        throw AttachmentFailure(switch (response.statusCode) {
          403 => 'You no longer have access to this attachment.',
          404 => 'This attachment is no longer available.',
          _ => 'Could not download the attachment. Please try again.',
        });
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream.timeout(timeout)) {
        if (bytes.length + chunk.length > BookingAttachment.maxBytes) {
          throw const AttachmentFailure(
            'This attachment exceeds the 10 MB limit.',
          );
        }
        bytes.add(chunk);
      }
      if (_auth.currentUser?.uid != account.uid) {
        throw const AttachmentFailure('Your session changed. Open the attachment again.');
      }
      if (bytes.isEmpty) {
        throw const AttachmentFailure('This attachment is empty.');
      }
      return bytes.takeBytes();
    } finally {
      client.close();
    }
  }

  Future<void> _discardStagedAttachment(Reference reference) async {
    try {
      await reference.delete();
    } on FirebaseException {
      // Keep the booking error if Storage is unavailable or the object committed.
    }
  }

  @override
  Future<Booking> book({
    required String studentId,
    required String slotId,
    required String topic,
    String? requestId,
    BookingAttachment? attachment,
  }) async {
    final slotRef = _slotRef(slotId);
    final bookingRef = _bookingRef(requestId ?? newBookingId());
    final createdAt = DateTime.now();
    final uid = _auth.currentUser?.uid;

    // Recover the same booking if a previous commit succeeded before its reply.
    if (attachment != null) {
      final slot = await slotRef.get(const GetOptions(source: Source.server));
      if (!slot.exists) throw SlotUnavailableException();
      if (slot.data()?['bookingId'] == bookingRef.id) {
        final existing = await bookingRef.get(
          const GetOptions(source: Source.server),
        );
        if (existing.exists && existing.data()?['studentId'] == studentId) {
          return _bookingFrom(existing);
        }
      }
      if (slot.data()?['isLocked'] == true) throw SlotUnavailableException();
    }

    Reference? staged;
    if (attachment != null) {
      if (uid == null || _auth.currentUser?.uid != uid) {
        throw const AttachmentFailure('Sign in again to upload an attachment.');
      }
      try {
        staged = _storage.ref('bookingAttachments/$uid/${bookingRef.id}');
        final upload = staged.putData(
          attachment.bytes,
          SettableMetadata(contentType: attachment.contentType),
        );
        await upload.timeout(
          const Duration(seconds: 45),
          onTimeout: () async {
            await upload.cancel();
            throw TimeoutException('Attachment upload timed out.');
          },
        );
      } catch (_) {
        throw const AttachmentFailure(
          'Could not upload the attachment. Check your connection, then retry or remove the file.',
        );
      }
    }

    // The transaction makes "check unlocked + lock + create booking" atomic,
    // so two students racing for one slot can't both win.
    try {
      return await _db.runTransaction((tx) async {
        final snap = await tx.get(slotRef);
        if (snap.data()?['bookingId'] == bookingRef.id) {
          final existing = await tx.get(bookingRef);
          if (existing.exists && existing.data()?['studentId'] == studentId) {
            return _bookingFrom(existing);
          }
        }
        if (!snap.exists || snap.data()!['isLocked'] == true) {
          throw SlotUnavailableException();
        }
        final slot = _slotFrom(snap);
        tx.update(slotRef, {
          'isLocked': true,
          'inQueue': true,
          'bookingId': bookingRef.id,
        });
        tx.set(bookingRef, {
          'studentId': studentId,
          'instructorId': slot.instructorId,
          'slotId': slotId,
          'topic': topic,
          if (attachment != null) 'fileName': attachment.name,
          if (staged != null) 'attachmentPath': staged.fullPath,
          'status': BookingStatus.pending.name,
          'statusBeforeCancel': BookingStatus.confirmed.name,
          'createdAt': Timestamp.fromDate(createdAt.toUtc()),
        });
        tx.set(
          _newNotifRef(),
          _notif(
            bookingRef.id,
            slot.instructorId,
            'New request from ${_name(studentId)} for ${fmtDateTime(slot.start)}.',
          ),
        );
        tx.set(
          _newNotifRef(),
          _notif(
            bookingRef.id,
            studentId,
            'Request sent to ${_name(slot.instructorId)} for ${fmtDateTime(slot.start)}. Waiting for approval.',
          ),
        );
        return Booking(
          id: bookingRef.id,
          studentId: studentId,
          instructorId: slot.instructorId,
          slotId: slotId,
          topic: topic,
          fileName: attachment?.name,
          attachmentPath: staged?.fullPath,
          createdAt: createdAt,
        );
      });
    } on SlotUnavailableException {
      if (staged != null) unawaited(_discardStagedAttachment(staged));
      rethrow;
    }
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
    final bookingRef = _bookingRef(bookingId);
    final proposedSlotRef = proposedSlotId == null ? null : _slotRef(proposedSlotId);
    final reasonError = bookingChangeReasonError(reason);
    if (reasonError != null) throw StateError(reasonError);

    await _db.runTransaction((tx) async {
      final bookingSnap = await tx.get(bookingRef);
      if (!bookingSnap.exists) {
        throw StateError('The appointment could not be found.');
      }
      final booking = _bookingFrom(bookingSnap);
      final currentSlotRef = _slotRef(booking.slotId);
      final currentSlotSnap = await tx.get(currentSlotRef);
      final proposedSlotSnap = proposedSlotRef == null ? null : await tx.get(proposedSlotRef);
      if (!currentSlotSnap.exists) {
        throw StateError('The appointment could not be found.');
      }

      final counter = counterProposalSlotId != null;
      if (counter ? (booking.status != BookingStatus.changeRequested ||
          booking.proposedSlotId != counterProposalSlotId || booking.changeRequestedBy == requesterId ||
          proposedSlotId == null || proposedSlotId == counterProposalSlotId)
          : (booking.status != BookingStatus.pending && booking.status != BookingStatus.confirmed)) {
        throw StateError('This booking cannot be changed right now.');
      }
      if (requesterId != booking.studentId && requesterId != booking.instructorId) {
        throw StateError('Only the student or instructor can request a change.');
      }
      final currentSlot = _slotFrom(currentSlotSnap);
      if (proposedSlotId == null
          ? !canRequestCancellation(currentSlot.start, emergency: emergency)
          : emergency || !isBeforeBookingChangeCutoff(currentSlot.start)) {
        throw StateError(proposedSlotId == null ? cancellationPolicyMessage :
          'Rescheduling must be requested more than 3 hours before the appointment.');
      }
      final oldProposalRef = counterProposalSlotId == null ? null : _slotRef(counterProposalSlotId);
      final oldProposal = oldProposalRef == null ? null : (await tx.get(oldProposalRef)).data();
      if (counter && (oldProposal == null || oldProposal['bookingId'] != bookingId ||
          oldProposal['isLocked'] != true || oldProposal['inQueue'] != false)) {
        throw StateError('The previous proposal is no longer reserved.');
      }

      Slot? proposedSlot;
      if (proposedSlotId != null) {
        if (proposedSlotSnap == null || !proposedSlotSnap.exists) {
          throw SlotUnavailableException('That instructor time is no longer available.');
        }
        proposedSlot = _slotFrom(proposedSlotSnap);
        if (proposedSlot.instructorId != booking.instructorId ||
            proposedSlot.isLocked ||
            !isBeforeBookingChangeCutoff(proposedSlot.start)) {
          throw SlotUnavailableException('That instructor time is no longer available.');
        }
        tx.update(proposedSlotRef!, {'isLocked': true, 'inQueue': false, 'bookingId': bookingId});
      }

      if (oldProposalRef != null) tx.update(oldProposalRef, _freed(bookingId));
      final recipientId = requesterId == booking.studentId
          ? booking.instructorId
          : booking.studentId;
      final action = proposedSlot == null
          ? (emergency ? 'cancel the appointment due to an emergency' : 'cancel the appointment')
          : 'reschedule to ${fmtDateTime(proposedSlot.start)}';
      final normalizedReason = reason.trim();
      tx.update(bookingRef, {
        'statusBeforeChange': (counter ? booking.statusBeforeChange : booking.status).name,
        'status': BookingStatus.changeRequested.name,
        'changeRequestedBy': requesterId,
        'changeReason': normalizedReason,
        'changeEmergency': emergency,
        'proposedSlotId': proposedSlotId,
      });
      tx.set(
        _newNotifRef(),
        _notif(
          bookingId,
          recipientId,
          '${_name(requesterId)} requested to $action. Reason: $normalizedReason',
        ),
      );
      tx.set(
        _newNotifRef(),
        _notif(
          bookingId,
          requesterId,
          'Your request to $action was sent to ${_name(recipientId)} for approval.',
        ),
      );
    });
  }

  @override
  Future<void> reviewBookingChange({
    required String bookingId,
    required String reviewerId,
    required bool approve,
    String? expectedSlotId,
    bool verifyProposal = false,
  }) async {
    final bookingRef = _bookingRef(bookingId);

    await _db.runTransaction((tx) async {
      final bookingSnap = await tx.get(bookingRef);
      if (!bookingSnap.exists) {
        throw StateError('The appointment could not be found.');
      }
      final booking = _bookingFrom(bookingSnap);
      final currentSlotRef = _slotRef(booking.slotId);
      final currentSlotSnap = await tx.get(currentSlotRef);
      if (!currentSlotSnap.exists) {
        throw StateError('The appointment could not be found.');
      }
      if (booking.status != BookingStatus.changeRequested) {
        throw StateError('There is no pending booking change to review.');
      }
      if ((reviewerId != booking.studentId && reviewerId != booking.instructorId) ||
          reviewerId == booking.changeRequestedBy) {
        throw StateError('Only the other participant can review this request.');
      }

      if (verifyProposal && booking.proposedSlotId != expectedSlotId) {
        throw StateError('The proposal has changed. Review the new time first.');
      }
      final currentSlot = _slotFrom(currentSlotSnap);
      final proposedSlotRef = booking.proposedSlotId == null
          ? null
          : _slotRef(booking.proposedSlotId!);
      final proposedSlotSnap = proposedSlotRef == null ? null : await tx.get(proposedSlotRef);
      if (booking.proposedSlotId != null &&
          (proposedSlotSnap == null || !proposedSlotSnap.exists)) {
        throw StateError('The proposed appointment slot could not be found.');
      }
      final proposedSlot = proposedSlotSnap == null ? null : _slotFrom(proposedSlotSnap);
      if (approve && (proposedSlot == null
          ? !canRequestCancellation(currentSlot.start, emergency: booking.changeEmergency)
          : !isBeforeBookingChangeCutoff(currentSlot.start) ||
            !isBeforeBookingChangeCutoff(proposedSlot.start))) {
        throw StateError(proposedSlot == null ? cancellationPolicyMessage :
          'Rescheduling requires more than 3 hours before both appointments.');
      }

      final requesterId = booking.changeRequestedBy!;
      final action = proposedSlot == null
          ? 'cancellation'
          : 'reschedule to ${fmtDateTime(proposedSlot.start)}';
      final response = approve ? 'approved' : 'declined';
      final update = <String, Object?>{
        'changeRequestedBy': null,
        'changeReason': null,
        'changeEmergency': false,
        'proposedSlotId': null,
      };
      if (approve) {
        if (proposedSlot == null) {
          update['status'] = BookingStatus.canceled.name;
          update['cancellationReason'] = booking.changeReason;
          tx.update(currentSlotRef, _freed(bookingId));
        } else {
          update
            ..['slotId'] = proposedSlot.id
            ..['status'] = BookingStatus.confirmed.name;
          tx.update(currentSlotRef, _freed(bookingId));
          tx.update(proposedSlotRef!, {'isLocked': true, 'inQueue': true, 'bookingId': bookingId});
        }
      } else {
        update['status'] = booking.statusBeforeChange.name;
        if (proposedSlotRef != null) {
          tx.update(proposedSlotRef, _freed(bookingId));
        }
      }
      tx.update(bookingRef, update);
      tx.set(
        _newNotifRef(),
        _notif(bookingId, requesterId, '${_name(reviewerId)} $response your $action request.'),
      );
      tx.set(_newNotifRef(), _notif(bookingId, reviewerId, 'You $response the $action request.'));
    });
  }

  // --------------------------------------------------- instructor actions

  @override
  Future<void> reviewRequest(String bookingId, {required bool approve}) async {
    final b = _booking(bookingId);
    if (b.status != BookingStatus.pending) return;
    final slot = slotById(b.slotId)!;
    final batch = _db.batch();
    if (approve) {
      batch
        ..update(_bookingRef(b.id), {'status': BookingStatus.confirmed.name})
        ..set(
          _newNotifRef(),
          _notif(
            b.id,
            b.studentId,
            '${_name(b.instructorId)} approved your consultation on ${fmtDateTime(slot.start)}.',
          ),
        );
    } else {
      batch
        ..update(_bookingRef(b.id), {'status': BookingStatus.rejected.name})
        ..update(_slotRef(slot.id), _freed(b.id))
        ..set(
          _newNotifRef(),
          _notif(
            b.id,
            b.studentId,
            '${_name(b.instructorId)} declined your request for ${fmtDateTime(slot.start)}.',
          ),
        );
    }
    await batch.commit();
  }

  @override
  Future<void> reviewCancellation(String bookingId, {required bool approve}) async {
    final b = _booking(bookingId);
    if (b.status != BookingStatus.cancelRequested) return;
    final slot = slotById(b.slotId)!;
    if (approve && !canCancelNormally(slot.start)) throw StateError(cancellationPolicyMessage);
    final batch = _db.batch();
    if (approve) {
      batch
        ..update(_bookingRef(b.id), {'status': BookingStatus.canceled.name})
        ..update(_slotRef(slot.id), _freed(b.id))
        ..set(
          _newNotifRef(),
          _notif(
            b.id,
            b.studentId,
            '${_name(b.instructorId)} approved your cancellation for ${fmtDateTime(slot.start)}.',
          ),
        )
        ..set(
          _newNotifRef(),
          _notif(
            b.id,
            b.instructorId,
            'You approved ${_name(b.studentId)} cancellation for ${fmtDateTime(slot.start)}.',
          ),
        );
    } else {
      batch
        ..update(_bookingRef(b.id), {'status': b.statusBeforeCancel.name})
        ..set(
          _newNotifRef(),
          _notif(
            b.id,
            b.studentId,
            '${_name(b.instructorId)} declined your cancellation for ${fmtDateTime(slot.start)}. The booking stays.',
          ),
        )
        ..set(
          _newNotifRef(),
          _notif(
            b.id,
            b.instructorId,
            'You declined ${_name(b.studentId)} cancellation for ${fmtDateTime(slot.start)}.',
          ),
        );
    }
    await batch.commit();
  }

  @override
  Future<void> cancelConsultation(String bookingId, {required String reason}) async {
    final normalized = reason.trim();
    final error = bookingChangeReasonError(normalized);
    if (error != null) throw StateError(error);
    final uid = _auth.currentUser?.uid;
    if (uid == null) throw StateError('Sign in again to cancel a consultation.');
    final bookingRef = _bookingRef(bookingId);
    final linkRef = _db.collection('authProfiles').doc(uid);
    final notificationRef = _newNotifRef();
    await _db.runTransaction((tx) async {
      final snapshot = await tx.get(bookingRef);
      final link = await tx.get(linkRef);
      if (!snapshot.exists) throw StateError('This consultation is unavailable.');
      final booking = _bookingFrom(snapshot);
      if (link.data()?['profileId'] != booking.instructorId) {
        throw StateError('Only the assigned instructor can cancel this consultation.');
      }
      // Retrying a committed direct cancellation must not notify twice.
      if (booking.status == BookingStatus.canceled && booking.cancellationReason != null) return;
      if (booking.status != BookingStatus.confirmed) {
        throw StateError('Only confirmed consultations can be canceled directly.');
      }
      final slotRef = _slotRef(booking.slotId);
      final slotSnapshot = await tx.get(slotRef);
      final slotData = slotSnapshot.data();
      if (slotData == null || slotData['bookingId'] != bookingId ||
          slotData['isLocked'] != true || slotData['inQueue'] != true ||
          slotData['instructorId'] != booking.instructorId) {
        throw StateError('The consultation slot is no longer reserved for this booking.');
      }
      if (!canCancelNormally(_slotFrom(slotSnapshot).start)) {
        throw StateError(cancellationPolicyMessage);
      }
      tx.update(bookingRef, {
        'status': BookingStatus.canceled.name,
        'cancellationReason': normalized,
      });
      tx.update(slotRef, _freed(bookingId));
      tx.set(notificationRef, _notif(bookingId, booking.studentId,
        'Your instructor canceled your consultation. Reason: $normalized'));
    });
  }

  @override
  Future<void> markCompleted(String bookingId, {required String notes}) async {
    final text = notes.trim();
    if (text.length > maxSessionNotesLength) {
      throw ArgumentError('Session notes are too long.');
    }
    final bookingRef = _bookingRef(bookingId);
    await _db.runTransaction((tx) async {
      final snapshot = await tx.get(bookingRef);
      if (!snapshot.exists) throw StateError('This consultation is unavailable.');
      final booking = _bookingFrom(snapshot);
      // A retry after a lost response preserves the previously saved notes.
      if (booking.status == BookingStatus.completed) return;
      if (booking.status != BookingStatus.confirmed) {
        throw StateError('Only confirmed consultations can be completed.');
      }
      tx.update(bookingRef, {'status': BookingStatus.completed.name});
      tx.update(_slotRef(booking.slotId), {'inQueue': false, 'bookingId': booking.id});
      tx.set(_db.collection('sessionNotes').doc(booking.id), {'text': text});
      tx.set(
        _newNotifRef(),
        _notif(
          booking.id,
          booking.studentId,
          'Your consultation with ${_name(booking.instructorId)} is marked completed.',
        ),
      );
    });
  }

  @override
  Future<String?> readSessionNotes(String bookingId) async {
    final doc = await _db.collection('sessionNotes').doc(bookingId)
        .get(const GetOptions(source: Source.server));
    return doc.data()?['text'] as String?;
  }

  // --------------------------------------------------------------- queue

  @override
  List<Slot> queueFor(String instructorId, DateTime day) {
    final list = _slots
        .where((s) => s.instructorId == instructorId && s.inQueue && sameDay(s.start, day))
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

  // -------------------------------------------------------- notifications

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
    final unread = _notifications.where((n) => n.userId == userId && !n.read).toList();
    if (unread.isEmpty) return;
    final batch = _db.batch();
    for (final n in unread) {
      batch.update(_db.collection('notifications').doc(n.id), {'read': true});
    }
    await batch.commit();
  }

  @override
  Future<AppUser> signInDemo(String userId) async {
    throw AuthFailure('Demo sign-in is available in mock mode.');
  }
}
