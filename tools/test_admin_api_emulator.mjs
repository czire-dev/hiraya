import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { spawn } from 'node:child_process';
import { createServer } from 'node:http';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';

const PROJECT_ID = 'demo-hiraya';
const authEmulator = process.env.AUTH_EMULATOR_URL
  ?? 'http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1';
const firestoreEmulator = process.env.FIRESTORE_EMULATOR_URL
  ?? 'http://127.0.0.1:8080/v1';
const documents = `projects/${PROJECT_ID}/databases/(default)/documents`;
const testId = randomUUID();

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
  return {
    status: response.status,
    data: text ? JSON.parse(text) : null,
  };
}

async function createAuthUser(email, password) {
  const response = await request(
    `${authEmulator}/accounts:signUp?key=demo-api-key`,
    {
      method: 'POST',
      body: { email, password, returnSecureToken: true },
    },
  );
  assert.equal(response.status, 200, `Auth emulator sign-up failed: ${JSON.stringify(response.data)}`);
  return response.data;
}

function firestoreFields(data) {
  return Object.fromEntries(
    Object.entries(data).map(([key, value]) => [
      key,
      typeof value === 'boolean' ? { booleanValue: value } : { stringValue: value },
    ]),
  );
}

function firestoreWrite(path, data) {
  return {
    update: { name: `${documents}/${path}`, fields: firestoreFields(data) },
    currentDocument: { exists: false },
  };
}

async function seed(adminUid, studentUid) {
  const response = await request(`${firestoreEmulator}/${documents}:commit`, {
    method: 'POST',
    token: 'owner',
    body: {
      writes: [
        firestoreWrite(`authProfiles/${adminUid}`, { profileId: 'admin-fixture' }),
        firestoreWrite(`users/admin-fixture`, {
          name: 'Test Admin',
          role: 'admin',
          department: 'Testing',
          active: true,
        }),
        firestoreWrite(`authProfiles/${studentUid}`, { profileId: 'student-fixture' }),
        firestoreWrite(`users/student-fixture`, {
          name: 'Test Student',
          role: 'student',
          department: 'Testing',
          active: true,
        }),
        firestoreWrite('users/instructor-fixture', {
          name: 'Test Instructor',
          role: 'instructor',
          active: true,
        }),
        firestoreWrite(`bookings/completed-${testId}`, {
          studentId: 'another-student',
          instructorId: 'instructor-fixture',
          slotId: 'completed-slot',
          status: 'completed',
        }),
        firestoreWrite(`sessionNotes/completed-${testId}`, {
          text: 'Private instructor session notes.',
        }),
      ],
    },
  });
  assert.equal(response.status, 200, `Firestore emulator seeding failed: ${JSON.stringify(response.data)}`);
}

async function findAuthProfile(profileId) {
  const response = await request(`${firestoreEmulator}/${documents}/authProfiles?pageSize=1000`, {
    token: 'owner',
  });
  assert.equal(response.status, 200, `Could not inspect emulator profiles: ${JSON.stringify(response.data)}`);
  return response.data.documents?.find(
    (document) => document.fields.profileId.stringValue === profileId,
  );
}

async function waitForServer(url, child) {
  for (let attempt = 0; attempt < 40; attempt += 1) {
    if (child.exitCode !== null) throw new Error(`Admin API exited with code ${child.exitCode}.`);
    try {
      const response = await fetch(url);
      if (response.ok) return;
    } catch {
      await delay(250);
    }
  }
  throw new Error('Admin API did not become ready.');
}

async function choosePort() {
  const probe = createServer();
  await new Promise((resolve, reject) => {
    probe.once('error', reject);
    probe.listen(0, '127.0.0.1', resolve);
  });
  const address = probe.address();
  if (!address || typeof address === 'string') throw new Error('Could not reserve a local API port.');
  await new Promise((resolve, reject) => probe.close((error) => error ? reject(error) : resolve()));
  return address.port;
}

async function startMailgunStub() {
  const messages = [];
  const server = createServer(async (request, response) => {
    const chunks = [];
    for await (const chunk of request) chunks.push(chunk);
    const body = Buffer.concat(chunks).toString('utf8');
    messages.push({
      method: request.method,
      url: request.url,
      authorization: request.headers.authorization,
      body,
    });
    const failed = body.includes('mailgun-failure-');
    response.writeHead(failed ? 500 : 200, { 'Content-Type': 'application/json' });
    response.end(JSON.stringify(
      failed
        ? { message: 'Test delivery failure.' }
        : { id: '<test@mailgun.test>', message: 'Queued. Thank you.' },
    ));
  });
  await new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(0, '127.0.0.1', resolve);
  });
  const address = server.address();
  if (!address || typeof address === 'string') throw new Error('Could not start the Mailgun stub.');
  return { server, messages, url: `http://127.0.0.1:${address.port}` };
}

const admin = await createAuthUser(`admin-${testId}@hiraya.test`, 'Admin-Test-Password-1!');
const student = await createAuthUser(`student-${testId}@hiraya.test`, 'Student-Test-Password-1!');
await seed(admin.localId, student.localId);

const port = await choosePort();
const apiUrl = `http://127.0.0.1:${port}`;
const mailgun = await startMailgunStub();
const api = spawn(process.execPath, [fileURLToPath(new URL('./admin_api.mjs', import.meta.url))], {
  env: {
    ...process.env,
    FIREBASE_AUTH_EMULATOR_HOST: new URL(authEmulator).host,
    FIRESTORE_EMULATOR_HOST: new URL(firestoreEmulator).host,
    FIREBASE_PROJECT_ID: PROJECT_ID,
    PORT: String(port),
    HOST: '127.0.0.1',
    MAILGUN_API_KEY: 'test-mailgun-key',
    MAILGUN_DOMAIN: 'sandbox.example.test',
    MAILGUN_FROM: 'Hiraya <postmaster@sandbox.example.test>',
    MAILGUN_BASE_URL: mailgun.url,
  },
  stdio: 'inherit',
});

try {
  await waitForServer(`${apiUrl}/health`, api);

  const updateMember = (body, token = admin.idToken) =>
    request(`${apiUrl}/api/members/update`, { method: 'POST', token, body });
  const readMember = (profileId) =>
    request(`${firestoreEmulator}/${documents}/users/${profileId}`, { token: admin.idToken });

  const originalAdmin = await readMember('admin-fixture');
  const originalStudent = await readMember('student-fixture');
  assert.equal(originalAdmin.status, 200);
  assert.equal(originalStudent.status, 200);
  assert.equal((await updateMember({ profileId: 'student-fixture', name: 'Unauthorized' }, student.idToken)).status, 403);
  assert.equal((await updateMember({ profileId: 'student-fixture', name: 'Unauthorized' }, null)).status, 401);
  for (const forbiddenFields of [{ role: 'admin' }, { active: false }, { email: 'changed@hiraya.test' }]) {
    const response = await updateMember({ profileId: 'student-fixture', name: 'Rejected', ...forbiddenFields });
    assert.equal(response.status, 400, 'Unsupported fields must reject the whole update.');
  }
  for (const invalidFields of [{ name: ' ' }, { name: 'a'.repeat(121) }, { department: null }, { department: 'a'.repeat(121) }]) {
    assert.equal((await updateMember({ profileId: 'student-fixture', ...invalidFields })).status, 400);
  }
  assert.equal((await updateMember({ profileId: 'student-fixture' })).status, 400);
  assert.equal((await updateMember({ profileId: 'student-fixture/invalid/path', name: 'Invalid' })).status, 400);
  assert.equal((await updateMember({ profileId: `missing-${testId}`, name: 'Missing' })).status, 404);
  assert.deepEqual(await readMember('student-fixture'), originalStudent);

  const studentEdit = { profileId: 'student-fixture', department: '  Science  ' };
  assert.deepEqual(await updateMember(studentEdit), { status: 200, data: { profileId: 'student-fixture' } });
  const updatedStudent = await readMember('student-fixture');
  assert.equal(updatedStudent.status, 200);
  assert.equal(updatedStudent.data.name, originalStudent.data.name);
  assert.deepEqual(updatedStudent.data.fields, firestoreFields({
    name: 'Test Student', role: 'student', department: 'Science', active: true,
  }));
  assert.deepEqual(await readMember('admin-fixture'), originalAdmin, 'Only the selected profile should change.');
  assert.equal((await updateMember(studentEdit)).status, 200);
  assert.deepEqual(await readMember('student-fixture'), updatedStudent, 'Retrying an applied edit must not rewrite it.');

  assert.equal((await updateMember({ profileId: 'admin-fixture', name: '  Updated Admin  ' })).status, 200);
  assert.deepEqual((await readMember('admin-fixture')).data.fields, firestoreFields({
    name: 'Updated Admin', role: 'admin', department: 'Testing', active: true,
  }));
  const originalInstructor = await readMember('instructor-fixture');
  assert.equal(originalInstructor.status, 200);
  assert.equal((await updateMember({ profileId: 'instructor-fixture', department: '' })).status, 200);
  assert.deepEqual(await readMember('instructor-fixture'), originalInstructor);
  assert.equal((await updateMember({ profileId: 'instructor-fixture', name: 'Updated Instructor', department: 'Arts' })).status, 200);
  assert.deepEqual((await readMember('instructor-fixture')).data.fields, firestoreFields({
    name: 'Updated Instructor', role: 'instructor', department: 'Arts', active: true,
  }));
  assert.equal((await updateMember({ profileId: 'instructor-fixture', department: ' ' })).status, 200);
  assert.equal((await readMember('instructor-fixture')).data.fields.department.stringValue, '');

  const completedBooking = await request(
    `${firestoreEmulator}/${documents}/bookings/completed-${testId}`,
    { token: admin.idToken },
  );
  assert.equal(completedBooking.status, 200, 'Admin should be able to read a completed booking.');
  assert.equal(completedBooking.data.fields.status.stringValue, 'completed');

  const allBookings = await request(`${firestoreEmulator}/${documents}/bookings`, {
    token: admin.idToken,
  });
  assert.equal(allBookings.status, 200, 'Admin should be able to list consultations.');
  assert.ok(
    allBookings.data.documents?.some((document) => document.name.endsWith(`completed-${testId}`)),
    'Admin booking list should include the completed consultation.',
  );

  const studentBooking = await request(
    `${firestoreEmulator}/${documents}/bookings/completed-${testId}`,
    { token: student.idToken },
  );
  assert.equal(studentBooking.status, 403, 'A non-participant student must not read another booking.');

  const studentBookingList = await request(`${firestoreEmulator}/${documents}/bookings`, {
    token: student.idToken,
  });
  assert.equal(studentBookingList.status, 403, 'A student must not list all consultations.');

  const adminSessionNotes = await request(
    `${firestoreEmulator}/${documents}/sessionNotes/completed-${testId}`,
    { token: admin.idToken },
  );
  assert.equal(adminSessionNotes.status, 403, 'Admin monitoring must not expose instructor session notes.');

  const created = await request(`${apiUrl}/api/members`, {
    method: 'POST',
    token: admin.idToken,
    body: {
      name: 'Provisioned Test Member',
      email: `member-${testId}@hiraya.test`,
      role: 'student',
    },
  });
  assert.equal(created.status, 201, `Admin member creation failed: ${JSON.stringify(created.data)}`);
  assert.equal(created.data.emailSent, true, 'The setup email should be sent through Mailgun.');
  assert.match(created.data.passwordResetLink, /^https?:\/\//);
  assert.equal(mailgun.messages.length, 1, 'Mailgun should receive one setup email.');
  assert.equal(mailgun.messages[0].method, 'POST');
  assert.equal(mailgun.messages[0].url, '/v3/sandbox.example.test/messages');
  assert.equal(
    mailgun.messages[0].authorization,
    `Basic ${Buffer.from('api:test-mailgun-key').toString('base64')}`,
  );
  assert.ok(mailgun.messages[0].body.includes(created.data.email));
  assert.ok(mailgun.messages[0].body.includes(created.data.passwordResetLink));

  const mailgunFailure = await request(`${apiUrl}/api/members`, {
    method: 'POST',
    token: admin.idToken,
    body: {
      name: 'Mailgun Failure Test Member',
      email: `mailgun-failure-${testId}@hiraya.test`,
      role: 'student',
    },
  });
  assert.equal(mailgunFailure.status, 201, 'Member provisioning should finish if Mailgun is unavailable.');
  assert.equal(mailgunFailure.data.emailSent, false);
  assert.match(mailgunFailure.data.passwordResetLink, /^https?:\/\//);

  const profile = await request(
    `${firestoreEmulator}/${documents}/users/${created.data.profileId}`,
    { token: admin.idToken },
  );
  assert.equal(profile.status, 200);
  assert.equal(profile.data.fields.role.stringValue, 'student');
  assert.equal(profile.data.fields.active.booleanValue, true);

  const authProfile = await findAuthProfile(created.data.profileId);
  assert.ok(authProfile, 'New Auth account must have a linked profile.');

  const duplicate = await request(`${apiUrl}/api/members`, {
    method: 'POST',
    token: admin.idToken,
    body: {
      name: 'Duplicate Test Member',
      email: `member-${testId}@hiraya.test`,
      role: 'student',
    },
  });
  assert.equal(duplicate.status, 409, 'Duplicate Auth emails must be rejected.');

  const caseDuplicate = await request(`${apiUrl}/api/members`, {
    method: 'POST',
    token: admin.idToken,
    body: {
      name: 'Duplicate Test Member',
      email: `MEMBER-${testId}@Hiraya.Test`,
      role: 'instructor',
    },
  });
  assert.equal(caseDuplicate.status, 409, 'Duplicate emails must be rejected regardless of letter case.');

  // The member sets a password from the reset link and signs in with the provisioned role.
  const oobCode = new URL(created.data.passwordResetLink).searchParams.get('oobCode');
  assert.ok(oobCode, 'Password-reset link must contain an action code.');
  const memberPassword = 'Member-Chosen-Password-1!';
  const reset = await request(`${authEmulator}/accounts:resetPassword?key=demo-api-key`, {
    method: 'POST',
    body: { oobCode, newPassword: memberPassword },
  });
  assert.equal(reset.status, 200, `Member could not set a password: ${JSON.stringify(reset.data)}`);
  const memberSignIn = await request(`${authEmulator}/accounts:signInWithPassword?key=demo-api-key`, {
    method: 'POST',
    body: { email: `member-${testId}@hiraya.test`, password: memberPassword, returnSecureToken: true },
  });
  assert.equal(memberSignIn.status, 200, `Member sign-in failed: ${JSON.stringify(memberSignIn.data)}`);
  const memberLink = await request(
    `${firestoreEmulator}/${documents}/authProfiles/${memberSignIn.data.localId}`,
    { token: memberSignIn.data.idToken },
  );
  assert.equal(memberLink.status, 200, 'Member must be able to read their own auth link.');
  assert.equal(memberLink.data.fields.profileId.stringValue, created.data.profileId);
  const memberProfile = await request(
    `${firestoreEmulator}/${documents}/users/${created.data.profileId}`,
    { token: memberSignIn.data.idToken },
  );
  assert.equal(memberProfile.status, 200, 'Member must be able to open their own profile.');
  assert.equal(memberProfile.data.fields.role.stringValue, 'student', 'Member must sign in with the provisioned role.');

  // Provisioning runs on the server, so the admin's own session is untouched and the
  // member appears when the directory is reloaded.
  const adminLookup = await request(`${authEmulator}/accounts:lookup?key=demo-api-key`, {
    method: 'POST',
    body: { idToken: admin.idToken },
  });
  assert.equal(adminLookup.status, 200, 'Admin session must remain valid after provisioning.');
  assert.equal(adminLookup.data.users?.[0]?.localId, admin.localId, 'Admin must still be the signed-in user.');
  const reloadedDirectory = await request(`${firestoreEmulator}/${documents}/users?pageSize=1000`, {
    token: admin.idToken,
  });
  assert.equal(reloadedDirectory.status, 200, 'Admin must be able to reload the member directory.');
  assert.ok(
    reloadedDirectory.data.documents?.some((document) => document.name.endsWith(`/users/${created.data.profileId}`)),
    'Reloaded member directory must include the new member.',
  );

  const forbidden = await request(`${apiUrl}/api/members`, {
    method: 'POST',
    token: student.idToken,
    body: {
      name: 'Unauthorized Member',
      email: `unauthorized-${testId}@hiraya.test`,
      role: 'student',
    },
  });
  assert.equal(forbidden.status, 403, 'Non-admins must not be able to provision users.');

  const createdAdmin = await request(`${apiUrl}/api/admins`, {
    method: 'POST',
    token: admin.idToken,
    body: {
      name: 'Provisioned Test Admin',
      email: `new-admin-${testId}@hiraya.test`,
    },
  });
  assert.equal(createdAdmin.status, 201, `Admin creation failed: ${JSON.stringify(createdAdmin.data)}`);
  const adminProfile = await request(
    `${firestoreEmulator}/${documents}/users/${createdAdmin.data.profileId}`,
    { token: admin.idToken },
  );
  assert.equal(adminProfile.status, 200);
  assert.equal(adminProfile.data.fields.role.stringValue, 'admin');
  assert.equal(mailgun.messages.length, 3, 'Member and admin provisioning should each attempt delivery.');

  const memberRouteAdminAttempt = await request(`${apiUrl}/api/members`, {
    method: 'POST',
    token: admin.idToken,
    body: {
      name: 'Incorrect Admin Route',
      email: `wrong-route-${testId}@hiraya.test`,
      role: 'admin',
    },
  });
  assert.equal(memberRouteAdminAttempt.status, 400, 'Admin accounts must use the separate admin endpoint.');

  console.log('Admin API emulator checks passed: profile edits and access restrictions, booking access, member linking and password setup, admin session retained, duplicate rejection, and restricted admin creation.');
} finally {
  if (api.exitCode === null) {
    api.kill();
    await new Promise((resolve) => api.once('exit', resolve));
  }
  await new Promise((resolve, reject) =>
    mailgun.server.close((error) => error ? reject(error) : resolve()),
  );
}
