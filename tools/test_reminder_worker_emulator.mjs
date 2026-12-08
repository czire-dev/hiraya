// Reminder worker against the Firebase emulators (disposable data only):
//   npm --prefix tools ci
//   firebase emulators:exec --project demo-hiraya --only auth,firestore "node tools/test_reminder_worker_emulator.mjs"
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';

process.env.FIRESTORE_EMULATOR_HOST ??= '127.0.0.1:8080';
process.env.FIREBASE_AUTH_EMULATOR_HOST ??= '127.0.0.1:9099';

const { initializeApp } = await import('firebase-admin/app');
const { getFirestore, Timestamp } = await import('firebase-admin/firestore');
const { runReminderPass } = await import('./reminders.mjs');

const PROJECT_ID = 'demo-hiraya';
const authEmulator = `http://${process.env.FIREBASE_AUTH_EMULATOR_HOST}/identitytoolkit.googleapis.com/v1`;
const documents = `http://${process.env.FIRESTORE_EMULATOR_HOST}/v1/projects/${PROJECT_ID}/databases/(default)/documents`;
const run = randomUUID().replaceAll('-', '').slice(0, 12);

initializeApp({ projectId: PROJECT_ID });
const db = getFirestore();

async function request(url, { method = 'GET', token, body } = {}) {
  const response = await fetch(url, {
    method,
    headers: {
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
      ...(body === undefined ? {} : { 'Content-Type': 'application/json' }),
    },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await response.text();
  return { status: response.status, data: text ? JSON.parse(text) : null };
}

async function member(label, role) {
  const signUp = await request(`${authEmulator}/accounts:signUp?key=demo-api-key`, {
    method: 'POST',
    body: { email: `${label}-${run}@hiraya.test`, password: 'Reminder-Test-1!', returnSecureToken: true },
  });
  assert.equal(signUp.status, 200, JSON.stringify(signUp.data));
  const profileId = `${label}-${run}`;
  await db.doc(`users/${profileId}`).set({ name: `Test ${label}`, role, department: 'Testing', active: true });
  await db.doc(`authProfiles/${signUp.data.localId}`).set({ profileId });
  return { profileId, token: signUp.data.idToken };
}

const student = await member('student', 'student');
const instructor = await member('instructor', 'instructor');
const outsider = await member('outsider', 'student');

const now = new Date();
const slot = async (id, minutesFromNow) => {
  const start = new Date(now.getTime() + minutesFromNow * 60_000);
  await db.doc(`slots/${id}`).set({
    instructorId: instructor.profileId,
    start: Timestamp.fromDate(start),
    end: Timestamp.fromDate(new Date(start.getTime() + 30 * 60_000)),
    isLocked: true,
    inQueue: true,
  });
};
const booking = (id, slotId, status, extra = {}) => db.doc(`bookings/${id}`).set({
  studentId: student.profileId,
  instructorId: instructor.profileId,
  slotId,
  topic: 'Reminder emulator check',
  status,
  statusBeforeCancel: 'confirmed',
  createdAt: Timestamp.fromDate(now),
  ...extra,
});

await slot(`soon-${run}`, 20);
await slot(`moved-from-${run}`, 25);
await slot(`moved-to-${run}`, 300);
await slot(`canceled-${run}`, 15);
await slot(`pending-${run}`, 15);
await booking(`confirmed-${run}`, `soon-${run}`, 'confirmed');
await booking(`moved-${run}`, `moved-to-${run}`, 'confirmed'); // Rescheduled away from moved-from.
await booking(`canceled-${run}`, `canceled-${run}`, 'canceled', { cancellationReason: 'Emulator cancellation check.' });
await booking(`pending-${run}`, `pending-${run}`, 'pending');

const reminders = async () => (await db.collection('notifications').where('type', '==', 'reminder').get())
  .docs.filter((doc) => doc.data().bookingId.endsWith(run));

const first = await runReminderPass(db, { now, leadMinutes: 60 });
assert.ok(first.failed === 0, JSON.stringify(first));
let sent = await reminders();
assert.deepEqual(
  sent.map((doc) => doc.id).sort(),
  [
    `reminder_confirmed-${run}_soon-${run}_${instructor.profileId}`,
    `reminder_confirmed-${run}_soon-${run}_${student.profileId}`,
  ].sort(),
  'Only the confirmed, due consultation is reminded: once per recipient; canceled, pending and rescheduled-away times are not.',
);

await runReminderPass(db, { now, leadMinutes: 60 });
assert.equal((await reminders()).length, 2, 'A second pass must not duplicate reminders.');

// Rescheduled booking: reminded at the new time.
await runReminderPass(db, { now: new Date(now.getTime() + 250 * 60_000), leadMinutes: 60 });
sent = await reminders();
const moved = sent.filter((doc) => doc.data().bookingId === `moved-${run}`);
assert.equal(moved.length, 2, 'Rescheduled booking gets one reminder per recipient at the new time.');
assert.ok(moved.every((doc) => doc.data().slotId === `moved-to-${run}`));

// Rules: the recipient can read their reminder in the app; others cannot.
const studentReminderId = `reminder_confirmed-${run}_soon-${run}_${student.profileId}`;
const own = await request(`${documents}/notifications/${studentReminderId}`, { token: student.token });
assert.equal(own.status, 200, 'Student must be able to read their reminder.');
assert.equal(own.data.fields.type.stringValue, 'reminder');
const foreign = await request(`${documents}/notifications/${studentReminderId}`, { token: outsider.token });
assert.equal(foreign.status, 403, 'Another student must not read the reminder.');
const markRead = await request(
  `${documents}/notifications/${studentReminderId}?updateMask.fieldPaths=read`,
  { method: 'PATCH', token: student.token, body: { fields: { read: { booleanValue: true } } } },
);
assert.equal(markRead.status, 200, 'Student must be able to mark the reminder read.');

// Clients cannot forge reminders; only the trusted worker writes them.
const forged = await request(`${documents}/notifications?documentId=forged-${run}`, {
  method: 'POST',
  token: student.token,
  body: {
    fields: {
      userId: { stringValue: instructor.profileId },
      bookingId: { stringValue: `confirmed-${run}` },
      message: { stringValue: 'Fake reminder' },
      type: { stringValue: 'reminder' },
      read: { booleanValue: false },
      createdAt: { timestampValue: now.toISOString() },
    },
  },
});
assert.equal(forged.status, 403, 'Clients must not create reminder notifications.');

console.log('Reminder emulator checks passed: one per recipient, no duplicates, cancellation and pending suppressed, reschedule uses new time, rules restrict reads and forged writes.');
