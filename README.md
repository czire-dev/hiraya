# Student Consultation Appointment System

A Flutter mobile app where students book consultations with instructors, track their
queue position, and get notified. Built for STI Caloocan.

**Current iteration:** Iteration 1 (about 30% of the full app) - the **Appointment & Queue subsystem**.
**Data:** Firebase by default; use the in-memory mock for local demos (resets when the app restarts).
**Targets:** Android emulator (main), Flutter web in a phone-sized window (backup).

**Team lead:** Emanuel Czire C. Haber  |  **Group:** Hiraya
**Developer:** Adhrian Joaquin A. Penaflor 

---

## 1. Quick start

You need Flutter installed and an Android emulator (or Chrome).

```bash
git clone <repo-url>
cd consult_app
flutter pub get
flutter run              # Firebase-backed app
# or: flutter run -d chrome  # Firebase-backed web app
```

For an offline instructor-workflow demo with seeded requests, run:

```bash
flutter run -d emulator-5554 --dart-define=USE_MOCK=true
# or: flutter run -d chrome --dart-define=USE_MOCK=true
```

Choose any instructor to see their own office hours and request dashboard.
Prof. Reyes has proposed canceling Ana's consultation; sign in as Ana to approve
or decline the request. Prof. Santos and Prof. Dela Cruz have their own pending
and confirmed sessions. Student accounts show
their individual booking summaries, next consultation, and faculty search.
Mock bookings and slot changes reset when the app restarts.

Instructor office hours use a default Monday-Friday, 9:00 AM-12:00 PM weekly
schedule, with weekends off and 30-minute slots. Instructors can edit each
weekday or mark it unavailable; changes publish slots for the next four weeks.
Already-booked appointments are retained when a day or time range changes.
Both roles have a Calendar tab showing their own upcoming booked meetings.
Firebase weekly settings are stored under the instructor's
`users/{instructorId}.availabilitySchedules` field.

Students and instructors can propose a cancellation or a reschedule with a
reason. A reschedule proposal reserves an available instructor slot while the
other participant reviews it. The booking changes only after the other person
approves; declining releases the proposed slot and keeps the original booking.
Rescheduling requires more than three hours before both the original and proposed
appointments. Either participant can counter with another available time; the
original reservation remains held while the old proposal is released and the
replacement held. The recipient must accept the exact new proposal.
Regular cancellation is permitted only two or more Philippine calendar days in
advance. Today/tomorrow appointments require a declared emergency and approval
from the other participant before cancellation; started appointments cannot be
canceled. Instructor direct cancellation remains available outside that window.
Both participants receive in-app notifications for proposals and decisions.

### Authentication and team handoff

Firebase mode opens email/password sign-in. Enable **Authentication → Sign-in
method → Email/Password** in the designated development project. In
**Authentication → Settings → User actions**, disable end-user account creation
if the project is restricted to administrator-provisioned accounts. Enable
email enumeration protection. Deploy `firestore.rules` to the designated project
only after review. [Firebase password auth](https://firebase.google.com/docs/auth/flutter/password-auth) ·
[Firebase user self-service settings](https://firebase.google.com/docs/auth/users)

In **Authentication → Users**, add the development account. In Firestore, create
or reuse its `users/{profileId}` document with `name`, `department`, `active: true`,
and `role` set to `student`, `instructor`, or `admin`. Create
`authProfiles/{FirebaseUID}` with `profileId` pointing to that document. For
example, `authProfiles/uid-fictional-001` contains `{ "profileId": "student-fictional-001" }`.
Existing `bookings.studentId`, `bookings.instructorId`, `slots.instructorId`, and
`notifications.userId` retain their profile IDs. Keep `users` as the signed-in
display directory and put private records in collections with separate rules.
Create links and assign roles through the Console or a trusted server.

`AdminHome` provides a member directory, member provisioning, and consultation
monitoring. Member and separate admin creation requests go to
`tools/admin_api.mjs`, which verifies the caller's Firebase ID token against an
active `users.role == "admin"` profile before using the Admin SDK. The service
account is used only by this Node process; never place it in the Flutter app.
The API runs locally by default and is available only while that machine is
running it. Admin monitoring reads booking summaries, not `sessionNotes`.
Deploy the updated `firestore.rules` after review to allow booking reads for
admins while continuing to restrict them for non-participants.

For local verification, start the emulators and run the app in a second terminal.
The emulator launches below use only the `demo-hiraya` project.

```bash
firebase emulators:start --project demo-hiraya --only auth,firestore,storage
flutter run -d emulator-5554 --dart-define=USE_FIREBASE_EMULATOR=true
flutter run -d chrome --dart-define=USE_FIREBASE_EMULATOR=true
node test/firebase_auth_emulator_test.mjs
node test/firebase_auth_emulator_test.mjs --storage
```

The admin API's emulator integration check provisions only disposable emulator
accounts and verifies admin booking visibility, non-admin denial, duplicate
rejection (case-insensitive), member linking, the member setting a password and
signing in with the provisioned role, the admin staying signed in, and the
separate admin-creation endpoint. See `docs/admin-members-verification.md`:

```bash
npm --prefix tools ci
firebase emulators:exec --project demo-hiraya --only auth,firestore "node tools/test_admin_api_emulator.mjs"
```

For adding members while using the local emulators, keep the Auth and Firestore
emulators running, then start the admin API in another terminal:

```powershell
$env:FIREBASE_AUTH_EMULATOR_HOST = "127.0.0.1:9099"
$env:FIRESTORE_EMULATOR_HOST = "127.0.0.1:8080"
$env:FIREBASE_PROJECT_ID = "demo-hiraya"
node .\tools\admin_api.mjs
```

For Flutter web, also set `CORS_ORIGIN` to the exact origin printed by
`flutter run` before starting the API. For example, use
`$env:CORS_ORIGIN = "http://localhost:5000"` when running Chrome with
`--web-port=5000`. The local account seed script creates emulator fixtures but
does not start this API.

For app-driven provisioning against the real Firebase project, start the local
API in a separate terminal after placing the ignored service-account file at
`tools/serviceAccountKey.json`:

```powershell
npm --prefix tools ci
$env:ALLOW_PRODUCTION_PROVISIONING = "true"
$env:MAILGUN_API_KEY = "<rotated Mailgun API key>"
$env:MAILGUN_DOMAIN = "your-verified-mailgun-domain"
$env:MAILGUN_FROM = "Hiraya <postmaster@your-verified-mailgun-domain>"
# For EU Mailgun accounts only, uncomment and use the EU API host:
# $env:MAILGUN_BASE_URL = "https://api.eu.mailgun.net"
node .\tools\admin_api.mjs
```

Provisioned accounts receive a Mailgun email containing their Firebase
password-setup link. If Mailgun is not configured or delivery fails, the admin
gets a manual link fallback. Mailgun credentials belong only in the trusted API
server environment, never in the Flutter app or repository. Mailgun sandbox
domains can send only to recipient addresses authorized in Mailgun.

The app's default API address is loopback on desktop and `10.0.2.2:8787` on the
Android emulator. Flutter web requires setting `CORS_ORIGIN` on the API to the
exact web-app origin. The production provisioning opt-in is required because
this local API writes to the real project; use a test account when verifying
the feature. Cleartext traffic is allowed only in Android debug builds for
local development; a remotely hosted API must use HTTPS.

The Node check creates disposable fixtures and uses separate emulator Auth
sessions. To enter accounts manually through the local Emulator UI, enable
`emulators.ui.enabled` in your local copy of `firebase.json` and provision the
same Auth user and Firestore documents there.

- **Consultation records** use `context.watch<AppState>().me.id` and `.role`
  inside a protected dashboard. `me.id` is the existing booking ownership ID.
- **Administration** starts at `AdminHome` through `RootGate`. `users.role` is
  the trusted role. Administrative writes require a trusted backend.
- **Reminders** (`feature/consultation-reminders`): a trusted worker
  (`tools/reminder_worker.mjs`) sends one in-app reminder per participant
  60 minutes before a confirmed consultation. Cancellation suppresses it and
  rescheduling uses the new time. Mock mode sends them in-app too; add
  `--dart-define=DEMO_REMINDER=true` to demo one about a minute after launch.
  Design, tests and **backend deployment steps**: `docs/consultation-reminders.md`.
  Reminders use the profile ID for `notifications.userId`. `me.authUid` is
  the linked Firebase UID in Firebase mode. AppState clears the current user on
  sign-out and the Firebase repository cancels listeners and clears scoped data.

Branch from the lead’s commit containing the auth screens, Firebase repository,
rules, and tests together.

### Booking attachments

Students can attach one PDF, PNG, or JPEG up to 10 MB. The booking keeps its
existing owner IDs and adds an optional `attachmentPath`. The assigned instructor
opens it from Requests on Android or downloads it from Requests on web. Older
bookings with a display filename still load without an attachment action.

For Firebase mode, provision Cloud Storage on the [Blaze plan](https://firebase.google.com/docs/storage/flutter/start)
for the configured development bucket
and deploy both `firestore.rules` and `storage.rules` together after review. Enable
the Storage rules service permission to read the default Firestore database when
Firebase prompts for it. Configure the bucket CORS policy for the web app's
origins and authenticated media GETs if required by your deployment. The rules
use the instructor's `authProfiles` link and booking to authorize downloads.
The app also rechecks the active instructor profile and saved booking on the
server before requesting media. This app-side check is defense in depth, not a
replacement for Storage rules. Storage can check only two Firestore documents
per request; administrators must remove the auth link when revoking access,
not merely set `users.active` to false. The app stores no public download URL. Set up cleanup
for staged objects that are not referenced by a booking.

### Session notes and instructor History

An instructor can enter optional private notes when completing a confirmed
consultation and reopen the topic, notes, and attachment from **History**.
Notes live in `sessionNotes/{bookingId}` and only the assigned instructor
can read them. Student History still reads the original booking. Student
visibility of session notes is not permitted (instructor-only policy confirmed
by the project lead). Older completed
records can open without notes or attachments. Deploy the completion UI and
Firestore rules together because completion now includes a private note write.

---

## 2. Project structure

```
lib/
  main.dart                  App entry, routes to login / student / instructor
  core/                      Theme, shared widgets, date formatting
  models/                    User, Slot, Booking, Notification
  data/
    booking_repository.dart  THE CONTRACT (interface everyone codes against)
    in_memory_booking_repository.dart  In-memory data + business rules
  state/
    app_state.dart           App-wide state (logged-in user + actions)
  features/
    admin/                   Member management and consultation monitoring
    auth/                    Login
    student/                 Find slots, book, my bookings, queue
    instructor/              Office hours, review requests
    notifications/           Notification list
test/                        Unit and widget tests
```

### How data flows

```
Screen  ->  AppState (action)  ->  BookingRepository  ->  data
Screen  <-  notifyListeners()  <-  (state changed)
```

- **Read** data with `context.watch<AppState>()`, then `state.repo.something()`.
- **Change** data only through `AppState` methods. Never edit models directly from a screen.

### Booking status flow

```
pending --approve--> confirmed --complete--> completed
pending --reject---> rejected
pending/confirmed --either party proposes a change--> changeRequested
changeRequested --other party approves--> confirmed or canceled
changeRequested --other party declines--> previous status
```

Queue position is calculated, not stored: earlier active bookings for the same
instructor on the same day, plus 1.

---

## 3. Who owns what

Only edit the files in **your** row.

| # | Role | Name | Files |
|---|------|------|-------|
| 1 | Lead / foundation | Czire Haber | `main.dart`, `core/*`, `models/*`, `data/*`, `state/*`, `student_home.dart`, `instructor_home.dart` |
| 2 | Auth & roles | [Name] | `features/auth/login_screen.dart` |
| 3 | Student booking | [Name] | `student/search_slots_screen.dart`, `student/instructor_slots_screen.dart`, `student/book_consultation_screen.dart` |
| 4 | Student bookings | [Name] | `student/my_bookings_screen.dart` |
| 5 | Instructor | [Name] | `instructor/review_requests_screen.dart`, `instructor/office_hours_screen.dart` |
| 6 | Notifications & QA | [Name] | `notifications/notifications_screen.dart`, `test/*`, demo script |

Notes:
- Person 4 reuses `InstructorSlotsScreen(rescheduleBookingId: ...)` from Person 3 for rescheduling. Do not rename it.
- Need a new field, method, status or package? **Ask the lead.** Do not edit `models/*`, `data/*`, `pubspec.yaml` or `main.dart` yourself.

---

## 4. Git workflow

**Never work or push directly on `main`.**

```bash
# 1. Start from the latest main
git checkout main
git pull origin main

# 2. Create your branch
git checkout -b feature/<yourname>-<thing>     # e.g. feature/ana-booking-form

# 3. Work, commit small and often
git add .
git commit -m "Add booking form validation"

# 4. Before opening a PR
git pull --rebase origin main
flutter analyze                                # must have no errors

# 5. Push and open a Pull Request into main
git push -u origin feature/<yourname>-<thing>
```

### 15.2 Commit your changes

Make small, focused commits with meaningful messages.

```bash
git add <files>
git commit -m "feat: add student appointment booking"
```

Do not wait until the entire feature is finished before committing. Commit whenever you complete a logical piece of work.

### 15.3 Commit message convention

All team members must follow **Conventional Commits**.

**Format:**

```text
<type>: <short description>
```

Use the following commit types:

| Type | When to use it | Example |
|---|---|---|
| `feat` | Adds a new feature or capability | `feat: add student login screen` |
| `fix` | Fixes incorrect or broken behavior | `fix: prevent duplicate slot bookings` |
| `refactor` | Restructures code without intentionally changing behavior | `refactor: simplify booking repository logic` |
| `test` | Adds or updates automated tests | `test: add booking validation tests` |
| `docs` | Adds or updates documentation | `docs: update project README` |
| `chore` | Performs general maintenance | `chore: remove unused dependencies` |
| `style` | Changes formatting without changing program behavior | `style: format booking screen widgets` |
| `perf` | Improves performance | `perf: optimize appointment filtering` |
| `build` | Changes build configuration or dependency setup | `build: update Flutter package dependencies` |
| `ci` | Changes continuous integration workflows | `ci: add automated Flutter analysis` |

### Pull request checklist
Copy this into your PR description:

```bash
## What I built

Describe the feature or fix.

## How to test it

List the steps needed to verify the changes.

## Checklist

- [ ] flutter analyze passes
- [ ] flutter test passes
- [ ] The app runs and the feature works
- [ ] I edited only files I own or changes approved by the lead
- [ ] I rebased against the latest main
- [ ] No secrets or unnecessary files were committed
```

The team lead reviews the code, verifies the changes, and merges approved pull requests using the agreed merge strategy.


The lead reviews and merges (Squash and merge). Keep PRs small: one screen or feature each.

### Merge conflicts
The author of the PR resolves it:

```bash
git pull --rebase origin main
# open each conflicted file, keep the right code, delete the <<<<<<< ======= >>>>>>> markers
git add <file>
git rebase --continue
flutter analyze && flutter run
git push --force-with-lease
```
Stuck? `git rebase --abort` undoes the attempt, then ask the lead.

---

## 5. Team collaboration rules

1. Work on assigned branches, not directly on `main`.
2. Follow the commit message convention.
3. Respect file ownership and obtain approval for shared-code changes.
4. Keep pull requests focused and easy to review.
5. Run `flutter analyze` and `flutter test` before submitting changes.
6. Communicate when a pull request is opened or work becomes blocked.
7. Coordinate changes to models, repository interfaces, application state, routing, and dependencies with the team lead.
8. Merge only reviewed and verified pull requests.
9. After the agreed feature freeze, prioritize bug fixes and stability.
10. Do not commit passwords, API keys, access tokens, or production credentials.
