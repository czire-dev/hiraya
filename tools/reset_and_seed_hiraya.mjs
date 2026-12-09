import assert from 'node:assert/strict';
import { createHash, randomBytes } from 'node:crypto';
import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { resolve } from 'node:path';
import { parseArgs } from 'node:util';
import { cert, deleteApp, initializeApp } from 'firebase-admin/app';
import { getAuth } from 'firebase-admin/auth';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';
import { buildSeed, demoMembers, displayManilaTime, manilaDate } from './hiraya_demo_seed.mjs';

const liveProject = 'hiraya-student-consultation';
const database = '(default)';
const collections = ['users', 'authProfiles', 'bookings', 'slots', 'notifications', 'sessionNotes'];
const roles = ['admin', 'instructor', 'student'];
const toolsDirectory = fileURLToPath(new URL('.', import.meta.url));
const localDirectory = resolve(toolsDirectory, '../.dart_tool/hiraya-reset');
const adminFields = { name: 'czire.admin', department: 'Administration' };
const hash = (value) => createHash('sha256').update(JSON.stringify(value)).digest('hex');

async function loadJson(path, optional = false) {
  try {
    return JSON.parse(await readFile(path, 'utf8'));
  } catch (error) {
    if (optional && error.code === 'ENOENT') return undefined;
    throw new Error(`Could not read ${path} (${error.code ?? 'invalid JSON'}).`);
  }
}

function writeLocal(path, value) {
  return writeFile(path, `${JSON.stringify(value, null, 2)}\n`, { flag: 'wx', mode: 0o600 });
}

async function inventory(db) {
  const records = new Map();
  async function visit(collection) {
    // listDocuments includes missing parents that still have subcollections.
    const refs = await collection.listDocuments();
    for (let index = 0; index < refs.length; index += 25) {
      await Promise.all(refs.slice(index, index + 25).map(async (ref) => {
        const [snapshot, children] = await Promise.all([ref.get(), ref.listCollections()]);
        if (snapshot.exists) records.set(ref.path, snapshot);
        await Promise.all(children.map(visit));
      }));
    }
  }
  await Promise.all(collections.map((name) => visit(db.collection(name))));
  return new Map([...records].sort(([left], [right]) => left.localeCompare(right)));
}

const version = (snapshot) => snapshot?.exists
  ? [snapshot.updateTime.seconds, snapshot.updateTime.nanoseconds]
  : null;

function sameData(actual, expected) {
  if (expected instanceof Date) return actual instanceof Timestamp && actual.toMillis() === expected.getTime();
  if (expected === null || typeof expected !== 'object') return actual === expected;
  return Boolean(actual) && Object.keys(actual).length === Object.keys(expected).length &&
    Object.entries(expected).every(([key, value]) => sameData(actual[key], value));
}

const accountIdentity = (user) => ({ uid: user.uid, email: user.email ?? null, created: user.metadata.creationTime });
const adminIdentity = (user) => ({ ...accountIdentity(user), claims: hash(user.customClaims ?? {}), disabled: user.disabled });

async function inspect(db, auth, project, selector, credentials) {
  const records = await inventory(db);
  const links = [...records].filter(([path]) => /^authProfiles\/[^/]+$/.test(path));
  const counts = Object.fromEntries(collections.map((name) => [name, { documents: 0, descendants: 0 }]));
  for (const path of records.keys()) {
    const [name, , nested] = path.split('/');
    counts[name][nested ? 'descendants' : 'documents']++;
  }

  const lookup = [
    ...links.map(([, link]) => ({ uid: link.id })),
    ...demoMembers.flatMap(({ uid, email }) => [{ uid }, { email }]),
  ];
  const accounts = new Map();
  for (let i = 0; i < lookup.length; i += 100) {
    const { users } = await auth.getUsers(lookup.slice(i, i + 100));
    for (const user of users) accounts.set(user.uid, user);
  }
  const linked = links.map(([path, link]) => {
    const { profileId } = link.data();
    const profile = typeof profileId === 'string' && !profileId.includes('/') ? records.get(`users/${profileId}`) : undefined;
    return { path, uid: link.id, profileId, profile, account: accounts.get(link.id) };
  });
  const candidates = linked.filter(({ profile, account }) =>
    account?.email && !account.disabled && profile?.data().role === 'admin' && profile.data().active === true);
  const preferred = candidates.filter(({ profile, account }) =>
    [profile.data().name, account.email.split('@')[0]].some((name) => name?.toLowerCase() === 'czire.admin'));
  const choices = selector ? candidates.filter(({ account }) =>
    account.uid === selector || account.email.toLowerCase() === selector.toLowerCase()) :
    preferred.length > 0 ? preferred : candidates;
  const retained = choices.length === 1 ? choices[0] : undefined;

  console.log(`Firebase project: ${project}; Firestore database: ${database}`);
  console.table(counts);
  if (!retained) {
    console.table(candidates.map(({ account, profileId }) => ({ email: account.email, uid: account.uid, profileId })));
    throw new Error('Cannot identify exactly one active, enabled admin. Supply the working email or UID with --retain-admin.');
  }
  const kept = [retained.path, retained.profile.ref.path];
  const preserve = (path) => kept.some((root) => path === root || path.startsWith(`${root}/`));
  const day = manilaDate();
  const seed = buildSeed(day);
  const ambiguous = [];
  const blockers = [];
  const removals = [];
  const actions = [];
  const linkCounts = new Map();
  for (const { profileId } of linked) linkCounts.set(profileId, (linkCounts.get(profileId) ?? 0) + 1);
  for (const item of linked) {
    const { uid, profile, profileId, account } = item;
    let action;
    if (uid === retained.uid) action = 'retain admin';
    else if (demoMembers.some((member) => member.uid === uid)) action = 'reuse demo';
    else if (!account || !profile || !roles.includes(profile.data().role) || linkCounts.get(profileId) !== 1) {
      action = 'leave Auth untouched; ambiguous Firestore link';
      ambiguous.push(`${item.path} → ${JSON.stringify(profileId)}`);
    } else {
      action = 'remove linked Auth account';
      removals.push(accountIdentity(account));
    }
    actions.push({ uid, email: account?.email ?? null, profileId, action });
  }
  for (const member of demoMembers) {
    const { uid, email, profileId } = member;
    const byUid = accounts.get(uid);
    const byEmail = [...accounts.values()].find((user) => user.email === email);
    const credential = credentials?.members?.find((item) => item.uid === uid && item.email === email);
    if ((byUid && (byUid.email !== email || !credential)) || (byEmail && byEmail.uid !== uid) ||
        kept.some((path) => seed.has(path))) {
      blockers.push(`Reserved demo identity conflicts with an existing account or the retained admin: ${uid}`);
    }
    if (!links.some(([, link]) => link.id === uid)) actions.push({ uid, email, profileId, action: byUid ? 'reuse demo' : 'create demo' });
  }
  for (const [path, snapshot] of records) {
    if (/^users\/[^/]+$/.test(path) && !linked.some((item) => item.profile?.id === snapshot.id)) {
      ambiguous.push(`${path} has no Auth link; Firestore only`);
    }
    if (/^sessionNotes\/[^/]+$/.test(path) && !records.has(`bookings/${snapshot.id}`)) {
      ambiguous.push(`${path} has no booking; Firestore only`);
    }
  }

  console.log(`Retain admin: ${retained.account.email} (UID ${retained.uid}, profile ${retained.profileId})`);
  console.table(actions);
  for (const message of ambiguous) console.log(`Review: ${message}`);
  for (const message of blockers) console.log(`Blocked: ${message}`);
  const stale = [...records.keys()].filter((path) => !preserve(path) && !seed.has(path));
  const managed = new Set([...stale, ...seed.keys(), ...kept]);
  const expected = [...managed].sort().map((path) => [path, version(records.get(path))]);
  const plan = {
    project, database, day, admin: { ...adminIdentity(retained.account), profileId: retained.profileId },
    kept, stale, expected, removals, seedHash: hash([...seed]),
  };
  console.log(`${stale.length} Firestore documents to delete, ${seed.size} demo documents to write, and one retained profile to update.`);
  console.log(`Delete scope by collection: ${JSON.stringify(Object.fromEntries(collections.map((name) => [name, stale.filter((path) => path.startsWith(`${name}/`)).length])))}`);
  console.log(`${removals.length} linked Auth accounts to remove. Unlinked/ambiguous Auth, other collections, and Storage are outside the reset.`);
  const descendantPaths = stale.filter((path) => path.split('/').length > 2);
  if (descendantPaths.length) console.log(`Dependent documents to delete:\n${descendantPaths.join('\n')}`);
  return { plan, blockers };
}

async function findUser(auth, uid) {
  try {
    return await auth.getUser(uid);
  } catch (error) {
    if (error.code === 'auth/user-not-found') return undefined;
    throw error;
  }
}

async function runSeed(db, auth, plan, credentials) {
  const seed = buildSeed(plan.day);
  assert.equal(hash([...seed]), plan.seedHash, 'Seed definitions changed after approval; review the plan again.');
  const admin = await auth.getUser(plan.admin.uid);
  assert.deepEqual(adminIdentity(admin), {
    uid: plan.admin.uid, email: plan.admin.email, created: plan.admin.created,
    claims: plan.admin.claims, disabled: plan.admin.disabled,
  });

  for (const member of demoMembers) {
    const { uid, email, name } = member;
    assert.notEqual(uid, admin.uid);
    const credential = credentials.members.find((item) => item.uid === uid && item.email === email);
    assert.ok(credential?.password, `Missing local credentials for ${uid}`);
    const existing = await findUser(auth, uid);
    if (existing) assert.equal(existing.email, email, `Reserved UID collision: ${uid}`);
    try {
      if (!existing) await auth.createUser({ uid, email, password: credential.password, displayName: name });
      else if (existing.disabled) await auth.updateUser(uid, { disabled: false });
    } catch (error) {
      throw new Error(`Could not prepare demo Auth account ${uid} (${error.code ?? 'unknown error'}).`);
    }
    console.log(`${existing ? 'Reused' : 'Created'} demo Auth account ${uid}.`);
  }

  const expected = new Map(plan.expected);
  const refs = [...expected.keys()].map((path) => db.doc(path));
  const [adminLink, adminProfile] = plan.kept;
  await db.runTransaction(async (tx) => {
    const docs = new Map((await tx.getAll(...refs)).map((snapshot) => [snapshot.ref.path, snapshot]));
    assert.equal(docs.get(adminLink)?.data()?.profileId, plan.admin.profileId, 'Retained admin link changed.');
    const profile = docs.get(adminProfile)?.data();
    assert.ok(profile?.role === 'admin' && profile.active === true, 'Retained profile lost administrator access.');
    const applied = plan.stale.every((path) => !docs.get(path).exists) &&
      [...seed].every(([path, data]) => sameData(docs.get(path)?.data(), data)) &&
      Object.entries(adminFields).every(([field, value]) => profile[field] === value);
    if (applied) return; // The earlier commit may have succeeded even if the process stopped.
    for (const [path, snapshot] of docs) {
      assert.deepEqual(version(snapshot), expected.get(path), `Scope changed at ${path}. Preview again before deleting.`);
    }
    for (const path of plan.stale) tx.delete(db.doc(path));
    for (const [path, data] of seed) tx.set(db.doc(path), data);
    tx.update(db.doc(adminProfile), adminFields);
  });
  console.log('Firestore reset and seed committed.');

  for (const prior of plan.removals) {
    assert.notEqual(prior.uid, admin.uid);
    assert.ok(!demoMembers.some(({ uid }) => uid === prior.uid));
    const user = await findUser(auth, prior.uid);
    if (!user) continue;
    assert.deepEqual(accountIdentity(user), prior, `Auth identity changed for ${prior.uid}; review before deleting.`);
    assert.ok(!(await db.doc(`authProfiles/${prior.uid}`).get()).exists, `Auth link reappeared for ${prior.uid}.`);
    await auth.deleteUser(prior.uid);
    console.log(`Removed linked Auth account ${prior.uid}.`);
  }

  const records = await inventory(db);
  const profiles = [...records.values()].filter((snapshot) => snapshot.ref.parent.path === 'users');
  const links = [...records.values()].filter((snapshot) => snapshot.ref.parent.path === 'authProfiles');
  assert.equal(profiles.length, 9);
  assert.equal(links.length, 9);
  const counts = Object.fromEntries(roles.map((role) => [role, profiles.filter((profile) => profile.data().role === role && profile.data().active === true).length]));
  assert.deepEqual(counts, { admin: 1, instructor: 3, student: 5 });
  assert.deepEqual(adminIdentity(await auth.getUser(admin.uid)), adminIdentity(admin));
  assert.equal(records.get(adminLink)?.data().profileId, plan.admin.profileId);
  for (const { uid, email } of demoMembers) {
    const user = await auth.getUser(uid);
    assert.ok(!user.disabled && user.email === email && user.providerData.some((provider) => provider.providerId === 'password'));
  }
  for (const [path, data] of seed) assert.ok(sameData(records.get(path)?.data(), data), `Verification failed: ${path}`);
  for (const path of plan.stale) assert.ok(!records.has(path), `Deleted path reappeared: ${path}`);
  for (const prior of plan.removals) assert.equal(await findUser(auth, prior.uid), undefined);

  const slots = [...records.values()].filter((snapshot) => snapshot.ref.parent.path === 'slots');
  const bookings = [...records.values()].filter((snapshot) => snapshot.ref.parent.path === 'bookings');
  assert.equal(bookings.length, 5);
  const openSlots = demoMembers.filter(({ role }) => role === 'instructor').map(({ name, profileId }) => {
    const count = slots.filter((slot) => {
      const data = slot.data();
      return data.instructorId === profileId && !data.isLocked && data.start.toMillis() > Date.now();
    }).length;
    assert.ok(count >= 2, `${name} needs at least two open future slots.`);
    return { instructor: name, openSlots: count };
  });
  console.log(`Verified ${plan.project} ${plan.database}: ${JSON.stringify(counts)} with nine linked Auth accounts.`);
  console.table(openSlots);
  const sample = bookings.map((snapshot) => {
    const { studentId, instructorId, slotId, status } = snapshot.data();
    return {
      student: records.get(`users/${studentId}`).data().name,
      instructor: records.get(`users/${instructorId}`).data().name,
      status,
      manilaTime: displayManilaTime(records.get(`slots/${slotId}`).data().start.toDate()),
    };
  });
  console.table(sample);
  console.log(`Bookings by status: ${JSON.stringify(Object.fromEntries(['pending', 'confirmed', 'completed', 'canceled'].map((status) => [status, sample.filter((row) => row.status === status).length])))}`);
}

async function main() {
  const { values: options } = parseArgs({ options: {
    apply: { type: 'boolean' }, project: { type: 'string' },
    'retain-admin': { type: 'string' }, scope: { type: 'string' },
  } });
  const authHost = process.env.FIREBASE_AUTH_EMULATOR_HOST;
  const firestoreHost = process.env.FIRESTORE_EMULATOR_HOST;
  const emulator = Boolean(authHost && firestoreHost);
  if (Boolean(authHost) !== Boolean(firestoreHost)) throw new Error('Set both emulator hosts or neither.');
  const project = options.project ?? process.env.FIREBASE_PROJECT_ID ?? liveProject;
  if (emulator ? !/^demo-[a-z0-9-]+$/.test(project) : project !== liveProject) {
    throw new Error('This script requires the HIRAYA live project, or both emulators with a demo-* project ID.');
  }
  if (options.apply && (!options.project || !options['retain-admin'] || !/^[a-f\d]{64}$/.test(options.scope ?? ''))) {
    throw new Error('Apply requires an explicit --project, --retain-admin UID, and --scope from the dry run.');
  }
  const keyPath = resolve(toolsDirectory, process.env.FIREBASE_SERVICE_ACCOUNT_PATH ?? 'serviceAccountKey.json');
  const key = emulator ? undefined : await loadJson(keyPath);
  if (key && key.project_id !== project) throw new Error('Service-account project does not match the Flutter project.');
  const app = initializeApp({ projectId: project, ...(key ? { credential: cert(key) } : {}) });
  const db = getFirestore(app);
  const auth = getAuth(app);
  const credentialsPath = resolve(localDirectory, `${project}-credentials.json`);
  const receipt = resolve(localDirectory, `${project}-${options.scope ?? 'preview'}.json`);
  const command = (plan, scope) => `node .\\tools\\reset_and_seed_hiraya.mjs --apply --project ${plan.project} --retain-admin '${plan.admin.uid.replaceAll("'", "''")}' --scope ${scope}`;
  try {
    let credentials = await loadJson(credentialsPath, true);
    if (credentials) assert.equal(credentials.project, project);
    let plan = options.apply ? await loadJson(receipt, true) : undefined;
    if (!plan) {
      const preview = await inspect(db, auth, project, options['retain-admin'], credentials);
      plan = preview.plan;
      const scope = hash(plan);
      console.log(`Manila run date: ${plan.day}`);
      console.log(`Scope fingerprint: ${scope}`);
      if (preview.blockers.length) throw new Error('Resolve the conflicts above before applying the reset.');
      console.log(`Apply command (only after explicit confirmation):\n${command(plan, scope)}`);
      if (!options.apply) return;
      assert.equal(scope, options.scope, 'Scope changed since the dry run. Review the new preview before applying.');
      await mkdir(localDirectory, { recursive: true });
      await writeLocal(receipt, plan);
    }
    assert.equal(hash(plan), options.scope, 'The saved plan does not match the approved scope.');
    assert.equal(plan.project, project);
    assert.equal(plan.admin.uid, options['retain-admin'], 'Apply must use the UID displayed in the preview.');
    if (!credentials) {
      credentials = { project, members: demoMembers.map(({ uid, email, profileId, role }) => ({
        uid, email, profileId, role, password: randomBytes(32).toString('base64url'),
      })) };
      await writeLocal(credentialsPath, credentials);
    }
    console.log(`Demo credentials file: ${credentialsPath}`);
    try {
      await runSeed(db, auth, plan, credentials);
    } catch (error) {
      console.error(`Apply did not finish. Review the completed steps above. To resume this exact approved scope:\n${command(plan, options.scope)}`);
      throw error;
    }
  } finally {
    await db.terminate();
    await deleteApp(app);
  }
}

main().catch((error) => {
  // Assertion details may contain records or credentials; report the reason only.
  console.error(error.code === 'ERR_ASSERTION' && error.generatedMessage ? 'Verification assertion failed.' : error.message);
  process.exitCode = 1;
});
