// Emulator-only demo: a confirmed consultation that starts soon, so the
// reminder worker delivers its reminder in about a minute.
//
//   node tools/seed_local_accounts.mjs                      # once: local student/instructor
//   node tools/seed_reminder_demo.mjs [--minutes 61]         # seed the near-future booking
//   node tools/reminder_worker.mjs                           # watch it send at T-60 min
//
// Requires FIRESTORE_EMULATOR_HOST (refuses to touch a real project).
import { randomBytes } from 'node:crypto';

if (!process.env.FIRESTORE_EMULATOR_HOST) {
  throw new Error('Set FIRESTORE_EMULATOR_HOST (for example 127.0.0.1:8080). This demo only seeds the emulator.');
}
const { initializeApp } = await import('firebase-admin/app');
const { getFirestore, Timestamp } = await import('firebase-admin/firestore');

const flag = process.argv.indexOf('--minutes');
const minutes = flag === -1 ? 61 : Number(process.argv[flag + 1]);
if (!Number.isFinite(minutes) || minutes <= 0) throw new Error('--minutes must be a positive number.');

initializeApp({ projectId: process.env.FIREBASE_PROJECT_ID ?? 'demo-hiraya' });
const db = getFirestore();

const studentId = 'local-student';
const instructorId = 'local-instructor';
for (const id of [studentId, instructorId]) {
  if (!(await db.doc(`users/${id}`).get()).exists) {
    throw new Error(`Missing users/${id}. Run node tools/seed_local_accounts.mjs first.`);
  }
}

const suffix = randomBytes(4).toString('hex');
const slotId = `reminder-demo-slot-${suffix}`;
const bookingId = `reminder-demo-${suffix}`;
const start = new Date(Date.now() + minutes * 60_000);
const batch = db.batch();
batch.create(db.doc(`slots/${slotId}`), {
  instructorId,
  start: Timestamp.fromDate(start),
  end: Timestamp.fromDate(new Date(start.getTime() + 30 * 60_000)),
  isLocked: true,
  inQueue: true,
  bookingId,
});
batch.create(db.doc(`bookings/${bookingId}`), {
  studentId,
  instructorId,
  slotId,
  topic: 'Reminder demo consultation',
  status: 'confirmed',
  statusBeforeCancel: 'confirmed',
  createdAt: Timestamp.now(),
});
await batch.commit();

console.log(`Seeded confirmed booking ${bookingId} starting ${start.toLocaleString('en-PH', { timeZone: 'Asia/Manila' })} (in ${minutes} min).
Start the worker; with the default 60-minute lead the reminder arrives about ${Math.max(0, Math.round(minutes - 60))} min later.
Sign in as student@hiraya.test or instructor@hiraya.test and open Alerts.`);
