import { randomBytes } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { cert, initializeApp } from 'firebase-admin/app';
import { getAuth } from 'firebase-admin/auth';
import { getFirestore } from 'firebase-admin/firestore';

const PROJECT_ID = 'hiraya-student-consultation';
const SERVICE_ACCOUNT_URL = new URL('./serviceAccountKey.json', import.meta.url);

function parseArgs(args) {
  const options = {};
  for (let index = 0; index < args.length; index += 1) {
    const flag = args[index];
    if (!['--name', '--email', '--role', '--department'].includes(flag)) {
      throw new Error(`Unknown argument: ${flag}`);
    }
    if (options[flag] !== undefined || args[index + 1] === undefined || args[index + 1].startsWith('--')) {
      throw new Error(`Expected one value for ${flag}.`);
    }
    options[flag] = args[index + 1].trim();
    index += 1;
  }

  for (const flag of ['--name', '--email', '--role']) {
    if (!options[flag]) throw new Error(`Missing required argument: ${flag}.`);
  }
  if (!['student', 'instructor'].includes(options['--role'])) {
    throw new Error('--role must be student or instructor.');
  }

  return {
    name: options['--name'],
    email: options['--email'],
    role: options['--role'],
    department: options['--department'] ?? '',
  };
}

async function loadServiceAccount() {
  let contents;
  try {
    contents = await readFile(SERVICE_ACCOUNT_URL, 'utf8');
  } catch {
    throw new Error('Could not read tools/serviceAccountKey.json. Add the Firebase service account key locally and try again.');
  }

  let serviceAccount;
  try {
    serviceAccount = JSON.parse(contents);
  } catch {
    throw new Error('tools/serviceAccountKey.json is not valid JSON.');
  }
  if (serviceAccount.project_id !== PROJECT_ID) {
    throw new Error(`The service account must belong to Firebase project ${PROJECT_ID}.`);
  }
  return serviceAccount;
}

async function main() {
  const { name, email, role, department } = parseArgs(process.argv.slice(2));
  const serviceAccount = await loadServiceAccount();
  initializeApp({
    credential: cert(serviceAccount),
    projectId: PROJECT_ID,
  });

  const auth = getAuth();
  let existingUser;
  try {
    existingUser = await auth.getUserByEmail(email);
  } catch (error) {
    if (error?.code !== 'auth/user-not-found') throw error;
  }
  if (existingUser) throw new Error(`An Auth account already exists for ${email}.`);

  let user;
  try {
    user = await auth.createUser({
      email,
      password: randomBytes(48).toString('base64url'),
      displayName: name,
    });
  } catch (error) {
    if (error?.code === 'auth/email-already-exists') {
      throw new Error(`An Auth account already exists for ${email}.`);
    }
    throw error;
  }

  try {
    const passwordResetLink = await auth.generatePasswordResetLink(email);
    const profileId = `${role}-${randomBytes(8).toString('hex')}`;
    const firestore = getFirestore();
    const batch = firestore.batch();
    batch.create(firestore.doc(`users/${profileId}`), {
      name,
      role,
      department,
      active: true,
    });
    batch.create(firestore.doc(`authProfiles/${user.uid}`), { profileId });
    await batch.commit();

    console.log(`Member provisioned successfully.
Email: ${email}
Profile ID: ${profileId}
Password-reset link: ${passwordResetLink}

Instructions for the member:
1. Open the password-reset link and set a new password.
2. Open the Hiraya app.
3. Sign in with this email and the new password.`);
  } catch (error) {
    try {
      await auth.deleteUser(user.uid);
    } catch (cleanupError) {
      throw new Error(
        `Provisioning failed (${error.message}), and the newly created Auth account ${user.uid} could not be removed (${cleanupError.message}).`,
      );
    }
    throw error;
  }
}

main().catch((error) => {
  console.error(`Error: ${error instanceof Error ? error.message : String(error)}`);
  process.exitCode = 1;
});
