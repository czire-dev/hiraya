# Consultation reminders

Branch: `feature/consultation-reminders` (stacked on `feature/admin-members`; submit admin first).

## Behaviour

| Requirement | How it is met |
|---|---|
| One upcoming reminder per intended recipient | The student and the assigned instructor each get one reminder. Notification ID `reminder_{bookingId}_{slotId}_{userId}` is created in a transaction only if it does not exist, so repeated, overlapping or retried passes never duplicate. |
| Agreed channel or documented in-app fallback | The external notification contract (push/email from Rendel) has not been supplied. Reminders use the **in-app fallback**: a `notifications` document with `type: "reminder"`, `channel: "inApp"`. The existing Alerts tab lists it with an alarm icon. When the agreed channel arrives, add a sender next to `deliverInAppReminder` in `tools/reminders.mjs` and keep the same ID for de-duplication. |
| Cancellation suppresses a reminder | Only `confirmed` meetings (or a pending change/cancellation of a confirmed meeting) qualify. The booking is re-read inside the delivery transaction, so a cancellation that lands after planning still suppresses it. Pending, rejected, canceled and completed bookings are never reminded. |
| Rescheduling uses the new time | The ID includes the booking's current `slotId`, and delivery re-reads that slot's `start`. After an approved reschedule the old time is not reminded and the new time is. A pending reschedule keeps the current confirmed time until approved. |

Timing: a reminder is due when the meeting has not started and starts within
`REMINDER_LEAD_MINUTES` (default 60). A booking confirmed inside that window is
reminded on the next pass. A meeting that has already started is skipped.
Message text uses Philippine time, e.g.
`Reminder: your consultation with Prof. Reyes (Capstone check-in) starts Tue, Dec 8 at 2:30 PM.`

## Files

- `tools/reminders.mjs`: rules and in-app delivery (no package imports).
- `tools/reminder_worker.mjs`: trusted Admin-SDK worker (`--once` or long-running).
- `tools/seed_reminder_demo.mjs`: emulator-only near-future booking for the demo.
- `tools/test_reminders.mjs`: unit tests (plain `node --test`).
- `tools/test_reminder_worker_emulator.mjs`: worker plus Firestore rules against the emulators.
- `lib/models/consultation_reminder.dart`: the same rules in Dart, for mock mode.
- `lib/models/app_notification.dart`: `NotificationKind.reminder`, `bookingId` (inspected and extended).
- `lib/features/notifications/notifications_screen.dart`: reminder icon and "Upcoming consultation" label (inspected and extended).
- `lib/data/firebase_booking_repository.dart`: maps `type`/`bookingId`.
- `lib/data/in_memory_booking_repository.dart`: `sendDueReminders()` and `seedReminderDemo()`.
- `lib/main.dart`: mock mode checks every 15 s; `DEMO_REMINDER=true` seeds the demo.
- `test/consultation_reminder_test.dart`: Flutter unit and widget tests.

Firestore rules are **unchanged**. The worker uses the Admin SDK. The existing
client rules already let the recipient read and mark their own notification as read,
and they reject a client-created `type: "reminder"` document (the emulator test checks this).

## Tests

```sh
node --test tools/test_reminders.mjs          # no install needed
flutter test test/consultation_reminder_test.dart
npm --prefix tools ci
firebase emulators:exec --project demo-hiraya --only auth,firestore "node tools/test_reminder_worker_emulator.mjs"
```

## Demo a near-future reminder

**Mock (fastest, no Firebase):**

```sh
flutter run -d chrome --dart-define=USE_MOCK=true --dart-define=DEMO_REMINDER=true
```

This seeds a confirmed consultation for Ana with Prof. Santos that starts 61 minutes after launch.
Sign in as `ana@demo.test` / `demo123` and open Alerts. The reminder appears about one minute
after launch. Sign in as `santos@demo.test` to see the instructor's copy.

**Firebase emulators (end to end through the worker):**

```powershell
firebase emulators:start --project demo-hiraya --only auth,firestore,storage
# second terminal
npm --prefix tools ci
node tools/seed_local_accounts.mjs
$env:FIRESTORE_EMULATOR_HOST = "127.0.0.1:8080"
$env:FIREBASE_AUTH_EMULATOR_HOST = "127.0.0.1:9099"
node tools/seed_reminder_demo.mjs --minutes 61
node tools/reminder_worker.mjs
# third terminal
flutter run -d chrome --dart-define=USE_FIREBASE_EMULATOR=true
```

Sign in as `student@hiraya.test` (password in `seed_local_accounts.mjs`) and open Alerts.
The worker logs `"sent":2` about one minute later. To show suppression, seed a second booking, set its
`status` to `canceled` in the emulator, and observe that no reminder is sent for it.

## Backend deployment

The worker needs to run somewhere that is always on. Pick one option.

### Option A (recommended): Cloud Run job + Cloud Scheduler

The project is already on Blaze for Storage. Region `asia-southeast1` (Singapore) is close to Manila.

```sh
PROJECT=hiraya-student-consultation
REGION=asia-southeast1
SA=hiraya-reminders@$PROJECT.iam.gserviceaccount.com

gcloud config set project $PROJECT
gcloud services enable run.googleapis.com cloudscheduler.googleapis.com cloudbuild.googleapis.com artifactregistry.googleapis.com

# Least-privilege identity: Firestore read/write only.
gcloud iam service-accounts create hiraya-reminders --display-name "Hiraya reminder worker"
gcloud projects add-iam-policy-binding $PROJECT --member "serviceAccount:$SA" --role roles/datastore.user

# Build from tools/ (tools/.gcloudignore keeps serviceAccountKey.json and node_modules out).
gcloud run jobs deploy hiraya-reminders \
  --source tools --region $REGION --service-account $SA \
  --command node --args reminder_worker.mjs,--once \
  --set-env-vars ALLOW_PRODUCTION_REMINDERS=true,FIREBASE_PROJECT_ID=$PROJECT,REMINDER_LEAD_MINUTES=60 \
  --max-retries 1 --task-timeout 120s

gcloud run jobs execute hiraya-reminders --region $REGION --wait   # smoke test

# Run every 5 minutes (reminders arrive 55-60 minutes before the start).
gcloud run jobs add-iam-policy-binding hiraya-reminders --region $REGION \
  --member "serviceAccount:$SA" --role roles/run.invoker
gcloud scheduler jobs create http hiraya-reminders-every-5-min \
  --location $REGION --schedule "*/5 * * * *" --time-zone "Asia/Manila" \
  --http-method POST \
  --uri "https://run.googleapis.com/v2/projects/$PROJECT/locations/$REGION/jobs/hiraya-reminders:run" \
  --oauth-service-account-email $SA
```

Without a key file, the worker uses the job's service account (Application Default Credentials).
Check runs with `gcloud run jobs executions list --job hiraya-reminders --region $REGION`.
To roll back, run `gcloud scheduler jobs pause hiraya-reminders-every-5-min --location $REGION`.

### Option B: always-on machine (same model as the admin API)

```powershell
npm --prefix tools ci
$env:ALLOW_PRODUCTION_REMINDERS = "true"
node .\tools\reminder_worker.mjs          # checks every 60 s
```

It uses `tools/serviceAccountKey.json` (git-ignored). Keep it running with pm2, systemd or
Windows Task Scheduler. Reminders are sent only while this machine is on. Never run Options A and B
together against the same project. Doing so is safe (IDs de-duplicate), but it wastes reads.

### After deploying

1. Book and confirm a test consultation about 65 minutes ahead in the real project, using test accounts.
2. Confirm that each participant gets exactly one Alerts reminder about 55-60 minutes before the start.
3. Cancel another test consultation inside the window and confirm that no reminder appears.

No Firestore rules or indexes need deploying for this PR. The worker's query is single-field (`status in [...]`).

## Manual acceptance

| ID | Action | Expected | Actual |
|---|---|---|---|
| R01 | Confirmed booking enters the 60-min window | Student and instructor each get one reminder | Not run |
| R02 | Leave the worker running past several passes | Still exactly one reminder each | Not run |
| R03 | Pending (unconfirmed) booking in the window | No reminder | Not run |
| R04 | Cancel before the window (or inside it, before the next pass) | No reminder | Not run |
| R05 | Approve a reschedule to a later time | No reminder at the old time; one each before the new time | Not run |
| R06 | Open Alerts → Mark all as read | Reminder marked read | Not run |
