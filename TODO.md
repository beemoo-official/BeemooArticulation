# BEEMOO — running TODO list

Things that must not get lost. Claude adds to this whenever something new comes up and ticks items
off when they're done. Plan details: "Beemoo sign-up flow: implementation plan" doc
(https://claude.ai/artifact/KCjndNmDgq6ihbznKBN3vQ).

Owner: **Anthony** = needs your decision, account or action · **Claude** = build work · **Lawyer** = legal sign-off.

---

## Decisions needed (Anthony)
- Decided (Dec 15): games and the home screen are sideways; everything for parents (setup, sign-up/sign-in, paywall, grown-ups area, settings) is upright on iPhone, like ABCmouse's Parent Center. iPad rotates freely.

- [ ] What stays free ("Basic Access") — sets the locked-content pop-up and the Basic box wording on the offer screen.
- [x] Sign-in emails (Dec 22): SendGrid account; beemoo.com verified in SendGrid (DNS in Cloudflare); sender `Beemoo <support@beemoo.com>` (replies go to the Google Workspace mailbox). API key (Mail Send only) goes in the GitHub secret `SENDGRID_API_KEY`; the deploy stores it in AWS Secrets Manager as `beemoo/sendgrid-api-key`. The server won't start on AWS without working email.
- [ ] CloudFront for media: ask AWS Support to verify the account, then deploy with `UseCdn=true` and point the app at the new media address.
- [ ] Check Apple's notifications arrive (addresses are set, see Done): make a Sandbox purchase on the phone and look for `purchase-apple-notifications` in the server log (CloudWatch `/beemoo/server`). Apple's "send a test notification" needs an App Store Server API key (App Store Connect → Users and Access → Integrations → In-App Purchase); optional.
- [ ] Write a Terms & Conditions page and publish it on beemoo.com (there is none yet). Then point the app's links at the live pages: the offer screen's Terms and Privacy links go to `beemoo.com/terms` and `beemoo.com/privacy`, which don't exist; the live privacy policy is https://www.beemoo.com/privacy-policy/. Also add the terms link to Google's consent screen (Google Auth Platform → Branding). Apple checks these links in review.
- [ ] Register the sending domain/address with Apple (Sign in with Apple → email communication), so emails reach "Hide My Email" addresses.
- [ ] Launch countries (affects marketing-email rules and legal review).
- [ ] Offer screen wording: the five benefit lines, the badge ("Speech practice / Ages 3–9 / made fun"), the Basic Access line, and the copyright holder name ("© 2026 Beemoo" is a placeholder).
- [ ] Later: whether to add a US web checkout next to Apple in-app purchase (only alongside it, never instead — see Cal AI). Wait until Apple's link-out fee is settled by the courts.
- [ ] Later: whether to turn on Family Sharing (off for now; can't be turned off once on).

## Legal sign-off before launch (Lawyer)

- [ ] Children's privacy (COPPA): storing a child's progress on our server under the parent's Apple-account ID with no parent email attached (families with a subscription but no Beemoo account). Goes away with roadmap R4 (every subscriber will have an account).
- [ ] Marketing emails: US = notice on sign-up screen ("signing up agrees to emails"); everywhere else = same notice + opt-out box unticked by default (UK/EU "soft opt-in"). Confirm for each launch country — Germany is stricter in practice; Canada (CASL) has time limits on implied consent.
- [ ] Privacy policy: after an account is deleted, an anonymous record of the App Store subscription is kept (Apple's transaction number, product and dates; no account, email or child data).
- [ ] Privacy policy and terms: account belongs to the parent; only the child's first name (optional) and practice results are stored, no age; Apple-account-linked progress; how to delete data.
- [ ] If a US web checkout is added later: confirm Apple's rules and fees at that time.

## Build work (Claude)

Account model roadmap (agreed Dec 21, 2026; details in the plan doc, "Account and subscription model" and "Roadmap"):

- [x] R1. One subscription, many accounts: link table, owners copied into it (migration 0010), Premium through any link. Deleting an account removes its links; the subscription record is kept with no account attached (decided Dec 21).
- [x] R2. Purchase/restore links the subscription to the signed-in account (no more 409); a new purchase also links the account in its purchase tag. 160 server tests pass.
- [x] R3. "Who uses this subscription" check: `POST /api/v1/purchases/apple/account/` with Apple's signed proof, no sign-in, rate-limited; answers the masked email of the most recently used account or null. 168 server tests pass.
- [x] R4. Removed the no-account (Apple-account) storage: the two `apple-account/` endpoints, the "needs a subscription to save" rule, and the AppleAccount table; migration 0011 deletes the hidden users and their test data. Test helpers moved to `accounts/testing.py`. 144 server tests pass. Deploy the server only together with the app changes (R6–R7): the current app build still uses the removed sign-in.
- [x] R5. Delete my account needs a sign-in from the last 5 minutes on that device (403 `reauthentication_required` otherwise; the app signs in again and retries — built in R11). 148 server tests pass.
- [x] R6. App: no-account sign-in, Apple-ID linking and the "belongs to another account" result removed; at launch a signed-in phone refreshes its account from `/auth/me` (email, purchase tag, Premium) and forgets a sign-in the server dropped; old no-account sign-ins on test phones are cleared. 45 app tests pass on the iPhone 17e simulator.
- [x] R7. Account check at launch: a paying Apple ID with nobody signed in sees only the account screens (pointer screen "You already have a Beemoo account" with Log in / Create a new account, or "Create your account" with no close button) until signed in. `AccountCheckView.swift` (with two Xcode previews), 7 new tests; 52 app tests pass on the iPhone 17e simulator.
- [x] R8. Required account after the trial: setup's child is saved to the phone, then the account screens (R7) take over with no skip; the old optional "Keep progress safe" step and its "Not now" are gone. 54 app tests pass on the iPhone 17e simulator.
- [x] R9. Restore Purchases (offer screen) saves setup's child, then goes through the account check like a new trial; "No Beemoo subscription found" keeps the parent on the offer screen. 54 app tests pass.
- [x] R10. Logging in: the account's child replaces a different child on the phone (its levels and attempts are cleared, no merge); the same child is kept; an empty account gets the phone's child. 4 new tests; 58 app tests pass.
- [x] R11. Grown-ups → Account: Sign out saves first (if it can't: "Couldn't sign out right now. Check your connection."), then clears the child from the phone and runs the account check; the email is shown masked; "Delete my account" asks to sign in again when the server needs it, then carries on (only for the same account). 5 new tests; 63 app tests pass.
- [x] R12. A signed-in device fetches the same child's S progress from the account at launch and when the app comes back to the front (at most every 30 s), keeping whichever is further along per level, then uploads. 6 new tests; 69 app tests pass.
- [ ] R13–R14. Test suites, then a full Sandbox pass on the iPhone with a second device on the same Apple ID.

Roadmap 2 (Dec 22, 2026; details in the plan doc, "Roadmap 2: sign-up flow and children's data"). Every step is reviewed by Codex (read-only) before it counts as done; disagreements go to Anthony.

- [ ] Phase 1, sign-in (L1-L11): Apple and Google always sign in or create an account, from any screen. Email sign-up = choose a password, then confirm the email with a 6-digit code. Email log-in = password, or an emailed 6-digit code ("If an account exists for {email}, you'll receive a 6-digit code"); Forgot password by code. No email links. Sign in again checked on the server; safer Google linking; signed-in setup starts at the child's name with no back button.
  - [x] Server part (L1, L2, L6, L10, L11) built; 208 tests pass. Codex: 5 review rounds, all findings resolved; APPROVED for release together with the app's new email screens (L3), with a stop-first deploy. Not committed yet. The current app's Create account calls /auth/email/start/, which no longer creates accounts, so server and app must ship together.
    - New endpoints: email/signup/ (returns signupId) → email/signup/confirm/ (email, code, signupId); signin/; email/start/ → email/verify/ (log-in codes only); password/reset/ → password/reset/confirm/.
    - Decided (Dec 23): wipe all AWS data and start fresh, right after the new server version is live (django `flush` in a one-off ECS task). Any account the old version makes during the deploy overlap is wiped with it, so no special stop-first deploy is needed. Sign up again with the new app afterwards. RDS automatic backups keep the old data up to 7 days.
  - [x] L3: app email screens built (create: email + password → code; log in: password, "Email me a code instead", "Forgot password?"; create screens have "Already have an account? Log in"; "Sign in again" has the email locked and no Forgot password). Codex: 3 rounds, approved for simulator testing. Not yet compiled/tested (⌘U) or tried on the simulator; not committed.
  - Simulator test (Dec 23, local server, no password typing possible for Claude): 12 checks passed: log-in code/forgot password for an email with no account (neutral message, "no account" email, no code, nothing created), wrong code refused, resend note, back buttons, signed-out setup keeps its back button and the offer's Log In, create screens' "Already have an account? Log in" and back, create-with-email screen. Fixed from testing (Codex approved): log-in links moved above the keyboard; tapping empty space closes the keyboard; resend refocuses the code box. Optional later: stack the two log-in links at very large text sizes.
  - Still to test (needs Anthony to type passwords): create account → code → signed in; password log-in; wrong password; Forgot password end to end; L8 (log in to an account with no child → name screen, no back button); "Sign in again" before deleting the account.
  - Dec 23: "Use a different account" on the name screen removed (Anthony): it only signed out and left the just-made account behind. Switching accounts is Grown-ups → Account → Sign out.
  - Dec 23 bug (Anthony): subscribing during setup, signed out, landed on home with no "Create your account". Cause (Claude + Codex): after a successful purchase the app re-asked StoreKit, got an empty list, and took that as "no account needed". Fixed: the purchase itself now forces the account check (and its proof is linked to the account after sign-in); Close, Basic and Log In are disabled while it runs. Codex approved for testing. Still open: a purchase approved later (Ask to Buy) while signed out isn't caught; t.finish() before the account step; one combined account check at launch; a 401 while recording the purchase right after sign-in leaves the parent signed out on home.
  - [x] L8: signed in with no child → setup starts at the name screen, no back button, no Premium offer if the account has Premium, no Log In on the offer while signed in. Same status as L3.
  - Before release (from Codex's iOS review): L5 must replace the "Sign in again" token swap (a different account's sign-in is stored before the check); Phase 3: a failed child lookup is treated like an empty account, and stale 401s from purchase recording; Apple/Google answers should be validated like email ones; VoiceOver announcements for errors; Password AutoFill saving needs an associated domain (webcredentials).
    - Later: staff hardening (old staff tokens, DRF session auth), device-token lifetime, password-changed email, drop link_hash column next release.
- [ ] Phase 2, agreements (C1-C6): real Terms/Privacy pages; agreement only at account creation; marketing choice; parental permission before child data is saved; account requirement shown before purchase; grown-ups check before purchases and links.
- [ ] Phase 3, children's data (D1-D7): wait for the account's child; local data owned by an account; deleted children stay deleted; nothing lost at sign-out; no stale replies; reinstall asks for sign-in; one child per account.
- [ ] Phase 4, Premium (P1-P6): one Premium answer; real Subscription screen; honest offer screen; Restore that tells the truth; server subscription correctness; one place decides when an account is needed.
- [ ] Phase 5, progress (G1-G4): S level 1 and 2 can be finished; every sound syncs; practice history comes back; no speech text in logs.
- [ ] Phase 6, release (V1-V4): UI tests for account paths; two-device Sandbox pass; Codex final review; production checklist.

Simulator edge-case run (Dec 22, 2026), findings to fix:

- [x] F3 (important). Fixed Dec 22: setup no longer turns the app sideways when the account screens take over; checked on the iPhone 17e (sign out → pointer upright).
- [x] F7 (important). Fixed Dec 22: a different account in "Sign in again" is signed out again on the server and the previous sign-in put back; the parent sees "That's a different account. Sign in as …". Tests in ConfirmIdentityAndReturnTests.
- [x] F8. Fixed Dec 22: coming back to the front checks the sign-in (/auth/me), and with nobody signed in runs the account check (skipped during setup, and left alone if the server doesn't answer). Tests in ConfirmIdentityAndReturnTests.
- [ ] F5 (gameplay, not accounts). S level 1 "Find the spot on the snake": tapping a spot fills it but doesn't count, only a heard "s" does; if a child taps every spot the screen can never finish. The prompt says "Tap it and say S."
- [ ] F4 (decision). The Keychain sign-in survives deleting the app, so a reinstall signs straight back in and restores the child. Speech Blubs starts signed out. Proposed: forget a leftover sign-in on the first launch after install.
- [ ] F1. Settings → Account shows a fixed "Subscription: Free" and a Sign out row that does nothing (the working one is Grown-ups → Account).
- [ ] F2. Offer screen: the Restore error replaces the price/renewal line under Try It FREE; show it below the terms instead.
- [ ] F6. Delete confirmation says "from this iPhone" on an iPad.
- [ ] Note: nothing in the app is locked behind Premium yet, so "every device on the account is Premium" can't be seen until the free/locked content is decided.


Order agreed Dec 14, 2026:

- [ ] Test the new-phone restore for real: delete and reinstall the app (and on a second device) with an Apple Sandbox test account. The simulator test kept the sign-in token, so it didn't prove a fresh Apple-account sign-in after reinstall.
- [ ] Before release: the "Treat as subscribed" switch and the Testing section are debug-only (compiled out of App Store builds) — confirm in the release build.
- [ ] Grown-ups question is now "Enter the year you were born" (18–122, Beemoo's own number pad, never saved): built, 2 tests pass, checked on the iPhone 17e (all four digits show before opening). Still to check on the Pro Max and iPad.
- [ ] Sign-in screens: the country for the marketing-email rule comes from the phone's region; switch to the App Store storefront country (StoreKit gives a 3-letter code).
- [ ] Server: App Store Server Notifications (version 2) endpoint, so renewals, cancellations and refunds are recorded even when the app isn't opened. Needs the App Store Connect app record.
- [ ] Linking rules: account ↔ subscription both ways, merge children (further-along progress wins), one subscription per account.
- [ ] Anthony: back up `AuthKey_DWQ9F4DQ9K.p8` somewhere safe (e.g. password manager) and then delete the copy in Downloads. Apple can't re-download it. The server's copy is in `backend/secrets/` (ignored by git and Docker).
- [ ] Try Sign in with Apple + "Delete my account" end to end on the iPhone (needs `docker compose up -d` first). Sign-ins from before Dec 15 have no refresh token; sign in with Apple again once.
- [ ] AWS: give the server the Sign in with Apple key through a secret store, not a file in the image.
- [ ] Locked-content pop-up (after "what stays free" is decided).
- [ ] Full QA pass with screenshots of every screen.
- [ ] Check the end-of-setup offer screen on the iPhone 17 Pro Max and iPad Pro 13 (only checked on the iPhone 17e).
- [ ] Check the grown-ups gate pop-up on the iPad Pro 13 and iPhone 17 Pro Max (only checked on the iPhone 17e).

## Later: progress tracking (separate project, not part of sign-up)

- [ ] A new phone gets the child's profile and S level progress back, but not the history of individual attempts (they stay on the server). Decide if the phone needs them.
- [ ] Decide how many practice attempts the phone keeps (needs more thought). Today there's no cap: about 360 bytes each, roughly 8–20 MB after a year of daily use. Options discussed Dec 14, 2026: (1) only the latest attempt per word — tiny file, but all history is lost; (2) the most recent N attempts (e.g. 2,000 ≈ 0.7 MB), oldest dropped first, and attempts already uploaded to the server cleared from the phone.
- [ ] Grown-ups Progress screen: its "by concept" view (ONE, MANY…) doesn't fit speech sounds. Redesign as part of this project.
- [ ] How S levels are scored, unlocked and starred (currently 10+ words at 80% first-try unlocks the next level; 90% = 3 stars, 70% = 2).

## Before going live on AWS (Claude, with Anthony for accounts)

- [ ] Production settings: real `SECRET_KEY` from a secret store (the current one is a development key), `DEBUG` off, `ALLOWED_HOSTS` limited, CORS limited, real database password.
- [x] App Store Server Notifications switched on (Dec 15): Production and Sandbox URL in App Store Connect = https://api.beemoo.com/api/v1/purchases/apple/notifications/ (version 2). Checked from outside: reachable; empty or forged messages refused.
- [x] Sign in with Apple refresh tokens encrypted in the database (Dec 15): `accounts/encryption.py` (Fernet: AES + HMAC), key from `BEEMOO_FIELD_KEYS` (AWS: Secrets Manager secret kept even if the stack is deleted; locally derived from the development key). Comma-separated keys allow replacing a key without losing tokens. Migration 0009 encrypts tokens saved before. Sign-in and "Delete my account" unchanged. Server 7 new tests (153 total).
- [x] Rate limits use a shared cache and the real client address from the load balancer (Dec 15).
- [x] Security tidy-up (Dec 15): old IAM user `beemoo-s3-user`'s 3-year-old access key deactivated (reactivate in IAM if something needed it; delete later). On AWS the API docs/schema and the Django admin are switched off (`DJANGO_ADMIN_ENABLED=1` brings the admin back). Rate limits now count in a shared PostgreSQL cache table (`DJANGO_CACHE=database`), so all worker processes and server copies share one count. Alerts to support@beemoo.com (confirm AWS's "Subscription Confirmation" email once): server down 2 min, 10+ server errors in 5 min, slow (p90 > 2 s for 15 min), database CPU > 80%, storage < 2 GB, memory < 64 MB. Server tests: 146 (also run with the database cache).
- [x] Backend live on AWS (Dec 15): https://api.beemoo.com (ECS Fargate x86 behind an HTTPS load balancer, RDS PostgreSQL 17, media on S3 `beemoo-mediabucket-g8clns4ssfpi`, secrets in Secrets Manager, $100/month budget alert to support@beemoo.com). Deploys automatically on push to main via GitHub Actions (`.github/workflows/backend-deploy.yml`: tests → AWS setup → media → image → rollout → health check); AWS trusts only this repo's main branch through GitHub's immutable OIDC ID (`deploy/github-deploy-role.yaml`, role `beemoo-github-deploy`, no stored keys). Cloudflare: certificate-check CNAME + `api` CNAME → load balancer (DNS only). App: Settings → Testing → Server (This Mac / AWS; debug builds default to the Mac, other builds always AWS); simulator connected to AWS. Latency from the Mac: ~32 ms per request on an open connection, ~120 ms with a new connection, 0.4–0.8 s for the first request after idle.
- [x] Run database migrations as a deploy step (the AWS image runs `migrate` before starting).
- [ ] Set `APPLE_APP_APPLE_ID` (the app's numeric id from App Store Connect, once the app record exists) — the server refuses App Store (Production) data without it.
- [ ] Production must run with `DEBUG` off so `APPLE_ALLOWED_ENVIRONMENTS` drops "Xcode" (Xcode test data isn't signed by Apple) and `APPLE_ONLINE_CHECKS` is on.
- [x] SendGrid as the email backend on AWS (Dec 22; SMTP relay, settings in deploy/beemoo-aws.yaml).
- [ ] Make the emailed sign-in link open the app (Universal Link: apple-app-site-association file on beemoo.com for `/app/sign-in`).

## Housekeeping (Anthony decides when)

- [ ] Google: add the Beemoo logo to the consent screen (triggers Google verification).

- [ ] AWS: make an everyday admin login with MFA instead of using the root login; check MFA is on for root.
- [ ] AWS testing gaps: Xcode test purchases ("Xcode" environment) aren't accepted on AWS — use a Sandbox tester on the phone; leftover empty bucket `beemoo-media-621758430660` can be deleted.
- [ ] Unused files kept on purpose: old home, tab bar and sound-picker files; `OnboardingProgressDots.swift` (dots removed Dec 14). Delete when you're ready.
- [ ] Leftovers: `.sh_reuse_sheet.jpg` in the repo root; `backend/db.sqlite3` and `backend/sqlite_export.json` (old SQLite data, kept as backup after the move to Postgres).
- [ ] SH-sound images were generated and delivered (`SH_images_cutouts_all.zip`) but not added to the app yet.
- [ ] Voice recordings and sound effects: on hold.
- [ ] Nothing from this work is committed to git yet.

## Done
- [x] Server check for families without a Beemoo account (Dec 15): they can save a child, progress or practice attempts only while the server has an active subscription for them (403 `subscription_required` otherwise); reading and deleting their own data always work; Beemoo accounts aren't affected (`accounts/permissions.py`). After a purchase the app now records the subscription before uploading. Note: Settings → Testing → "Treat as subscribed" no longer lets an unsubscribed Apple-account sign-in save to the server — use an Xcode test purchase instead. Server 4 new tests (140 total, local Postgres); app 1 new test (35 pass).
- [x] Live updates from Apple (App Store Server Notifications V2), Dec 15: `POST /api/v1/purchases/apple/notifications/` (no sign-in; Apple's signature on the notification and on the transaction inside is checked, forged or other-app ones refused). Updates the recorded subscription for renewals, expiry, refunds and refund reversals, and keeps Premium during Apple's billing grace period until it ends. A late, older message can't undo a newer one (refund state follows the newest transaction Apple signed). A subscription not recorded yet goes to the account whose purchase tag it carries, otherwise it's skipped until the app sends it. Other environments are acknowledged and ignored. Migration 0008. Server 11 tests (136 total, local Postgres).
- [x] Purchases tagged with the Beemoo account (Dec 15): each real account gets a permanent random purchase tag (UUID, `AppAccountToken`, migration 0007), returned as `appAccountToken` in the account details (none for Apple-account families). The app hands it to Apple when a signed-in parent buys (StoreKit `.appAccountToken`), so Apple signs it into the purchase. The server gives a new subscription to the tagged account even if the phone is signed in as someone else (that phone gets the usual 409 "belongs to another account"); untagged or unknown tags work as before; existing subscriptions are never moved. Older sign-ins fetch the tag from `auth/me` once. Server 7 tests (125 total, local Postgres); app 4 tests (34 pass, iPhone 17e simulator). Needs `docker compose exec backend python manage.py migrate`.
- [x] Google sign-in published (Dec 15): Google Auth Platform branding — app name Beemoo, home page https://www.beemoo.com, privacy policy https://www.beemoo.com/privacy-policy/, authorized domain beemoo.com, support email support@beemoo.com; publishing status In production (any Google account can sign in; no Google review needed with basic scopes and no logo).
- [x] Yearly plan availability: "1 Year Upfront" is on sale in all countries (set automatically with the price). The panel that errored earlier was the optional "Monthly with a 12-Month Commitment" option, left off (Dec 15).
- [x] Offer screen with the yearly-first plans checked on iPad (A16), iPhone 17 Pro Max and iPhone 17e simulators: "Try It FREE!", "7 days free, then $69.99/year. Cancel anytime.", "Or pay monthly: $14.99/month", nothing cut off (Dec 15). Simulator tip: to see the offer again after a test purchase, delete it in Xcode's Transactions window (debug bar StoreKit button), relaunch the app, then Settings → Testing → Restart onboarding.
- [x] Grown-ups gate checked on iPhone 17e and 17 Pro Max simulators: keypad fits, 1990 opens Grown-ups upright (Dec 15).
- [x] Subscription products and prices (Dec 16): App Store Connect group "Beemoo Premium" — level 1 "Beemoo Premium Yearly" (`beemoo.premium.yearly`) $69.99/year with a 7-day free trial; level 2 "Beemoo Premium Monthly" (`beemoo.premium.monthly`) $14.99/month, no trial; prices auto-converted for 175 countries; en-US display names and descriptions. `Beemoo.storekit` matches. Offer screen: "Try It FREE!" starts the yearly trial ("7 days free, then $69.99/year. Cancel anytime."), with "Or pay monthly: $14.99/month" as the link under it; trial eligibility now read from the yearly plan.
- [x] App Store Connect app record created (Dec 15): "Beemoo: Kids Speech Therapy" (name can change before release), English (U.S.), bundle `beemoo.BeemooArticulation`, SKU `beemoo-ios`, App Store ID 6847874124 (set as `APPLE_APP_APPLE_ID` in `compose.yaml`).
- [x] Sign in with Apple key "Beemoo Sign in with Apple" registered (key ID DWQ9F4DQ9K, primary App ID beemoo.BeemooArticulation), downloaded and copied to `backend/secrets/` (ignored by git and Docker); key ID and path set in `compose.yaml`. Apple accepted the key in a test call (Dec 15).
- [x] "Delete my account" (Grown-ups → Account, signed in): subscribers first see "Your subscription won't stop" (billed by Apple) with Manage subscription (Apple's own page in the app) / Continue deleting; then "Delete your Beemoo account?" (can't be undone). Server `auth/delete-account/` deletes the account and everything under it (children, progress, attempts, profile, sign-ins on all devices, Apple/Google links, Apple-ID link, subscription record, emailed codes) and revokes Sign in with Apple with Apple first (once the key is set). Phone signs out and returns to setup; nothing deleted if the server can't be reached. A subscriber who comes back starts fresh and their subscription relinks. Migration 0006. Server 10 tests (118 total, local Postgres; Docker in the workspace wouldn't start); app 2 tests (30 pass). Not yet tried on screen (needs a signed-in account) (Dec 15).
- [x] iPad sign-in screen centred (content in the middle of the screen, bigger Beemoo and title); chosen by Anthony from before/after screenshots (Dec 15). Phones unchanged.
- [x] "Delete my child's data" (Grown-ups → Settings → Child): deletes only this phone's child (a therapist with several children can remove just one), on the server first, then the phone; nothing deleted if the server can't be reached. After a delete the phone doesn't bring another saved child back at launch (setup starts fresh); a deliberate sign-in still can. Server 6 tests (108 total); app 5 tests (all pass). Simulator: delete → setup, relaunch stays on setup (Dec 15).
- [x] Grown-ups area layered over the home screen so the app turns once each way (fixed the shimmy in Anthony's Dec 15 recording); the gate's fourth digit shows before the check. Tested by Anthony on his iPhone (Dec 15).
- [x] Grown-ups area upright on iPhone (after the grown-ups question; back to sideways on Done); sign-in screen always upright; Settings "Wrong-answer response" is now a list (the three choices didn't fit side by side upright). Checked on the iPhone 17e simulator: list, Progress, Tips, Settings, Switch Child, Account, Create account (Dec 15).
- [x] Sign in with Apple turned off by the parent (Settings → Apple Account → Sign in with Apple): the app remembers Apple's id for the person, asks Apple at launch (and on Apple's notice while running), and signs out on the phone if revoked; offline = no change. 2 app tests (28 total, iPhone 17 Pro Max simulator). Sign-in screens checked on iPhone 17 Pro Max and iPad (A16) simulators (Dec 15).
- [x] Continue with Google in the app: GoogleSignIn package 10.1.0; "Continue with Google" button styled like the email button, using Google's official "G" from the package (falls back to Google's own button if the image isn't found); Google sign-in result goes to the server with a one-time nonce; cancelling shows no error. 2 app tests (26 total). Simulator: Google's page shows "Sign in to continue to Beemoo". Full Google sign-in worked on Anthony's iPhone with anthonyjrubin@gmail.com (Dec 15).
- [x] Google Cloud set up under support@beemoo.com: project "Beemoo" (`beemoo-517817`), Google Auth Platform (app name Beemoo, External, testing), test user support@beemoo.com, iOS client "Beemoo iOS" for `beemoo.BeemooArticulation` (team HN3CBVDN9U). Client ID in `compose.yaml` (server) and `BeemooArticulation-Info.plist` (app, with its URL scheme). Server `auth/google/` endpoint and 8 tests (102 total) (Dec 15).
- [x] Sign in with Apple: "Continue with Apple" (black Apple button) above email on the sign-in screens; asks only for the email, no name. Capability added in Xcode (BeeMoo, LLC team). Server `auth/apple/` checks Apple's signature with Apple's public keys, our bundle id, expiry and a one-time nonce; first sign-in adds the Apple ID to an existing account with the same email or creates one ("Hide My Email" addresses get their own account). Migration 0005 (`SignInIdentity`, also for Google). 10 server tests (94 total, Docker Postgres 17); 2 app tests (24 total). Simulator: button shows; a full sign-in needs an Apple Account signed in on the simulator or a real iPhone (Dec 15).
- [x] Email sign-in and "create account" (6-digit emailed code; the same code signs in or creates the account). Opened from "I already have an account" (welcome), "Log In" (offer), Grown-ups → Account (Log in / Create account / email + Sign out), and the optional "Keep progress safe" offer after the trial starts ("Not now"). US shows the email notice; elsewhere also the opt-out box. After sign-in: the Apple account's data (subscription families) moves into the account, the child comes back if the phone has none, and all attempts are sent again. Server: `apple-account/link/` (6 tests, 84 total, Docker Postgres 17). App: 8 tests. Simulator: screens open and the code request reaches the server (Dec 15).

- [x] Child profile store, onboarding routing, upright onboarding on iPhone (steps 1–2).
- [x] Welcome, name and "what to work on" screens; home lists picked categories first (steps 3–6).
- [x] End-of-setup offer screen modeled on ABCmouse (step 7, iPhone 17e).
- [x] Backend on PostgreSQL (step 8).
- [x] Backend parent accounts and per-device sign-in tokens (step 9).
- [x] Backend child profiles, progress import, child data locked to its parent (step 10).
- [x] Backend email sign-in code and link (step 11; emails print to the server log until SendGrid).
- [x] Grown-ups gate: pop-up over the dimmed screen, X top left, wrong-answer message, asks every time (step 12).
- [x] Server: keeps a family's data under their Apple account (Apple's signed appTransactionID, checked with Apple's library against Apple Root CA - G3); 13 tests.
- [x] Apple in-app purchase (StoreKit 2, placeholder prices): "Try It FREE!" opens Apple's trial sheet; price and renewal terms shown under the button from the App Store; "Best value" yearly link; "Start Premium" wording when the trial was already used; "Restore Purchases" in the footer; subscribed families skip the offer in setup; every verified transaction (purchase, renewal, restore) is sent to the server, which checks Apple's signature and records the subscription (one subscription, one account); `premium` status in the account. Checked in the simulator with Xcode's test store, including the server recording it ("Server: subscription active", Dec 15); 7 server tests.
- [x] App sync, part B: signs in with the Apple account at launch for subscription families, puts the child back before setup on a new phone, uploads at launch and after each S level; Settings → Testing has "Treat as subscribed", status, Sync now, Sign out of server; Xcode StoreKit test setup (`Beemoo.storekit` + shared scheme). Checked in the simulator against the backend.
- [x] App sync, part A: sign-in token kept in the Keychain; Apple-account sign-in; upload of profile, S progress and only-new attempts; restore on a new phone (9 tests).
- [x] Practice attempts saved on the phone across app restarts (`TrialLogger`, 4 automated tests), so there's real data to test storing a child's progress; S level scoring counts only the run that just ended.
