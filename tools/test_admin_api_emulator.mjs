import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { spawn } from 'node:child_process';
import { createServer } from 'node:http';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';

const PROJECT_ID = 'demo-hiraya';
const authEmulator = 'http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1';
const firestoreEmulator = 'http://127.0.0.1:8080/v1';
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
          department: 'Testing',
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

const admin = await createAuthUser(`admin-${testId}@hiraya.test`, 'Admin-Test-Password-1!');
const student = await createAuthUser(`student-${testId}@hiraya.test`, 'Student-Test-Password-1!');
await seed(admin.localId, student.localId);

const port = await choosePort();
const apiUrl = `http://127.0.0.1:${port}`;
const api = spawn(process.execPath, [fileURLToPath(new URL('./admin_api.mjs', import.meta.url))], {
  env: {
    ...process.env,
    FIREBASE_AUTH_EMULATOR_HOST: '127.0.0.1:9099',
    FIRESTORE_EMULATOR_HOST: '127.0.0.1:8080',
    FIREBASE_PROJECT_ID: PROJECT_ID,
    PORT: String(port),
    HOST: '127.0.0.1',
  },
  stdio: 'inherit',
});

try {
  await waitForServer(`${apiUrl}/health`, api);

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
  assert.match(created.data.passwordResetLink, /^https?:\/\//);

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

  console.log('Admin API emulator checks passed: booking access, member linking, duplicate rejection, and restricted admin creation.');
} finally {
  if (api.exitCode === null) {
    api.kill();
    await new Promise((resolve) => api.once('exit', resolve));
  }
}
