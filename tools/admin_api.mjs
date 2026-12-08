import { randomBytes } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { createServer } from 'node:http';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { cert, initializeApp } from 'firebase-admin/app';
import { getAuth } from 'firebase-admin/auth';
import { FieldValue, getFirestore } from 'firebase-admin/firestore';

const toolsDirectory = dirname(fileURLToPath(import.meta.url));
const serviceAccountPath = resolve(
  toolsDirectory,
  process.env.FIREBASE_SERVICE_ACCOUNT_PATH ?? './serviceAccountKey.json',
);
const authEmulatorHost = process.env.FIREBASE_AUTH_EMULATOR_HOST;
const firestoreEmulatorHost = process.env.FIRESTORE_EMULATOR_HOST;
const usingEmulators = Boolean(authEmulatorHost || firestoreEmulatorHost);

if (Boolean(authEmulatorHost) !== Boolean(firestoreEmulatorHost)) {
  throw new Error('Set both FIREBASE_AUTH_EMULATOR_HOST and FIRESTORE_EMULATOR_HOST, or neither.');
}

let projectId;
const appOptions = {};
if (usingEmulators) {
  projectId = process.env.FIREBASE_PROJECT_ID ?? 'demo-hiraya';
} else {
  if (process.env.ALLOW_PRODUCTION_PROVISIONING !== 'true') {
    throw new Error('Set ALLOW_PRODUCTION_PROVISIONING=true to enable writes to the configured Firebase project.');
  }
  const serviceAccount = JSON.parse(await readFile(serviceAccountPath, 'utf8'));
  projectId = process.env.FIREBASE_PROJECT_ID ?? serviceAccount.project_id;
  if (!projectId || projectId !== serviceAccount.project_id) {
    throw new Error('The Firebase project must match the service account project.');
  }
  appOptions.credential = cert(serviceAccount);
}
appOptions.projectId = projectId;

initializeApp(appOptions);

const auth = getAuth();
const firestore = getFirestore();
const statusChangesInProgress = new Set();
const port = Number(process.env.PORT ?? 8787);
const host = process.env.HOST ?? '127.0.0.1';
const allowedOrigin = process.env.CORS_ORIGIN;
const mailgunApiKey = process.env.MAILGUN_API_KEY;
const mailgunDomain = process.env.MAILGUN_DOMAIN;
const mailgunFrom = process.env.MAILGUN_FROM;
const mailgunBaseUrl = new URL(process.env.MAILGUN_BASE_URL ?? 'https://api.mailgun.net');
const mailgunBasePath = mailgunBaseUrl.pathname.replace(/\/+$/, '');
const mailgunConfig = [mailgunApiKey, mailgunDomain, mailgunFrom];
const mailgunConfigured = mailgunConfig.every(Boolean);
const mailgunPartiallyConfigured = mailgunConfig.some(Boolean) && !mailgunConfigured;

if (mailgunPartiallyConfigured) {
  throw new Error('Set MAILGUN_API_KEY, MAILGUN_DOMAIN, and MAILGUN_FROM together.');
}
if (
  mailgunBaseUrl.protocol !== 'https:' &&
  !['127.0.0.1', 'localhost', '[::1]'].includes(mailgunBaseUrl.hostname)
) {
  throw new Error('MAILGUN_BASE_URL must use HTTPS except for a local test server.');
}

function respond(response, status, body) {
  response.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8' });
  response.end(JSON.stringify(body));
}

function fail(status, message) {
  const error = new Error(message);
  error.statusCode = status;
  return error;
}

function applyCors(request, response) {
  const origin = request.headers.origin;
  if (!origin) return;
  if (!allowedOrigin || origin !== allowedOrigin) {
    throw fail(403, 'This app origin is not allowed. Configure CORS_ORIGIN for the Flutter web origin.');
  }
  response.setHeader('Access-Control-Allow-Origin', origin);
  response.setHeader('Vary', 'Origin');
  response.setHeader('Access-Control-Allow-Headers', 'Authorization, Content-Type');
  response.setHeader('Access-Control-Allow-Methods', 'POST, OPTIONS');
}

async function readJson(request) {
  const chunks = [];
  let size = 0;
  for await (const chunk of request) {
    size += chunk.length;
    if (size > 16_384) throw fail(413, 'Request body is too large.');
    chunks.push(chunk);
  }
  try {
    return JSON.parse(Buffer.concat(chunks).toString('utf8'));
  } catch {
    throw fail(400, 'Request body must be valid JSON.');
  }
}

async function requireActiveAdmin(request) {
  const authorization = request.headers.authorization;
  const token = authorization?.match(/^Bearer (.+)$/)?.[1];
  if (!token) throw fail(401, 'Sign in as an active administrator to continue.');

  let identity;
  try {
    identity = await auth.verifyIdToken(token, true);
  } catch {
    throw fail(401, 'Your sign-in has expired. Sign in again and retry.');
  }

  const link = await firestore.collection('authProfiles').doc(identity.uid).get();
  const profileId = link.data()?.profileId;
  if (typeof profileId !== 'string' || profileId.length === 0 || profileId.includes('/')) {
    throw fail(403, 'This account does not have an active administrator profile.');
  }
  const profile = await firestore.collection('users').doc(profileId).get();
  checkActiveAdminProfile(profile);
  return { uid: identity.uid, profile: profile.ref };
}

function checkActiveAdminProfile(profile) {
  if (profile.data()?.role !== 'admin' || profile.data()?.active !== true) {
    throw fail(403, 'This action is restricted to active administrators.');
  }
}

function validateProfileId(profileId) {
  if (typeof profileId !== 'string' || !profileId.trim() || profileId.includes('/') ||
      profileId === '.' || profileId === '..' || /^__.*__$/.test(profileId) ||
      Buffer.byteLength(profileId) > 1500) {
    throw fail(400, 'Provide a valid profile ID.');
  }
  return profileId;
}

function validateName(input) {
  const name = typeof input === 'string' ? input.trim() : '';
  if (!name || name.length > 120) throw fail(400, 'Name is required and must be 120 characters or fewer.');
  return name;
}

const memberDepartments = new Map([
  ['student', [
    'BS in Computer Science (BSCS)',
    'BS in Information Technology (BSIT)',
    'BS in Computer Engineering (BSCpE)',
    'BS in Business Administration (BSBA)',
    'BS in Accounting Information System (BSAIS)',
    'BS in Accountancy (BSA)',
    'BS in Hospitality Management (BSHM)',
    'BS in Tourism Management (BSTM)',
    'Bachelor of Multimedia Arts (BMMA)',
    'BA in Communication (BACOMM)',
  ]],
  ['instructor', ['IT Department', 'Business & Accountancy', 'Hospitality & Tourism', 'Arts & Sciences']],
  ['admin', ['Administration']],
]);

function normalizeDepartment(value) {
  return value.trim().toLowerCase().replace(/\s+/g, ' ');
}

function recognizedDepartment(role, stored) {
  if (typeof stored !== 'string') return undefined;
  const value = normalizeDepartment(stored);
  return (memberDepartments.get(role) ?? []).find((choice) => {
    const normalized = normalizeDepartment(choice);
    if (value === normalized) return true;
    if (role !== 'student') return false;

    const [title, suffix] = normalized.split(' (');
    const abbreviation = suffix.slice(0, -1);
    const legacyTitle = title.replace(' in ', ' ');
    return [title, legacyTitle, abbreviation, `${legacyTitle} (${abbreviation})`].includes(value);
  });
}

function validateDepartment(role, department) {
  if (!memberDepartments.get(role)?.includes(department)) {
    throw fail(400, role === 'student'
      ? 'Choose a valid student program.'
      : 'Choose a valid department for this role.');
  }
  return department;
}

function validateInput(input, role) {
  if (!input || typeof input !== 'object' || Array.isArray(input)) {
    throw fail(400, 'Provide a name and email address.');
  }
  const name = validateName(input.name);
  // Auth treats emails case-insensitively; normalize so duplicate checks match.
  const email = typeof input.email === 'string' ? input.email.trim().toLowerCase() : '';
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) || email.length > 254) {
    throw fail(400, 'Enter a valid email address.');
  }
  if (role !== 'admin' && !['student', 'instructor'].includes(input.role)) {
    throw fail(400, 'Role must be student or instructor.');
  }
  const department = validateDepartment(role, input.department);
  return { name, email, department, role };
}

async function updateMember(input) {
  if (!input || typeof input !== 'object' || Array.isArray(input)) {
    throw fail(400, 'Provide a profile ID and the fields to update.');
  }
  if (Object.keys(input).some((key) => !['profileId', 'name', 'department'].includes(key))) {
    throw fail(400, 'Only name and department can be updated.');
  }

  const profileId = validateProfileId(input.profileId);

  const name = Object.hasOwn(input, 'name') ? validateName(input.name) : undefined;
  const hasDepartment = Object.hasOwn(input, 'department');
  if (name === undefined && !hasDepartment) {
    throw fail(400, 'Provide a name or department to update.');
  }

  const profile = firestore.collection('users').doc(profileId);
  await firestore.runTransaction(async (transaction) => {
    const snapshot = await transaction.get(profile);
    if (!snapshot.exists) throw fail(404, 'Member profile not found.');

    const current = snapshot.data();
    const department = validateDepartment(current.role, hasDepartment
      ? input.department
      : recognizedDepartment(current.role, current.department));
    const changes = {};
    if (name !== undefined && name !== current.name) changes.name = name;
    if (hasDepartment && department !== current.department) changes.department = department;
    if (Object.keys(changes).length) transaction.update(profile, changes);
  });
  return { profileId };
}

async function changeMemberStatus(input, caller, action) {
  if (!input || typeof input !== 'object' || Array.isArray(input) ||
      Object.keys(input).some((key) => key !== 'profileId')) {
    throw fail(400, 'Provide only the member profile ID.');
  }
  const profileId = validateProfileId(input.profileId);
  const restoring = action === 'restore';
  const profile = firestore.collection('users').doc(profileId);
  if (!restoring && profileId === caller.profile.id) {
    throw fail(403, 'You cannot deactivate your own administrator account. At least one active administrator must remain.');
  }
  if (statusChangesInProgress.has(profileId)) {
    throw fail(409, 'An account status change is already in progress. Try again shortly.');
  }

  statusChangesInProgress.add(profileId);
  try {
    const uid = await firestore.runTransaction(async (transaction) => {
      // Read the caller in the same transaction that makes the target inactive.
      // This leaves an active admin even if two admins try to deactivate each other.
      checkActiveAdminProfile(await transaction.get(caller.profile));
      const target = (await transaction.get(profile)).data();
      if (!target) throw fail(404, 'Member profile not found.');
      if (!['admin', 'student', 'instructor'].includes(target.role)) {
        throw fail(409, 'This profile has an unsupported role.');
      }
      if (target.accountStatusChange && target.accountStatusChange !== action) {
        throw fail(409, 'Retry the pending account status change before starting another.');
      }

      const links = await transaction.get(
        firestore.collection('authProfiles').where('profileId', '==', profileId).limit(2),
      );
      if (links.size !== 1) {
        throw fail(409, 'This profile must have exactly one linked sign-in account.');
      }
      const uid = links.docs[0].id;
      if (!restoring && uid === caller.uid) {
        throw fail(403, 'You cannot deactivate your own administrator account.');
      }
      if (restoring && target.active !== false && !target.accountStatusChange) return null;
      // The profile denies protected access before Auth is disabled and stays
      // inactive until Auth is re-enabled. A retry resumes the recorded action.
      transaction.update(profile, { active: false, accountStatusChange: action });
      return uid;
    });

    if (uid !== null) {
      await auth.updateUser(uid, { disabled: !restoring });
      await profile.update({ active: restoring, accountStatusChange: FieldValue.delete() });
    }
    return { profileId, active: restoring };
  } finally {
    statusChangesInProgress.delete(profileId);
  }
}

async function sendSetupEmail(member, passwordResetLink) {
  const form = new FormData();
  form.set('from', mailgunFrom);
  form.set('to', member.email);
  form.set('subject', 'Set up your Hiraya account');
  form.set(
    'text',
    `Hi ${member.name},\n\nUse this link to set your password and complete your Hiraya account setup:\n${passwordResetLink}`,
  );

  const response = await fetch(
    `${mailgunBaseUrl.origin}${mailgunBasePath}/v3/${encodeURIComponent(mailgunDomain)}/messages`,
    {
      method: 'POST',
      headers: {
        Authorization: `Basic ${Buffer.from(`api:${mailgunApiKey}`).toString('base64')}`,
      },
      body: form,
      signal: AbortSignal.timeout(10_000),
    },
  );

  if (!response.ok) {
    const details = (await response.text()).slice(0, 1000);
    throw new Error(`Mailgun request failed with status ${response.status}: ${details}`);
  }
}

async function provision(input, role) {
  const member = validateInput(input, role);
  try {
    await auth.getUserByEmail(member.email);
    throw fail(409, 'An Auth account already exists for this email.');
  } catch (error) {
    if (error.statusCode) throw error;
    if (error?.code !== 'auth/user-not-found') throw error;
  }

  let user;
  try {
    user = await auth.createUser({
      email: member.email,
      password: randomBytes(48).toString('base64url'),
      displayName: member.name,
    });
  } catch (error) {
    if (error?.code === 'auth/email-already-exists') {
      throw fail(409, 'An Auth account already exists for this email.');
    }
    throw error;
  }

  let provisioned;
  try {
    const profileId = `${member.role}-${randomBytes(8).toString('hex')}`;
    const batch = firestore.batch();
    batch.create(firestore.doc(`users/${profileId}`), {
      name: member.name,
      role: member.role,
      department: member.department,
      active: true,
    });
    batch.create(firestore.doc(`authProfiles/${user.uid}`), { profileId });
    const passwordResetLink = await auth.generatePasswordResetLink(member.email);
    await batch.commit();
    provisioned = { email: member.email, profileId, passwordResetLink };
  } catch (error) {
    try {
      await auth.deleteUser(user.uid);
    } catch (cleanupError) {
      console.error(`Could not remove Auth user ${user.uid} after a provisioning failure.`, cleanupError);
      throw new Error('Provisioning failed and the new Auth account could not be removed. Check the server logs.');
    }
    throw error;
  }

  let emailSent = false;
  if (mailgunConfigured) {
    try {
      await sendSetupEmail(member, provisioned.passwordResetLink);
      emailSent = true;
    } catch (error) {
      console.error('Could not send the account setup email through Mailgun.', error);
    }
  }

  return { ...provisioned, emailSent };
}

const server = createServer(async (request, response) => {
  try {
    applyCors(request, response);
    if (request.method === 'OPTIONS') {
      response.writeHead(204);
      response.end();
      return;
    }

    const url = new URL(request.url, 'http://localhost');
    if (request.method === 'GET' && url.pathname === '/health') {
      respond(response, 200, { status: 'ok', mailgunConfigured });
      return;
    }
    if (request.method !== 'POST' || ![
      '/api/members', '/api/admins', '/api/members/update',
      '/api/members/deactivate', '/api/members/restore',
    ].includes(url.pathname)) {
      throw fail(404, 'Endpoint not found.');
    }
    if (!request.headers['content-type']?.startsWith('application/json')) {
      throw fail(415, 'Content-Type must be application/json.');
    }

    const caller = await requireActiveAdmin(request);
    const input = await readJson(request);
    if (url.pathname === '/api/members/update') {
      respond(response, 200, await updateMember(input));
      return;
    }
    if (url.pathname === '/api/members/deactivate' || url.pathname === '/api/members/restore') {
      const action = url.pathname === '/api/members/restore' ? 'restore' : 'deactivate';
      respond(response, 200, await changeMemberStatus(input, caller, action));
      return;
    }
    const createAdmin = url.pathname === '/api/admins';
    if (!createAdmin && !['student', 'instructor'].includes(input?.role)) {
      throw fail(400, 'The member endpoint only supports student or instructor roles.');
    }
    const role = createAdmin ? 'admin' : input.role;
    const result = await provision(input, role);
    respond(response, 201, result);
  } catch (error) {
    const status = error.statusCode ?? 500;
    if (status >= 500) console.error('Admin API request failed.', error);
    respond(response, status, {
      error: status >= 500 ? 'The request could not be completed.' : error.message,
    });
  }
});

server.listen(port, host, () => {
  console.log(`Hiraya admin API listening on http://${host}:${port}`);
  console.log(`Mailgun delivery ${mailgunConfigured ? 'is configured' : 'is not configured'}.`);
});
