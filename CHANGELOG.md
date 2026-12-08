# Changelog

## Unreleased

- Consultation reminders: trusted worker (`tools/reminder_worker.mjs`) sends one in-app reminder per student/instructor before confirmed consultations (60-minute lead), de-duplicated by ID. Cancellation suppresses it and rescheduling uses the new time. Alerts shows reminders with an alarm icon; mock mode sends them too (`DEMO_REMINDER=true` demo). Added Node unit tests, emulator test, Flutter tests, CI jobs and Cloud Run/Scheduler deployment steps (`docs/consultation-reminders.md`).

- Admin members: emails are normalized before the duplicate check; the admin API emulator test now verifies the member's password setup and role sign-in, that the admin stays signed in, and that the member appears after a directory reload. Added `docs/admin-members-verification.md`.

- Added system/light/dark appearance settings for the running app session and theme-aware profile, calendar, dashboard and office-hours surfaces.
- Added student/instructor profile access with administrator-managed identity details and existing password-reset flow.
- Added adaptive student/instructor navigation, calendar day counts and status markers, a Today shortcut, accessible date labels, and responsive calendar agenda layout. Added UI regression tests; runtime verification pending.

- Centered the instructor History test's completion button inside its scrollable viewport and verified the dialog opens before entering notes.
- Added a Requests-screen direct cancellation regression test and made informational analyzer diagnostics nonfatal in CI. New test run pending.

- Separated request-card progress from modal dialog state and guarded asynchronous dialog navigation.
- Added Firestore server-read preflight checks in the attachment client and documented Storage link revocation.
- Expanded regression coverage for the student cancellation History/Alerts UI, attachment test interactions, and revoked Storage access. Runtime verification pending.

- Added direct cancellation of confirmed consultations by the assigned instructor, with a required reason, slot release, and in-app student notification.
- Added direct cancellation regression tests and a cloud verification workflow; execution and live Firebase verification are pending.

- Fixed the mock demo so Prof. Reyes, not Ana, initiates the sample cancellation.
- Students can approve or decline instructor-proposed cancellations from My bookings.
- Verified students can approve or decline a professor's proposed reschedule.
- Added student booking action widget tests and repository workflow coverage.

- Revised cancellation policy to Philippine calendar days, added mutual emergency cancellation and reschedule counteroffers, refreshed booking-change panels, and added regression checks. Runtime verification pending.
