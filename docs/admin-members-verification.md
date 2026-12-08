# Admin members and consultation monitoring: verification

Branch: `feature/admin-members`. Submit this PR before `feature/consultation-reminders`.

## What the feature does

- **Route.** `RootGate` (King's admin route) opens `AdminHome` for profiles with
  `users.role == "admin"`. Students and instructors never reach it.
- **Members tab.** Lists every `users` profile with its name, role, department
  and active state. It streams from Firestore, so a new member appears without a
  manual refresh and is still there after an app reload.
- **Add member.** The admin enters a name, an email address and a role
  (student or instructor). The app sends the admin's Firebase ID token to
  `tools/admin_api.mjs`. That trusted backend:
  1. verifies the token (with revocation check) and requires an **active admin**
     profile reached through `authProfiles/{uid}`;
  2. normalizes the email to lowercase and rejects duplicates with `409`
     (Auth also rejects concurrent duplicates atomically);
  3. creates the Auth user with a random password, then creates
     `users/{profileId}` and `authProfiles/{uid}` in one batch. If the batch
     fails, the Auth user is deleted again;
  4. generates a Firebase password-reset link and sends it to the member through
     Mailgun. If Mailgun is unavailable or not configured, the admin receives
     the link to share manually.
  Because the Auth user is created by the Admin SDK on the server, the admin's
  own client session is never replaced. The admin stays signed in.
- **Add admin (restricted).** A separate button with a confirmation step posts
  to `/api/admins`. `/api/members` refuses the `admin` role.
- **Consultations tab.** Shows student, instructor, schedule and status for
  every booking. It reads booking summaries only. `sessionNotes` stay
  instructor-only (AJ's notes work is separate). Firestore rules allow booking
  list/read for admins and participants only.

## Automated checks

```sh
npm --prefix tools ci
firebase emulators:exec --project demo-hiraya --only auth,firestore "node tools/test_admin_api_emulator.mjs"
```

The script covers:

- admin can read and list consultations, including a completed booking;
- a non-participant student cannot read or list bookings, and an admin cannot read session notes;
- member creation links Auth and profile; the new profile is active with the chosen role;
- duplicate email (also with different letter case) returns `409`;
- **the member sets a password from the reset link, signs in, and resolves to the provisioned role**;
- **member and admin provisioning send the Firebase setup link through Mailgun**;
- **the admin's session stays valid after provisioning, and a directory reload lists the new member**;
- non-admins get `403`; the admin endpoint is separate and the member endpoint refuses `admin`.

## Manual acceptance (emulator or approved test project)

| ID | Action | Expected | Actual |
|---|---|---|---|
| M01 | Sign in as admin | Administration screen with Members and Consultations tabs | Not run |
| M02 | Add member: name, email, Student | Setup email sent to the member; admin stays on Administration. If delivery fails, the admin sees a manual reset-link fallback. | Not run |
| M03 | Reload the app (restart / browser refresh) | Admin still signed in; new member listed | Not run |
| M04 | Open the reset link, set a password, sign in as the member | Student home opens (correct role) | Not run |
| M05 | Add the same email again (try different capitalization) | "An Auth account already exists for this email." | Not run |
| M06 | Add admin (restricted) → confirm | Admin profile created only through this action | Not run |
| M07 | Complete a booking as instructor, then open Consultations as admin | Booking shows student, instructor, schedule and **Completed** | Not run |
| M08 | Sign in as a student and try to list `bookings` (rules emulator) | Permission denied | Not run |
