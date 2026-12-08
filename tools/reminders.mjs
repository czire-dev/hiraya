// Consultation reminders: pure planning logic plus an in-app delivery step.
//
// This module has no package imports, so it runs under plain `node --test`
// and inside the Admin-SDK worker (tools/reminder_worker.mjs). The Dart mock
// (lib/models/consultation_reminder.dart) mirrors the same rules.
//
// Rules
// - One reminder per intended recipient (student and assigned instructor) per
//   scheduled time. The notification ID is deterministic:
//   reminder_{bookingId}_{slotId}_{userId}. Delivery uses a transaction that
//   creates the document only if it does not exist, so repeated or overlapping
//   passes never send twice.
// - Only consultations that are on: `confirmed`, or a pending change/cancel
//   request on a booking that was confirmed (the meeting still stands until
//   the other participant approves). Pending, rejected, canceled and completed
//   bookings get no reminder.
// - Cancellation suppresses: eligibility is re-checked inside the delivery
//   transaction, so a booking canceled after planning is skipped.
// - Rescheduling uses the new time: the ID includes the current slotId, and
//   delivery re-reads the booking's slot and its start time.
//
// Channel: the agreed external channel (push/email) has not been supplied, so
// reminders use the documented in-app fallback: a `notifications` document
// that the app already lists under Alerts.

export const DEFAULT_LEAD_MINUTES = 60;
export const DEFAULT_TIME_ZONE = 'Asia/Manila';
export const REMINDER_CHANNEL = 'inApp';
export const REMINDER_TYPE = 'reminder';

/** Booking statuses that may hold an upcoming meeting (the query filter). */
export const CANDIDATE_STATUSES = ['confirmed', 'changeRequested', 'cancelRequested'];

const SAFE_ID = /^[A-Za-z0-9_-]{1,200}$/;

export function toDate(value) {
  if (value instanceof Date) return Number.isNaN(value.getTime()) ? null : value;
  if (value && typeof value.toDate === 'function') return value.toDate();
  return null;
}

/** True when the meeting is on and should be reminded. */
export function isReminderEligible(booking) {
  if (!booking || typeof booking !== 'object') return false;
  switch (booking.status) {
    case 'confirmed':
      return true;
    case 'changeRequested':
      return (booking.statusBeforeChange ?? 'confirmed') === 'confirmed';
    case 'cancelRequested':
      return (booking.statusBeforeCancel ?? 'confirmed') === 'confirmed';
    default:
      return false;
  }
}

/** Student first, then instructor; each recipient at most once. */
export function reminderRecipients(booking) {
  const recipients = [];
  for (const [userId, role] of [
    [booking?.studentId, 'student'],
    [booking?.instructorId, 'instructor'],
  ]) {
    if (typeof userId === 'string' && SAFE_ID.test(userId) && !recipients.some((r) => r.userId === userId)) {
      recipients.push({ userId, role });
    }
  }
  return recipients;
}

export function reminderId(bookingId, slotId, userId) {
  for (const part of [bookingId, slotId, userId]) {
    if (typeof part !== 'string' || !SAFE_ID.test(part)) {
      throw new Error(`Invalid reminder ID part: ${String(part)}`);
    }
  }
  return `reminder_${bookingId}_${slotId}_${userId}`;
}

/** Due when the meeting has not started and starts within the lead time. */
export function isDue(start, now, leadMinutes = DEFAULT_LEAD_MINUTES) {
  const startMs = toDate(start)?.getTime();
  const nowMs = toDate(now)?.getTime();
  if (startMs === undefined || nowMs === undefined) return false;
  return startMs > nowMs && startMs - nowMs <= leadMinutes * 60_000;
}

/**
 * Lists the reminders that should exist right now.
 * @param {{bookings: Array<{id: string}>, slots: Map<string, {start: unknown}>, now: Date, leadMinutes?: number}} input
 */
export function planDueReminders({ bookings, slots, now, leadMinutes = DEFAULT_LEAD_MINUTES }) {
  const planned = [];
  for (const booking of bookings) {
    if (!isReminderEligible(booking)) continue;
    if (typeof booking.id !== 'string' || !SAFE_ID.test(booking.id)) continue;
    if (typeof booking.slotId !== 'string' || !SAFE_ID.test(booking.slotId)) continue;
    const start = toDate(slots.get(booking.slotId)?.start);
    if (!start || !isDue(start, now, leadMinutes)) continue;
    for (const { userId, role } of reminderRecipients(booking)) {
      planned.push({
        id: reminderId(booking.id, booking.slotId, userId),
        bookingId: booking.id,
        slotId: booking.slotId,
        userId,
        role,
        otherUserId: role === 'student' ? booking.instructorId : booking.studentId,
        start,
      });
    }
  }
  return planned;
}

export function formatReminderTime(start, timeZone = DEFAULT_TIME_ZONE) {
  const date = toDate(start);
  const day = new Intl.DateTimeFormat('en-US', {
    timeZone, weekday: 'short', month: 'short', day: 'numeric',
  }).format(date);
  const time = new Intl.DateTimeFormat('en-US', {
    timeZone, hour: 'numeric', minute: '2-digit',
  }).format(date);
  return `${day} at ${time}`;
}

export function reminderMessage({ role, otherName, start, topic, timeZone = DEFAULT_TIME_ZONE }) {
  const who = otherName && otherName.trim() ? otherName.trim()
    : role === 'student' ? 'your instructor' : 'your student';
  const subject = typeof topic === 'string' && topic.trim() ? ` (${topic.trim().slice(0, 120)})` : '';
  return `Reminder: your consultation with ${who}${subject} starts ${formatReminderTime(start, timeZone)}.`;
}

/**
 * Writes one in-app reminder if it is still valid. Returns
 * 'sent' | 'duplicate' | 'suppressed'.
 * `db` is a Firestore Admin instance (or a compatible test double).
 */
export async function deliverInAppReminder(db, plan, {
  now = new Date(),
  leadMinutes = DEFAULT_LEAD_MINUTES,
  timeZone = DEFAULT_TIME_ZONE,
  names = new Map(),
} = {}) {
  const notificationRef = db.collection('notifications').doc(plan.id);
  const bookingRef = db.collection('bookings').doc(plan.bookingId);
  const slotRef = db.collection('slots').doc(plan.slotId);
  return db.runTransaction(async (tx) => {
    const [existing, bookingSnap, slotSnap] = await tx.getAll(notificationRef, bookingRef, slotRef);
    if (existing.exists) return 'duplicate';
    const booking = bookingSnap.exists ? { id: bookingSnap.id, ...bookingSnap.data() } : null;
    // Canceled, completed or moved since planning: suppress.
    if (!booking || !isReminderEligible(booking) || booking.slotId !== plan.slotId) return 'suppressed';
    if (!reminderRecipients(booking).some((r) => r.userId === plan.userId)) return 'suppressed';
    const start = slotSnap.exists ? toDate(slotSnap.data().start) : null;
    if (!start || !isDue(start, now, leadMinutes)) return 'suppressed';

    tx.create(notificationRef, {
      userId: plan.userId,
      bookingId: plan.bookingId,
      slotId: plan.slotId,
      type: REMINDER_TYPE,
      channel: REMINDER_CHANNEL,
      remindFor: start,
      message: reminderMessage({
        role: plan.role,
        otherName: names.get(plan.otherUserId),
        start,
        topic: booking.topic,
        timeZone,
      }),
      read: false,
      createdAt: new Date(),
    });
    return 'sent';
  });
}

/** One full pass: find due consultations and deliver their reminders. */
export async function runReminderPass(db, {
  now = new Date(),
  leadMinutes = DEFAULT_LEAD_MINUTES,
  timeZone = DEFAULT_TIME_ZONE,
} = {}) {
  const bookingSnap = await db.collection('bookings').where('status', 'in', CANDIDATE_STATUSES).get();
  const bookings = bookingSnap.docs.map((doc) => ({ id: doc.id, ...doc.data() }));

  const slotIds = [...new Set(bookings.map((b) => b.slotId).filter((id) => typeof id === 'string' && SAFE_ID.test(id)))];
  const slots = new Map();
  if (slotIds.length > 0) {
    const slotDocs = await db.getAll(...slotIds.map((id) => db.collection('slots').doc(id)));
    for (const doc of slotDocs) if (doc.exists) slots.set(doc.id, doc.data());
  }

  const planned = planDueReminders({ bookings, slots, now, leadMinutes });
  const summary = { checked: bookings.length, due: planned.length, sent: 0, duplicate: 0, suppressed: 0, failed: 0 };
  if (planned.length === 0) return summary;

  const userIds = [...new Set(planned.flatMap((p) => [p.userId, p.otherUserId]).filter((id) => typeof id === 'string' && SAFE_ID.test(id)))];
  const names = new Map();
  const userDocs = await db.getAll(...userIds.map((id) => db.collection('users').doc(id)));
  for (const doc of userDocs) {
    const name = doc.exists ? doc.data().name : undefined;
    if (typeof name === 'string') names.set(doc.id, name);
  }

  for (const plan of planned) {
    try {
      summary[await deliverInAppReminder(db, plan, { now, leadMinutes, timeZone, names })] += 1;
    } catch (error) {
      // Another pass may have created it between our read and commit.
      if (error?.code === 6 || error?.code === 'already-exists') summary.duplicate += 1;
      else {
        summary.failed += 1;
        console.error(`Reminder ${plan.id} failed.`, error);
      }
    }
  }
  return summary;
}
