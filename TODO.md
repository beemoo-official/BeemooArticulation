# BEEMOO — running TODO list

Things that must not get lost. Claude adds to this whenever something new comes up and ticks items
off when they're done. Plan details: "Beemoo sign-up flow: implementation plan" doc
(https://claude.ai/artifact/KCjndNmDgq6ihbznKBN3vQ).

Owner: **Anthony** = needs your decision, account or action · **Claude** = build work · **Lawyer** = legal sign-off.

---

## Decisions needed (Anthony)
- Decided (Dec 15): games and the home screen are sideways; everything for parents (setup, sign-up/sign-in, paywall, grown-ups area, settings) is upright on iPhone, like ABCmouse's Parent Center. iPad rotates freely.

- [ ] Subscription prices (monthly / yearly) and free-trial length. The app currently uses placeholders in `BeemooArticulation/Beemoo.storekit`: $14.99/month, $69.99/year, 7-day free trial on both. Replace them there and create the real products in App Store Connect with the same ids (`beemoo.premium.monthly`, `beemoo.premium.yearly`).
- [ ] Offer screen plan layout: "Try It FREE!" starts the monthly plan; the yearly plan is a "Best value: $69.99/year" link under the price line (like ABCmouse's fine print). Confirm or change. For reference: ABCmouse $14.99/mo or $69.99/yr; Speech Blubs $14.49/mo.
- [ ] What stays free ("Basic Access") — sets the locked-content pop-up and the Basic box wording on the offer screen.
- [ ] Sign-in email sending address (currently placeholder `hello@beemoo.com`) and a SendGrid account.
- [ ] Real Terms & Conditions and Privacy Policy URLs on beemoo.com (offer screen currently links to placeholders `beemoo.com/terms` and `beemoo.com/privacy`).
- [ ] Google sign-in is in "Testing" (only listed test users can sign in; support@beemoo.com is one). Before launch: finish Branding (logo, home page, privacy policy, terms links, authorized domain beemoo.com) and click "Publish app" in Google Auth Platform → Audience (project `beemoo-517817`, under support@beemoo.com).
- [ ] Once SendGrid is set up: register the sending domain/address with Apple (Sign in with Apple → email communication), so emails reach "Hide My Email" addresses.
- [ ] Launch countries (affects marketing-email rules and legal review).
- [ ] Offer screen wording: the five benefit lines, the badge ("Speech practice / Ages 3–9 / made fun"), the Basic Access line, and the copyright holder name ("© 2026 Beemoo" is a placeholder).
- [ ] Later: whether to add a US web checkout next to Apple in-app purchase (only alongside it, never instead — see Cal AI). Wait until Apple's link-out fee is settled by the courts.
- [ ] Later: whether to turn on Family Sharing (off for now; can't be turned off once on).

## Legal sign-off before launch (Lawyer)

- [ ] Children's privacy (COPPA): storing a child's progress on our server under the parent's Apple-account ID with no parent email attached (families with a subscription but no Beemoo account).
- [ ] Marketing emails: US = notice on sign-up screen ("signing up agrees to emails"); everywhere else = same notice + opt-out box unticked by default (UK/EU "soft opt-in"). Confirm for each launch country — Germany is stricter in practice; Canada (CASL) has time limits on implied consent.
- [ ] Privacy policy and terms: account belongs to the parent; only the child's first name (optional) and practice results are stored, no age; Apple-account-linked progress; how to delete data.
- [ ] If a US web checkout is added later: confirm Apple's rules and fees at that time.

## Build work (Claude)

Order agreed Dec 14, 2026:

- [ ] Test the new-phone restore for real: delete and reinstall the app (and on a second device) with an Apple Sandbox test account. The simulator test kept the sign-in token, so it didn't prove a fresh Apple-account sign-in after reinstall.
- [ ] Server: only allow the Apple-account sign-in for families with a subscription (the app checks today; the server doesn't) — once purchases exist.
- [ ] Before release: the "Treat as subscribed" switch and the Testing section are debug-only (compiled out of App Store builds) — confirm in the release build.
- [ ] Grown-ups question is now "Enter the year you were born" (18–122, Beemoo's own number pad, never saved): built, 2 tests pass, checked on the iPhone 17e (all four digits show before opening). Still to check on the Pro Max and iPad.
- [ ] Sign-in screens: the country for the marketing-email rule comes from the phone's region; switch to the App Store storefront country (StoreKit gives a 3-letter code).
- [ ] Server: App Store Server Notifications (version 2) endpoint, so renewals, cancellations and refunds are recorded even when the app isn't opened. Needs the App Store Connect app record.
- [ ] Linking rules: account ↔ subscription both ways (purchases by a signed-in Beemoo account should carry its id as Apple's `appAccountToken`), merge children (further-along progress wins), one subscription per account.
- [ ] Anthony: back up `AuthKey_DWQ9F4DQ9K.p8` somewhere safe (e.g. password manager) and then delete the copy in Downloads. Apple can't re-download it. The server's copy is in `backend/secrets/` (ignored by git and Docker).
- [ ] Try Sign in with Apple + "Delete my account" end to end on the iPhone (needs `docker compose up -d` first). Sign-ins from before Dec 15 have no refresh token; sign in with Apple again once.
- [ ] AWS: give the server the Sign in with Apple key through a secret store, not a file in the image.
- [ ] Before AWS: store Sign in with Apple refresh tokens encrypted (they're plain text in the database for now).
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

- [ ] Host the backend on AWS with a public HTTPS address; database on Amazon RDS for PostgreSQL.
- [ ] Production settings: real `SECRET_KEY` from a secret store (the current one is a development key), `DEBUG` off, `ALLOWED_HOSTS` limited, CORS limited, real database password.
- [ ] Rate limits (sign-in tries, email codes) need a shared cache (e.g. Redis) and the real client address from the load balancer.
- [ ] Run database migrations as a deploy step.
- [ ] Set `APPLE_APP_APPLE_ID` (the app's numeric id from App Store Connect, once the app record exists) — the server refuses App Store (Production) data without it.
- [ ] Production must run with `DEBUG` off so `APPLE_ALLOWED_ENVIRONMENTS` drops "Xcode" (Xcode test data isn't signed by Apple) and `APPLE_ONLINE_CHECKS` is on.
- [ ] SendGrid as the email backend (`EMAIL_BACKEND` env setting).
- [ ] Make the emailed sign-in link open the app (Universal Link: apple-app-site-association file on beemoo.com for `/app/sign-in`).

## Housekeeping (Anthony decides when)

- [ ] Simulator testing tip: the test subscription bought on Dec 15 is still active in the simulator. To see the free-trial offer again, delete it in Xcode → Debug → StoreKit → Manage Transactions.

- [ ] Unused files kept on purpose: old home, tab bar and sound-picker files; `OnboardingProgressDots.swift` (dots removed Dec 14). Delete when you're ready.
- [ ] Leftovers: `.sh_reuse_sheet.jpg` in the repo root; `backend/db.sqlite3` and `backend/sqlite_export.json` (old SQLite data, kept as backup after the move to Postgres).
- [ ] SH-sound images were generated and delivered (`SH_images_cutouts_all.zip`) but not added to the app yet.
- [ ] Voice recordings and sound effects: on hold.
- [ ] Nothing from this work is committed to git yet.

## Done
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
