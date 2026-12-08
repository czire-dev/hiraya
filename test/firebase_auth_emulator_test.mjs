import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';

// Fixed loopback endpoints and a demo-only project. Never targets live data.
const project = process.env.HIRAYA_TEST_PROJECT ?? 'demo-hiraya';
assert.match(project, /^demo-[a-z0-9-]+$/);
const withStorage = process.argv.includes('--storage');
function localEndpoint(envKey, fallback) {
  const port = process.env[envKey] ?? fallback;
  assert.match(String(port), /^\d+$/);
  return `http://127.0.0.1:${port}`;
}
const authBase = `${localEndpoint('HIRAYA_TEST_AUTH_PORT', 9099)}/identitytoolkit.googleapis.com/v1`;
const documents = `projects/${project}/databases/(default)/documents`;
const dataBase = `${localEndpoint('HIRAYA_TEST_FIRESTORE_PORT', 8080)}/v1/${documents}`;
const storageBase = `${localEndpoint('HIRAYA_TEST_STORAGE_PORT', 9199)}/v0/b/${project}.appspot.com/o`;
const suffix = randomBytes(5).toString('hex');
const password = randomBytes(16).toString('hex');
const start = new Date(Date.now() + 2 * 86400000);
const end = new Date(start.getTime() + 1800000);

async function request(url, { method = 'GET', token, body } = {}, status = 200) {
  const headers = { 'Content-Type': 'application/json' };
  if (token) headers.Authorization = `Bearer ${token}`;
  const response = await fetch(url, {
    method, headers, body: body === undefined ? undefined : JSON.stringify(body),
  });
  const result = await response.json();
  assert.ok([status].flat().includes(response.status),
    `Expected HTTP ${status}, got ${response.status} (${result.error?.status ?? 'OK'}) for ${method} ${new URL(url).pathname.split('/').at(-1)}`);
  return result;
}

function auth(action, body, status) {
  return request(`${authBase}/accounts:${action}?key=demo-api-key`, { method: 'POST', body }, status);
}

function fields(data) {
  return Object.fromEntries(Object.entries(data).map(([key, value]) => [key,
    value === null ? { nullValue: null } :
    value instanceof Date ? { timestampValue: value.toISOString() } :
    typeof value === 'boolean' ? { booleanValue: value } :
    typeof value === 'number' ? { integerValue: String(value) } :
    typeof value === 'string' ? { stringValue: value } : { mapValue: { fields: fields(value) } },
  ]));
}

function write(path, values, mask) {
  return {
    update: { name: `${documents}/${path}`, fields: fields(values) },
    ...(mask ? { updateMask: { fieldPaths: mask } } : {}),
  };
}

function commit(token, writes, status) {
  return request(`${dataBase}:commit`, { method: 'POST', token, body: { writes } }, status);
}

function read(token, path, status) {
  return request(`${dataBase}/${path}`, { token }, status);
}

function query(token, collectionId, fieldPath, value) {
  return request(`${dataBase}:runQuery`, {
    method: 'POST', token,
    body: { structuredQuery: {
      from: [{ collectionId }],
      where: { fieldFilter: { field: { fieldPath }, op: 'EQUAL', value: { stringValue: value } } },
    } },
  });
}

async function provision(label, role) {
  const email = `${label}-${suffix}@example.test`;
  const id = `profile-${label}-${suffix}`;
  const { localId: uid } = await auth('signUp', { email, password, returnSecureToken: true });
  assert.notEqual(uid, id);
  if (role) {
    await commit('owner', [
      write(`authProfiles/${uid}`, { profileId: id }),
      write(`users/${id}`, { name: label, department: 'Test', role, active: true }),
    ]);
  }
  return { uid, id, email, role };
}

async function signIn(account) {
  const session = await auth('signInWithPassword', { email: account.email, password, returnSecureToken: true });
  assert.equal(session.localId, account.uid);
  return session.idToken;
}

const student = await provision('student', 'student');
const stranger = await provision('other-student', 'student');
const instructor = await provision('instructor', 'instructor');
const otherInstructor = await provision('other-instructor', 'instructor');
const admin = await provision('admin', 'admin');
const unlinked = await provision('unlinked', null);
await auth('signInWithPassword', { email: student.email, password: 'wrong-password', returnSecureToken: true }, 400);
await auth('sendOobCode', { requestType: 'PASSWORD_RESET', email: student.email });
await read(await signIn(unlinked), `authProfiles/${unlinked.uid}`, 404);
await read(null, 'users', 403);

for (const account of [student, instructor, admin]) {
  const token = await signIn(account);
  const link = await read(token, `authProfiles/${account.uid}`);
  assert.equal(link.fields.profileId.stringValue, account.id);
  const profile = await read(token, `users/${account.id}`);
  assert.equal(profile.fields.role.stringValue, account.role);
}

const studentToken = await signIn(student);
const instructorToken = await signIn(instructor);
const otherInstructorToken = await signIn(otherInstructor);
const strangerToken = await signIn(stranger);
await commit(studentToken, [write(`users/${student.id}`, { role: 'instructor' }, ['role'])], 403);
await commit(instructorToken, [write(`users/${instructor.id}`, { role: 'admin' }, ['role'])], 403);
await commit(studentToken, [write(`authProfiles/${student.uid}`, { profileId: admin.id })], 403);
await read(studentToken, `authProfiles/${admin.uid}`, 403);

const bookingId = `booking-${suffix}`;
const attachmentPath = `bookingAttachments/${student.uid}/${bookingId}`;
const attachmentBytes = Buffer.from('%PDF-1.4\nLocal attachment rules fixture');
const slotId = `slot-${suffix}`;
const replacementId = `replacement-${suffix}`;
const firstProposalId = `first-proposal-${suffix}`;
const slotData = { instructorId: instructor.id, start, end, isLocked: false, inQueue: false };
await commit(instructorToken, [
  write(`slots/${slotId}`, slotData),
  write(`slots/${replacementId}`, { ...slotData, start: end, end: new Date(end.getTime() + 1800000) }),
  write(`slots/${firstProposalId}`, { ...slotData, start: new Date(end.getTime() + 3600000), end: new Date(end.getTime() + 5400000) }),
  write(`users/${instructor.id}`, { availabilityRevision: 1 }, ['availabilityRevision']),
]);
await read(strangerToken, `slots/${slotId}`);

function updateSlot(id, isLocked, inQueue) {
  return write(`slots/${id}`, { bookingId, isLocked, inQueue }, ['bookingId', 'isLocked', 'inQueue']);
}

function updateBooking(values) {
  return write(`bookings/${bookingId}`, values, Object.keys(values));
}

function notify(key, userId) {
  return write(`notifications/${key}-${suffix}`, {
    bookingId, userId, message: 'Local test update', createdAt: new Date(), read: false,
  });
}

async function upload(token, status, contentType = 'application/pdf') {
  const boundary = 'hiraya-test-attachment';
  const body = Buffer.concat([
    Buffer.from(`--${boundary}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n${JSON.stringify({ name: attachmentPath, contentType })}\r\n`),
    Buffer.from(`--${boundary}\r\nContent-Type: ${contentType}\r\n\r\n`),
    attachmentBytes,
    Buffer.from(`\r\n--${boundary}--`),
  ]);
  const response = await fetch(`${storageBase}?name=${encodeURIComponent(attachmentPath)}`, {
    method: 'POST',
    headers: {
      Authorization: `Firebase ${token}`,
      'Content-Type': `multipart/related; boundary=${boundary}`,
      'X-Goog-Upload-Protocol': 'multipart',
    },
    body,
  });
  assert.equal(response.status, status, 'Storage upload result');
  await response.body?.cancel();
}

async function fetchAttachment(token, status) {
  const response = await fetch(`${storageBase}/${encodeURIComponent(attachmentPath)}?alt=media`, {
    headers: token ? { Authorization: `Firebase ${token}` } : {},
  });
  assert.equal(response.status, status, 'Authenticated Storage read result');
  if (status === 200) assert.deepEqual(Buffer.from(await response.arrayBuffer()), attachmentBytes);
  else await response.body?.cancel();
}

if (withStorage) {
  await upload(strangerToken, 403);
  await upload(studentToken, 403, 'text/html');
  await upload(studentToken, 200);
  await upload(studentToken, 200); // Retrying an upload reuses the staged object.
  await fetchAttachment(instructorToken, 403); // A staged file has no booking yet.

  await commit('owner', [write(`users/${student.id}`, { active: false }, ['active'])]);
  await upload(studentToken, 403); // An existing token cannot stage files after deactivation.
  await commit('owner', [write(`users/${student.id}`, { active: true }, ['active'])]);
}

await commit(studentToken, [
  updateSlot(slotId, true, true),
  write(`bookings/${bookingId}`, {
    studentId: student.id, instructorId: instructor.id, slotId,
    topic: 'Private test topic', status: 'pending',
    ...(withStorage ? { fileName: 'worksheet.pdf', attachmentPath } : { fileName: null }),
    statusBeforeCancel: 'confirmed', createdAt: new Date(),
  }),
  notify('request', instructor.id),
  notify('receipt', student.id),
]);
if (withStorage) {
  await fetchAttachment(instructorToken, 200);
  await fetchAttachment(studentToken, 403);
  await fetchAttachment(strangerToken, 403);
  await fetchAttachment(otherInstructorToken, 403);
  await fetchAttachment(null, 403);
  await upload(studentToken, 403); // The booked attachment is now immutable.
}
assert.equal((await read(strangerToken, `slots/${slotId}`)).fields.inQueue.booleanValue, true);
await read(strangerToken, `bookings/${bookingId}`, 403);
await read(strangerToken, `notifications/receipt-${suffix}`, 403);
await commit(strangerToken, [updateSlot(slotId, false, false)], 403);
await commit(studentToken, [updateBooking({ status: 'confirmed' })], 403);
await commit(studentToken, [notify('spoof', instructor.id)], 403);

const inbox = await query(await signIn(instructor), 'bookings', 'instructorId', instructor.id);
assert.ok(inbox.some(({ document }) => document?.name.endsWith(`/bookings/${bookingId}`)));
await commit(instructorToken, [updateBooking({ status: 'confirmed' }), notify('decision', student.id)]);
const reopened = await read(await signIn(student), `bookings/${bookingId}`);
assert.equal(reopened.fields.status.stringValue, 'confirmed');
assert.equal((await read(studentToken, `notifications/decision-${suffix}`)).fields.read.booleanValue, false);
await commit(studentToken, [write(`notifications/decision-${suffix}`, { read: true }, ['read'])]);

await commit(studentToken, [
  updateSlot(firstProposalId, true, false),
  updateBooking({
    status: 'changeRequested', statusBeforeChange: 'confirmed', changeRequestedBy: student.id,
    changeReason: 'A scheduling conflict', proposedSlotId: firstProposalId, changeEmergency: false,
  }),
  notify('proposed', instructor.id),
]);
const counter = [updateSlot(firstProposalId, false, false), updateSlot(replacementId, true, false),
  updateBooking({ changeRequestedBy: instructor.id, changeReason: 'I can attend this later time.', proposedSlotId: replacementId }),
  notify('counter', student.id)];
await commit(studentToken, counter, 403);
await commit(instructorToken, counter);
assert.equal((await read(studentToken, `slots/${slotId}`)).fields.isLocked.booleanValue, true);
assert.equal((await read(studentToken, `slots/${firstProposalId}`)).fields.isLocked.booleanValue, false);
const acceptCounter = [updateSlot(slotId, false, false), updateSlot(replacementId, true, true),
  updateBooking({ status: 'confirmed', slotId: replacementId, changeRequestedBy: null, changeReason: null, proposedSlotId: null, changeEmergency: false }),
  notify('moved', instructor.id)];
await commit(instructorToken, acceptCounter, 403);
await commit(studentToken, acceptCounter);
const notesPath = `sessionNotes/${bookingId}`;
const notes = 'Reviewed the worksheet and agreed on follow-up exercises.';
const complete = [updateSlot(replacementId, true, false), updateBooking({ status: 'completed' })];
await commit(instructorToken, complete, 403); // Completing without the private note write is atomic and denied.
await commit(instructorToken, [...complete, write(notesPath, { text: 42 })], 403);
assert.equal((await read(instructorToken, `bookings/${bookingId}`)).fields.status.stringValue, 'confirmed');
assert.equal((await read(instructorToken, `slots/${replacementId}`)).fields.inQueue.booleanValue, true);
await read('owner', notesPath, 404);
await commit(otherInstructorToken, [...complete, write(notesPath, { text: notes })], 403);
await commit(instructorToken, [...complete, write(notesPath, { text: notes }), notify('completed', student.id)]);
const studentRecord = await read(studentToken, `bookings/${bookingId}`);
assert.equal(studentRecord.fields.status.stringValue, 'completed');
assert.equal(studentRecord.fields.topic.stringValue, 'Private test topic');
assert.equal(studentRecord.fields.text, undefined);
if (withStorage) {
  assert.equal(studentRecord.fields.attachmentPath.stringValue, attachmentPath);
  await fetchAttachment(await signIn(instructor), 200);
  await commit('owner', [write(`users/${instructor.id}`, { active: false }, ['active'])]);
  await fetchAttachment(instructorToken, 403);
  await commit('owner', [write(`users/${instructor.id}`, { active: true }, ['active'])]);
  await fetchAttachment(instructorToken, 200); // The original bytes remain available after restoration.
}
assert.equal((await read(await signIn(instructor), notesPath)).fields.text.stringValue, notes);
await read(studentToken, notesPath, 403);
await read(otherInstructorToken, notesPath, 403);
await commit(instructorToken, [write(notesPath, { text: 'Duplicate completion' })], 403);
const legacyId = `legacy-${suffix}`;
await commit('owner', [write(`bookings/${legacyId}`, {
  studentId: student.id, instructorId: instructor.id, slotId, status: 'completed', topic: 'Legacy consultation', createdAt: start,
})]);
assert.equal((await read(instructorToken, `bookings/${legacyId}`)).fields.topic.stringValue, 'Legacy consultation');
await read(instructorToken, `sessionNotes/${legacyId}`, 404);

// Separate fixture so the completed booking above remains intact.
const directSlot = `direct-slot-${suffix}`;
const directBooking = `direct-booking-${suffix}`;
const directReason = 'Instructor has a scheduling conflict.';
await commit(instructorToken, [write(`slots/${directSlot}`, slotData)]);
await commit(studentToken, [
  write(`slots/${directSlot}`, { bookingId: directBooking, isLocked: true, inQueue: true }, ['bookingId', 'isLocked', 'inQueue']),
  write(`bookings/${directBooking}`, {
    studentId: student.id, instructorId: instructor.id, slotId: directSlot,
    topic: 'Direct cancellation test', status: 'pending', statusBeforeCancel: 'confirmed', createdAt: new Date(),
  }),
]);
await commit(instructorToken, [write(`bookings/${directBooking}`, { status: 'confirmed' }, ['status'])]);
const directUpdate = write(`bookings/${directBooking}`, { status: 'canceled', cancellationReason: directReason }, ['status', 'cancellationReason']);
const directRelease = write(`slots/${directSlot}`, { bookingId: directBooking, isLocked: false, inQueue: false }, ['bookingId', 'isLocked', 'inQueue']);
const directNotification = write(`notifications/direct-${suffix}`, { bookingId: directBooking, userId: student.id, message: directReason, createdAt: new Date(), read: false });
await commit(studentToken, [directUpdate, directRelease, directNotification], 403);
await commit(otherInstructorToken, [directUpdate, directRelease, directNotification], 403);
await commit(instructorToken, [directUpdate], 403);
await commit(instructorToken, [directUpdate, directRelease, directNotification]);
assert.equal((await read(studentToken, `bookings/${directBooking}`)).fields.cancellationReason.stringValue, directReason);
assert.equal((await read(studentToken, `slots/${directSlot}`)).fields.isLocked.booleanValue, false);
assert.equal((await read(studentToken, `notifications/direct-${suffix}`)).fields.message.stringValue, directReason);
await commit(instructorToken, [directUpdate, directRelease, directNotification], 403);
console.log('Direct instructor cancellation rules checks passed.');

// Thirty minutes ahead is necessarily today or tomorrow in Philippine time.
const lateSlot = `late-slot-${suffix}`;
const lateBooking = `late-booking-${suffix}`;
const lateReason = 'Unexpected emergency requiring cancellation.';
const lateStart = new Date(Date.now() + 1800000);
await commit(instructorToken, [write(`slots/${lateSlot}`, { ...slotData, start: lateStart, end: new Date(lateStart.getTime() + 1800000) })]);
const lateLock = (locked) => write(`slots/${lateSlot}`, { bookingId: lateBooking, isLocked: locked, inQueue: locked }, ['bookingId', 'isLocked', 'inQueue']);
const lateUpdate = (data) => write(`bookings/${lateBooking}`, data, Object.keys(data));
await commit(studentToken, [lateLock(true), write(`bookings/${lateBooking}`, {
  studentId: student.id, instructorId: instructor.id, slotId: lateSlot, topic: 'Emergency test',
  status: 'pending', statusBeforeCancel: 'confirmed', createdAt: new Date(),
})]);
await commit(instructorToken, [lateUpdate({ status: 'confirmed' })]);
await commit(instructorToken, [lateUpdate({ status: 'canceled', cancellationReason: lateReason }), lateLock(false)], 403);
const lateProposal = { status: 'changeRequested', statusBeforeChange: 'confirmed', changeRequestedBy: instructor.id,
  changeReason: lateReason, proposedSlotId: null, changeEmergency: false };
await commit(instructorToken, [lateUpdate(lateProposal)], 403);
await commit(instructorToken, [lateUpdate({ ...lateProposal, changeEmergency: true })]);
assert.equal((await read(studentToken, `slots/${lateSlot}`)).fields.isLocked.booleanValue, true);
const emergencyAccept = [lateUpdate({ status: 'canceled', cancellationReason: lateReason,
  changeRequestedBy: null, changeReason: null, proposedSlotId: null, changeEmergency: false }), lateLock(false)];
await commit(instructorToken, emergencyAccept, 403);
await commit(studentToken, emergencyAccept);
assert.equal((await read(studentToken, `bookings/${lateBooking}`)).fields.status.stringValue, 'canceled');
assert.equal((await read(studentToken, `slots/${lateSlot}`)).fields.isLocked.booleanValue, false);
console.log('Emergency cancellation requires both participants.');

if (withStorage) {
  // Storage uses the auth link plus the booking (two Firestore documents).
  // Revoking access must remove that link, not just flip the user active flag.
  await commit('owner', [{ delete: `${documents}/authProfiles/${instructor.uid}` }]);
  await fetchAttachment(instructorToken, 403);
  await read(instructorToken, notesPath, 403);
}

console.log('Auth and Firestore emulator checks passed for role linking, reset, access, booking, approval, rescheduling, and completion.');
console.log('Session notes checks passed for atomic completion, retry, persisted reads, legacy records, and private access.');
if (withStorage) console.log('Storage emulator checks passed for staged upload, retry, assigned instructor download, and denied access.');
