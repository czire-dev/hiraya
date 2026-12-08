// Unit tests for consultation reminders. No packages or emulators needed:
//   node --test tools/test_reminders.mjs
import assert from 'node:assert/strict';
import { beforeEach, describe, test } from 'node:test';
import {
  deliverInAppReminder,
  formatReminderTime,
  isDue,
  isReminderEligible,
  planDueReminders,
  reminderId,
  runReminderPass,
} from './reminders.mjs';

// ---- Minimal Firestore Admin double (only what reminders.mjs uses) ----
class FakeTimestamp {
  constructor(date) { this.date = date; }
  toDate() { return new Date(this.date); }
}

class FakeDb {
  constructor() { this.collections = new Map(); }
  table(name) {
    if (!this.collections.has(name)) this.collections.set(name, new Map());
    return this.collections.get(name);
  }
  set(name, id, data) { this.table(name).set(id, structuredClone(data)); }
  update(name, id, patch) { Object.assign(this.table(name).get(id), patch); }
  snapshot(name, id) {
    const data = this.table(name).get(id);
    return { id, exists: data !== undefined, data: () => (data === undefined ? undefined : this.revive(data)) };
  }
  revive(data) {
    const copy = { ...data };
    for (const [key, value] of Object.entries(copy)) {
      if (value instanceof Date) copy[key] = new FakeTimestamp(value);
    }
    return copy;
  }
  collection(name) {
    const db = this;
    return {
      doc: (id) => ({ collection: name, id }),
      where: (field, op, values) => {
        assert.equal(op, 'in');
        return {
          get: async () => ({
            docs: [...db.table(name).keys()]
              .filter((id) => values.includes(db.table(name).get(id)[field]))
              .map((id) => db.snapshot(name, id)),
          }),
        };
      },
    };
  }
  async getAll(...refs) { return refs.map((ref) => this.snapshot(ref.collection, ref.id)); }
  async runTransaction(fn) {
    const writes = [];
    const tx = {
      getAll: async (...refs) => refs.map((ref) => this.snapshot(ref.collection, ref.id)),
      create: (ref, data) => writes.push({ ref, data }),
    };
    const result = await fn(tx);
    for (const { ref, data } of writes) {
      if (this.table(ref.collection).has(ref.id)) {
        const error = new Error('ALREADY_EXISTS');
        error.code = 6;
        throw error;
      }
      this.set(ref.collection, ref.id, data);
    }
    return result;
  }
  reminders() {
    return [...this.table('notifications').entries()]
      .filter(([, n]) => n.type === 'reminder')
      .map(([id, n]) => ({ id, ...n }));
  }
}

const minutes = (n) => n * 60_000;
// Tue Dec 8 2026, 2:00 PM in Manila (06:00 UTC).
const NOW = new Date('2026-12-08T06:00:00.000Z');
const at = (offsetMinutes) => new Date(NOW.getTime() + minutes(offsetMinutes));

let db;
beforeEach(() => {
  db = new FakeDb();
  db.set('users', 'stu-1', { name: 'Ana Villanueva', role: 'student' });
  db.set('users', 'inst-1', { name: 'Prof. Reyes', role: 'instructor' });
  db.set('slots', 'slot-soon', { instructorId: 'inst-1', start: at(30), end: at(60) });
  db.set('slots', 'slot-later', { instructorId: 'inst-1', start: at(240), end: at(270) });
  db.set('bookings', 'b1', {
    studentId: 'stu-1', instructorId: 'inst-1', slotId: 'slot-soon',
    topic: 'Capstone check-in', status: 'confirmed',
  });
});

describe('planning rules', () => {
  test('due only before the start and within the lead time', () => {
    assert.equal(isDue(at(60), NOW, 60), true);
    assert.equal(isDue(at(61), NOW, 60), false);
    assert.equal(isDue(at(1), NOW, 60), true);
    assert.equal(isDue(NOW, NOW, 60), false, 'started meetings are not reminded');
    assert.equal(isDue(at(-5), NOW, 60), false);
  });

  test('only meetings that are on are eligible', () => {
    assert.equal(isReminderEligible({ status: 'confirmed' }), true);
    assert.equal(isReminderEligible({ status: 'changeRequested', statusBeforeChange: 'confirmed' }), true);
    assert.equal(isReminderEligible({ status: 'cancelRequested', statusBeforeCancel: 'confirmed' }), true);
    for (const status of ['pending', 'canceled', 'rejected', 'completed']) {
      assert.equal(isReminderEligible({ status }), false, status);
    }
    assert.equal(isReminderEligible({ status: 'changeRequested', statusBeforeChange: 'pending' }), false);
  });

  test('one plan per recipient, keyed by booking, slot and user', () => {
    const plans = planDueReminders({
      bookings: [{ id: 'b1', studentId: 's', instructorId: 'i', slotId: 'x', status: 'confirmed' }],
      slots: new Map([['x', { start: at(10) }]]),
      now: NOW,
    });
    assert.deepEqual(plans.map((p) => [p.userId, p.role, p.id]), [
      ['s', 'student', 'reminder_b1_x_s'],
      ['i', 'instructor', 'reminder_b1_x_i'],
    ]);
  });

  test('rejects unsafe document IDs', () => {
    assert.throws(() => reminderId('b/1', 'x', 'u'));
  });

  test('formats the time in Philippine time', () => {
    assert.equal(formatReminderTime(at(30)), 'Tue, Dec 8 at 2:30 PM');
  });
});

describe('delivery', () => {
  test('sends one in-app reminder to the student and one to the instructor', async () => {
    const summary = await runReminderPass(db, { now: NOW });
    assert.equal(summary.sent, 2);
    const reminders = db.reminders();
    assert.deepEqual(reminders.map((r) => r.userId).sort(), ['inst-1', 'stu-1']);
    const student = reminders.find((r) => r.userId === 'stu-1');
    assert.equal(student.channel, 'inApp');
    assert.equal(student.bookingId, 'b1');
    assert.equal(student.read, false);
    assert.equal(
      student.message,
      'Reminder: your consultation with Prof. Reyes (Capstone check-in) starts Tue, Dec 8 at 2:30 PM.',
    );
    assert.match(reminders.find((r) => r.userId === 'inst-1').message, /with Ana Villanueva/);
  });

  test('repeated and concurrent passes never send twice', async () => {
    await Promise.all([runReminderPass(db, { now: NOW }), runReminderPass(db, { now: NOW })]);
    const third = await runReminderPass(db, { now: at(10) });
    assert.equal(third.sent, 0);
    assert.equal(third.duplicate, 2);
    assert.equal(db.reminders().length, 2);
  });

  test('does not send before the lead window, then sends when it opens', async () => {
    db.update('bookings', 'b1', { slotId: 'slot-later' });
    assert.equal((await runReminderPass(db, { now: NOW })).sent, 0);
    assert.equal((await runReminderPass(db, { now: at(180) })).sent, 2);
  });

  test('pending bookings get no reminder', async () => {
    db.update('bookings', 'b1', { status: 'pending' });
    await runReminderPass(db, { now: NOW });
    assert.equal(db.reminders().length, 0);
  });

  test('cancellation suppresses the reminder', async () => {
    db.update('bookings', 'b1', { status: 'canceled' });
    await runReminderPass(db, { now: NOW });
    assert.equal(db.reminders().length, 0);
  });

  test('cancellation between planning and delivery suppresses the reminder', async () => {
    const [plan] = planDueReminders({
      bookings: [{ id: 'b1', ...db.table('bookings').get('b1') }],
      slots: new Map([['slot-soon', { start: at(30) }]]),
      now: NOW,
    });
    db.update('bookings', 'b1', { status: 'canceled' });
    assert.equal(await deliverInAppReminder(db, plan, { now: NOW }), 'suppressed');
    assert.equal(db.reminders().length, 0);
  });

  test('rescheduling uses the new time, and the old time is not reminded', async () => {
    // Moved from the 2:30 PM slot to 6:00 PM before the first reminder went out.
    const [oldPlan] = planDueReminders({
      bookings: [{ id: 'b1', ...db.table('bookings').get('b1') }],
      slots: new Map([['slot-soon', { start: at(30) }]]),
      now: NOW,
    });
    db.update('bookings', 'b1', { slotId: 'slot-later' });
    assert.equal(await deliverInAppReminder(db, oldPlan, { now: NOW }), 'suppressed');
    assert.equal((await runReminderPass(db, { now: NOW })).sent, 0, 'old time must not trigger');

    await runReminderPass(db, { now: at(190) });
    const reminders = db.reminders();
    assert.equal(reminders.length, 2);
    for (const reminder of reminders) {
      assert.equal(reminder.slotId, 'slot-later');
      assert.equal(reminder.remindFor.getTime(), at(240).getTime());
      assert.match(reminder.message, /6:00 PM/);
    }
  });

  test('a pending reschedule keeps reminding for the current confirmed time', async () => {
    db.update('bookings', 'b1', {
      status: 'changeRequested', statusBeforeChange: 'confirmed', proposedSlotId: 'slot-later',
    });
    await runReminderPass(db, { now: NOW });
    assert.deepEqual([...new Set(db.reminders().map((r) => r.slotId))], ['slot-soon']);
  });

  test('a booking rescheduled after its reminder gets one new reminder per recipient', async () => {
    await runReminderPass(db, { now: NOW });
    db.update('bookings', 'b1', { slotId: 'slot-later' });
    await runReminderPass(db, { now: at(200) });
    await runReminderPass(db, { now: at(210) });
    const bySlot = Object.groupBy(db.reminders(), (r) => r.slotId);
    assert.equal(bySlot['slot-soon'].length, 2);
    assert.equal(bySlot['slot-later'].length, 2);
  });
});
