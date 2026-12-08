// Trusted reminder worker. Sends in-app consultation reminders with the Admin SDK.
//
//   node tools/reminder_worker.mjs          # keep running, check every REMINDER_POLL_SECONDS
//   node tools/reminder_worker.mjs --once   # one pass, for Cloud Scheduler / cron
//
// Environment
//   FIREBASE_AUTH_EMULATOR_HOST / FIRESTORE_EMULATOR_HOST  use the local emulators
//   FIREBASE_PROJECT_ID              emulator project (default demo-hiraya)
//   ALLOW_PRODUCTION_REMINDERS=true  required to write to the real project
//   FIREBASE_SERVICE_ACCOUNT_PATH    service account (default tools/serviceAccountKey.json)
//   REMINDER_LEAD_MINUTES            how long before the start to remind (default 60)
//   REMINDER_POLL_SECONDS            how often to check (default 60)
//   REMINDER_TIME_ZONE               time zone used in the message (default Asia/Manila)
//
// Without a service account file, Application Default Credentials are used
// (for example on Cloud Run with an attached service account).
import { readFile } from 'node:fs/promises';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { applicationDefault, cert, initializeApp } from 'firebase-admin/app';
import { getFirestore } from 'firebase-admin/firestore';
import { DEFAULT_LEAD_MINUTES, DEFAULT_TIME_ZONE, runReminderPass } from './reminders.mjs';

function positiveNumber(name, fallback) {
  const raw = process.env[name];
  if (raw === undefined || raw === '') return fallback;
  const value = Number(raw);
  if (!Number.isFinite(value) || value <= 0) throw new Error(`${name} must be a positive number.`);
  return value;
}

const once = process.argv.includes('--once');
const leadMinutes = positiveNumber('REMINDER_LEAD_MINUTES', DEFAULT_LEAD_MINUTES);
const pollSeconds = positiveNumber('REMINDER_POLL_SECONDS', 60);
const timeZone = process.env.REMINDER_TIME_ZONE || DEFAULT_TIME_ZONE;
new Intl.DateTimeFormat('en-US', { timeZone }); // Fails fast on an unknown zone.

const usingEmulator = Boolean(process.env.FIRESTORE_EMULATOR_HOST);
const appOptions = {};
if (usingEmulator) {
  appOptions.projectId = process.env.FIREBASE_PROJECT_ID ?? 'demo-hiraya';
} else {
  if (process.env.ALLOW_PRODUCTION_REMINDERS !== 'true') {
    throw new Error('Set ALLOW_PRODUCTION_REMINDERS=true to send reminders in the configured Firebase project.');
  }
  const toolsDirectory = dirname(fileURLToPath(import.meta.url));
  const serviceAccountPath = resolve(
    toolsDirectory,
    process.env.FIREBASE_SERVICE_ACCOUNT_PATH ?? './serviceAccountKey.json',
  );
  let serviceAccount;
  try {
    serviceAccount = JSON.parse(await readFile(serviceAccountPath, 'utf8'));
  } catch (error) {
    if (error?.code !== 'ENOENT') throw error;
  }
  if (serviceAccount) {
    appOptions.credential = cert(serviceAccount);
    appOptions.projectId = process.env.FIREBASE_PROJECT_ID ?? serviceAccount.project_id;
    if (appOptions.projectId !== serviceAccount.project_id) {
      throw new Error('The Firebase project must match the service account project.');
    }
  } else {
    appOptions.credential = applicationDefault();
    appOptions.projectId = process.env.FIREBASE_PROJECT_ID ?? process.env.GOOGLE_CLOUD_PROJECT;
    if (!appOptions.projectId) throw new Error('Set FIREBASE_PROJECT_ID when using default credentials.');
  }
}

initializeApp(appOptions);
const db = getFirestore();

async function pass() {
  const summary = await runReminderPass(db, { now: new Date(), leadMinutes, timeZone });
  if (summary.due > 0 || once) {
    console.log(`[${new Date().toISOString()}] reminders: ${JSON.stringify(summary)}`);
  }
  return summary;
}

console.log(
  `Hiraya reminder worker (${usingEmulator ? `emulator ${appOptions.projectId}` : appOptions.projectId}): `
  + `lead ${leadMinutes} min, ${once ? 'single pass' : `every ${pollSeconds} s`}, channel in-app.`,
);

if (once) {
  const summary = await pass();
  if (summary.failed > 0) process.exitCode = 1;
} else {
  let running = false;
  const tick = async () => {
    if (running) return; // Never overlap passes.
    running = true;
    try {
      await pass();
    } catch (error) {
      console.error('Reminder pass failed; will retry next interval.', error);
    } finally {
      running = false;
    }
  };
  await tick();
  setInterval(tick, pollSeconds * 1000);
}
