# AIRway release review · 1 January 2027

**HOLD for public launch.** Suitable for further isolated QA. The automated journeys below passed. The Android release, production configuration, live beneficiary verification, real device and operational checks remain open. This review covers the existing `feat/airway-30-70-payment-lifecycle` snapshot at `fdd030bd` and the changes in this review. It does not certify any laptop database or a deployed server.

[Baseline and feature inventory](BASELINE.md) · [Individual test register](TEST_RESULTS.csv) · [Settlement policy](../product/PAYMENT_AND_SETTLEMENT_POLICY.md)

## What changed

1. Checked the current branch, project layout, policy, settings, models, endpoints, Flutter callers, tests and admin routes. Recorded the pre-change baseline. Prioritized incorrect settlement and repeated charges, then lost receipts, operator visibility, worker requests, performance and launch checks.
2. Fixed payment proof checks in direct verification and the signed webhook. A conflicting provider lookup on a current staged attempt holds it for review and blocks another checkout. Incomplete signed capture events fail before financial operations. A later valid event can settle once. Logs on these paths no longer include signature fragments or provider references. Operators can see pending checks and conflicting payments by opening the corresponding dashboard queue.
3. Added an owner-scoped receipt endpoint, payment-specific notification routing and a read-only comparison command. Reused the existing order and wallet records. The receipt never derives success from completion of a service. Separate appointment payments stay separate. An automatic reversal uses the recorded gateway amount.
4. Reworked the receipt screen with accessible status changes, a loading skeleton, truthful timestamps, a clear next action, reduced-motion support and a single in-flight refresh. Removed the fixed phone from legacy checkout. Added a response body deadline to 11 network clients. A slow response after headers no longer leaves these reads waiting indefinitely. The Android process and payment SDK can still outlive these Dart futures.
5. Added request pagination, safer retry and empty states, a loading skeleton and a pause for polling while a different route is on top. Kept prominent earnings and reward cues for a real amount. A missing rate now reads **Service pay unavailable**. The worker can see why accepting is unavailable. Filter counts describe the current page. Home still previews the newest offers. The pilot audit now calls out missing inspection pay.
6. Batched related offer lines and customer reputation queries. Added authorization tests and corrected finance review permission names. Restricted payment and refund views to relevant staff permissions. The admin detail hides the raw gateway payload and signature. Production startup rejects debug, demo banking, explicit test gateway IDs and private/public upload directory overlap. Removed a hardcoded Django key from the obsolete settings backup.
7. Re-ran integrated and full tests and the offline launch gates. No application migration, pricing change, new runtime dependency, automatic worker transfer, live payment, production data change or deployment.

## Verification summary

| Gate | Before | Final result | How it was checked |
|---|---|---|---|
| Django on PostgreSQL 16.2 | 838 passed in 33.721 s | **PASS** 852 in 37.508 s, zero skips | Django 6.0.10, Python 3.12, private disposable DB, test settings with fast password hashing only |
| SQLite repeat | Separate cross-check | **PASS with 2 skips** 850 passed of 852 in 19.856 s | The capability and concurrent slot tests skipped here both ran on PostgreSQL |
| Flutter | 89 passed | **PASS** 100 passed | Flutter 3.50.4, Dart 3.14.4, test host, one runner, existing scenarios retained |
| Flutter to Django over HTTP | No joined client test | **PASS** 1 opt-in journey | Flutter networking code, Django live test server on loopback and PostgreSQL. Mocked secure storage, synthetic image and provider |
| Android bundle checker | Extra tooling | **PASS** 3 fixture tests | Synthetic manifest, ELF alignment and Firebase/OAuth consistency. Actual bundle unavailable |
| Static analysis | Exit 1, 253 info | **FAIL** exit 1, 249 info, zero warnings and errors | `flutter analyze --no-pub`. Includes SDK deprecations and style findings |
| Build | Android SDK missing | **BLOCKED** debug APK and release AAB | Both commands attempted. Only the Linux host was listed. Linux debug asset bundle succeeded |
| Schema | Checks passed | **PASS** ordinary test and production-shaped checks, zero model drift, clean migration check | Offline settings with generated secrets and local database only |
| Backup rehearsal | No production access | **PASS** disposable schema and seeded data only | Migrated an isolated empty database. Restored a custom-format dump into a second new DB. Compared all 210 migration names, 119 table names and 451 permission records. Restore passed `migrate --check` |
| Static files | No release rehearsal | **PASS with caveat** 187 files collected | Three duplicate admin JS paths. `findstatic` resolved Unfold before Django for actions, popup response and related object lookups. Browser smoke check still required |
| Deployment | 7 errors, 175 warnings | **FAIL** 7 errors, 174 warnings | Production-shaped `check --deploy` with no live credentials. 70 W001 and 102 W002 API documentation warnings plus two HSTS warnings. Both recovery endpoints have explicit response schemas |
| Pilot coverage | No user DB access | **BLOCKED** actual pilot | On the empty migrated DB a synthetic pin correctly failed with no enabled area. Four pilot fixture tests cover a valid pin, overlapping zones, finance and pay gaps |

**956 distinct automated checks passed.** This includes 852 backend tests, 100 Flutter tests, one separate HTTP journey and three Android metadata checks. SQLite and targeted reruns are excluded from this total. The CSV lists each case, source, runner and repeat status. Filter Coverage to NEW to see the 14 Django additions, 11 Flutter additions and one HTTP journey. Existing tests also assert the revised missing-rate copy. Intermediate failures included the mismatched callback returning 200, a signed incomplete capture returning 200, a Flutter test looking for a lazy offscreen button and then targeting multiple scroll views, a mistyped test module, an audit command missing its required pin and an incorrect test expectation about the worker balance after cash collection. Moving the loopback client into test support also cleared an analyzer warning for its mocked secure storage. A second loopback run initially found that Django test cleanup had removed the opening finance chart. The opt-in test now preserves its original test chart across runs. The checks were corrected or rerun with the right inputs. The final failures and blocks above remain open.

## Customer, worker and admin scenarios

PASS applies to the described layer only. API tests used isolated Django clients. The new full journey uses two JWT logins, a seeded cart and real database writes with temporary photo storage. External gateways, Firebase and banking were isolated or mocked. Widget tests used test surfaces and mocked transport or SDK channels. The separate HTTP run used the actual Flutter data clients against a loopback server. No claim of a complete physical two-phone session.

| Scenario | Expected | Observed | Method | Result | Change |
|---|---|---|---|---|---|
| Sign-in and recovery | Invalid passwords denied, verified reset invalidates old sessions | Login, missing user, stale access and refresh, SMS proof and protected admin credentials exercised | Account API | PASS | Existing |
| Registration and account | Consent, identity and saved data belong to one user | Google UID reuse, no auto-link by email, address edits, favourites, language and deletion checks passed | Account fixtures | PASS | Existing |
| Address and location | Recheck saved pin, city and zone | Invalid coordinates rejected, city pause respected, stale worker location hidden | API and location rules | PASS | Existing |
| Service selection | Apply availability and skill rules | Coverage, categories, package, quantity, add-on and answer validation tests passed | Catalogue, cart and bill tests | PASS | Existing |
| Double submit and scheduling | One booking or reservation for a slot | Repeat checkout rejected. Concurrent slot reservation selected one winner on PostgreSQL | API and concurrent DB test | PASS | Added joined journey |
| Application | Reject incomplete data without partial profile | Missing hours, missing photo and invalid services fail. Valid submission remains pending | API and DB | PASS | Existing |
| Worker approval | Approval grants worker role and keeps availability off | Approved offline, repeated approval preserved one role. Ineligible profile stayed pending | Admin service and dashboard | PASS | Existing |
| Matching | Only approved, skilled, available workers in coverage | Verified task requirements, overlap, unavailable slots and offline acceptance rejection passed | Dispatcher and API | PASS | Batched reads |
| Competing workers | One acceptance, one assignment | First acceptance wins, concurrent and repeat acceptance tests passed, other workers blocked | PostgreSQL and API | PASS | Added replay in journey |
| Decline, silence and no match | Respect retry limits and follow-up | Four rounds, reminder stop, missed visit and repeat help tests passed | Booking rules and API | PASS | Existing |
| Mixed visit like order 13 | Sum configured components once | ₹111.75 + ₹224.25 + ₹111.75 gave ₹447.75. A missing visit rate withheld the partial total. Repair rolls back when notifications conflict | Inspection fixtures and command | PASS | Pilot check now flags a missing rate |
| Worker offer and inbox | Accept from either surface without null cast | Both returned the assignment ID once. Black bold earnings, reward eligibility and absent pay checked | Widget and mock HTTP | PASS | Clearer unavailable state |
| Offer history | Reach a second page from an empty filter and recover offline | Requested pages 1, 2, 1. A transport failure showed Retry and no stale action | Widget and mock HTTP | PASS | Pagination and retry |
| Jobs and countdown | Nearest active visits first, no ticking seconds | Sorting, minute changes, one-minute edge and reached time passed | Flutter clock and models | PASS | Existing |
| Work evidence | Only assigned worker can upload camera evidence | Before/after accepted for worker, gallery and unauthorized uploads rejected | Multipart API | PASS | Added joined journey |
| Start and completion | Require correct codes | Five failed starts lock, customer can refresh expired start code, invalid completion counted. Valid OTP unlocked balance | API and order detail | PASS | Added joined journey |
| Customer contact | Keep precise location private until assignment | Pre-acceptance location hidden and phone access follows the one-hour rule | API tests | PASS | Existing |
| Rating and support | One rating and participant-only evidence | Rating created once then 409, private dispute evidence and no-show grace tests passed | JWT and dispute API | PASS | Joined review test |
| Push and inbox | User-scoped records and bounded delivery | Owner checks, token reassignment, device selection, collapse and expiry passed with mocked delivery | Django notification tests | PASS | Receipt routing |
| Staff access | Restrict queues and sensitive records | Normal user redirected, support-only staff received 403. Explicit viewers saw allowed lists, no refund creation permission | Rendered admin and permission tests | PASS | Finance role checks |
| Admin review | Show a held payment and remove a settled one | Review count 1 then 0. Detail omitted private payload token and signature field | Admin HTML and DB | PASS | Shared filters and new queues |
| Profile and administration | Apply worker decisions to downstream records | Review, rejection reason, zone audit, worker notification and weekly settlement report tests passed | Django admin, worker API | PASS | Existing |

## Payments, cancellations and refunds

The current policy charges a 30% online advance. A normal appointment's remaining 70% becomes payable once all its active services are complete with the required OTP. A separate appointment can remain open. Existing rules for approved inspection quotes, extra work and legacy or prepaid records remain in place. Wallet usage is limited to the eligible balance. COD requires a worker report and matching customer confirmation. Worker settlement remains admin controlled.

**Decision needed before publishing the terms.** The brief mentions 22:00 IST the previous evening and completion across the order. The existing policy for new bookings uses the service calendar day in India and the settlement unit is the appointment. The measured cutoff below is midnight. Stored terms remain authoritative for older bookings. No silent policy migration was made.

| Scenario | Expected | Observed | Method | Result | Change |
|---|---|---|---|---|---|
| Advance, completion and review | One advance, one balance and one earning | Synthetic ₹590 total, ₹177 advance, ₹413 balance and ₹300 earning. Duplicate verification preserved two payment rows. Rating submitted once | JWT, signed mock, API and DB assertions | PASS | New journey |
| Several visits and cancelled lines | Lock open services and permit a complete group | Early balance rejected, completed appointment payable while another was pending. Cancelled lines excluded | Staged payment API | PASS | Existing |
| Checkout ID and capture facts | Require consistent provider evidence | Unrelated ID initially returned 200. After fix, conflicting reference, captured flag, fractional or boolean paise and partial refund return 409. No dispatch or automatic refund | Mocked fetch and signed verify | PASS | Validation and current attempt hold |
| Provider callback incomplete | No settlement without consistent amount, currency, IDs and capture facts | Initially inconsistent success response. Seven bad variants now return 400 before dispatch, corrected delivery settles once. Changed reference on paid replay gets 409 | Signed webhook and DB | PASS | Capture validation and sanitized logging |
| Webhook delivery | Invalid signature denied, replay safe | Bad signature rejected before persistence, same event processed once, in-flight event retriable, stale event can resume | Webhook inbox tests | PASS | Reduced identifying logs |
| Lost confirmation | Owner can recheck without paying twice | Only owner recovered once. Expired attempts awaited reconciliation. Dispatch failure did not undo capture | Recovery and staged order tests | PASS | Receipt and held state |
| Booking receipt | Do not conflate completion and payment | Completed service still showed the actual advance. Multiple stages showed separate choice. Scoped selection returned ₹177. Cross-user 404, malformed ID 400, no-store header present | Owner API | PASS | New endpoint |
| Network drops after response headers | End the wait and release the client | Stalled stream timed out, split UTF-8 survived, invalid bytes rejected. HTML retry issued two scoped GETs, closed both clients and showed no diagnostic text | Stream and mock HTTP | PASS | Shared 25 s body deadline and safe errors |
| Tap twice or leave | At most one new checkout and no stale UI updates | Two taps made one create request. Already-paid response did not open SDK. Back returned to bookings. Disposed receipt ignored delayed data | Flutter navigation, HTTP and channel fakes | PASS | Guarded requests |
| Screen states and motion | Never prompt a held payment to pay twice | Narrow 320×700 at 1.4× text with reduced motion, 1024×800 tablet, wrong ID, unknown status, refund, multiple payments and review message passed | Widget tests | PASS | Live status and safe refresh |
| COD and mismatch | No premature or duplicate collection | Early request returned 409. Worker receipt returned 202, duplicate kept the same ID. Two customer confirmations settled ₹413 once. Invalid allocations rejected | JWT, accounting and DB | PASS | New joined COD test |
| Customer to worker over HTTP | Recorded cash must offset worker pay before any wallet credit | Both users logged in, worker accepted, arrived, started with OTP, uploaded two photos and finished with OTP. Cash confirmation recorded ₹413, of which ₹300 stayed with the worker and ₹113 was due to AIRway. Additional wallet pay was ₹0. Rating saved once | LiveServerTestCase, Flutter data clients, PostgreSQL assertions | PASS | New opt-in journey. Corrected an initial test expectation of ₹300 extra wallet credit. No policy change |
| Wallet and receivables | Balance only, offsets before withdrawal | Partial reservations, failed attempt, timeout, recovered payment, prior COD dues and remaining available amounts exercised | Wallet and staged API tests | PASS | Existing |
| Previous day cancellation | Preserve current terms and identify disagreement | 21:59, 22:00, 22:01 and 23:59 IST all gave 0% retention. No switch at 22:00 | Direct policy boundary test | PASS for current policy | New regression, release decision open |
| Same day before arrival | Keep captured advance only under current terms | 00:00 and one hour before 14:00 gave 100% retention of advance. Morning cancellation of evening job tested. Withdrawn assignment disappears from active work | Policy function, worker and order tests | PASS | New boundary coverage |
| Arrival and partial cancellation | One ₹70 arrival credit per qualifying visit | Arrived-at-door case credited once, removing one line retained other work, final cancellation controlled credit | Worker tests | PASS | Existing |
| Exceptions | No charge for applicable no-match waiver, no ordinary cancellation after completion | Limited availability waiver, unfulfilled refund, cancellation after scheduled start and completed state exercised | Booking, dispatch and refund tests | PASS | Existing |
| Partial refunds | Stay within original payment sources | Admin partial and extra-work limits, remaining cancellation amount, linked dispute and repeated request tests passed | Admin service and DB | PASS | Existing |
| Uncertain or delayed refund | No duplicate credit or fabricated bank receipt | Uncertain result did not auto-retry, wallet credit preserved, failed component held, processed and customer-received states distinct | Mock gateway and finance journals | PASS | Existing |
| Reconciliation | Report differences without moving money | Matched capture and refund succeeded. Duplicate, absent, wrong amount, parent, state, extra record, invalid extra-work link and broken allocation flagged. Payment and refund unchanged | Command tests | PASS | New command |
| Partial worker withdrawals | ₹500 available gate, allow partial and full, protect reservations | Multiple partial requests then full, stale amount, locked repeat, rejection and refund holds, weekly settlement and separate rewards passed | Worker service, journal and widget tests | PASS | Existing |
| External payment and bank outcomes | Confirm exact statement, callback delivery, reversals and settlement | No authorized sandbox credentials, bank feed or independent statement connected | Provider rehearsal | BLOCKED | Rehearse on staging |

### Operator instructions

From the backend directory run `python manage.py reconcile_order --order <local-id>` for a local review. Add `--gateway-csv <private-file>` for one order's independent capture and refund export. The normalized UTF-8 header must be `kind,reference,parent,amount_paise,currency,status`. Use one row per successful capture or processed refund. A capture references its provider order as parent. A refund references the capture. Amounts are integer paise. Match the order's currency. Keep the export outside the repository. No customer names or credentials are required.

A nonzero exit requires manual investigation. Check payment attempts, pending refunds, references and original statements before any intervention. The command does not fetch the provider, retry a debit, release a hold, overwrite a record or settle a worker. An empty or incomplete statement cannot certify gateway completeness. Previous attempts and ambiguous reversals need their own review. Payment queue entries are triage links. Escalate unresolved conflicts to authorized finance staff.

For pilot data run `python manage.py audit_play_launch --latitude <public-test-latitude> --longitude <public-test-longitude> --city Rawatbhata` per representative public pin in a configured database. This audits coverage and pricing configuration for covered services. It cannot verify every future service, guarantee a particular worker's eligibility or repair historical orders. With missing visit pay, a mixed group intentionally avoids displaying an incomplete total. No price was inferred.

## Security and reliability review

- **Identity and roles.** Tested account ownership, session invalidation, role changes, private evidence, financial staff permissions and login form CSRF fields on fixtures. Payment viewers now need the corresponding model permissions. Review staff assignments before rollout. Refund creation still needs its dedicated permission. Confirm actual staff scope in staging.
- **Credentials.** A pattern review of selected tracked source and configuration text found the obsolete Django secret, CI test configuration and Firebase client configuration. Removed the literal from the backup and disabled its debug flag. The old value remains in Git history. Rotate if used, review history and restrict client credentials to the intended signed applications. No server credential was printed in this report. This check does not establish the absence of secrets in every binary, past revision, local file or build.
- **Production configuration.** Existing HTTPS, secure cookie and optional trusted-proxy settings were inspected. A production-shaped run with debug enabled stopped at startup. A settings regression covers demo switches, test provider IDs and private upload separation. Missing integration credentials are caught by the deployment gate. Enforce it in the release process. No automatic switch to live mode was made.
- **Privacy.** The new endpoint filters by owner and payment scope. Signatures and raw responses stay out of the receipt and payment detail. Provider identifiers were removed from selected log messages. Remaining third-party exception logging, private object storage, media backups, proxy headers, cross-origin policy, real shared rate limits and retention need an environment review. A full independent security assessment is still required.
- **Operations.** Provider operations still exist inside some payment transactions. The callback fetch now has a bounded timeout. Lock duration during provider outages, queue delivery after process restart, sustained parallel load, retry alerting and reconciliation ownership require staging evidence. No assurance of zero orphan records in a database that was never connected.

### Performance sample

Authenticated local Django test client, synthetic grouped inspection offers for distinct customers, PostgreSQL and query capture enabled. Each size ran six times. Times are the median of five warm runs. SQL counts are the measured request counts. Both sets asserted correct count, acceptability and ₹111.75 payout. This is a small repeatable comparison on one host.

| Offer page | SQL before | SQL after | Median before | Median after |
|---|---:|---:|---:|---:|
| One request | 17 | 9 | 27.82 ms | 21.58 ms |
| Ten requests | 89 | 9 | 101.32 ms | 26.13 ms |

The new ten-offer test guards the request budget. Batching keeps the three most recent public reviews per customer. The worker app no longer needs to download history automatically to access later pages. No real-world frame rate, startup, memory, network latency, GPS accuracy or battery claim follows from these numbers.

## Release checklist and verification still required

| Check | Expected evidence | Current evidence | Verification method | Status | Required next action |
|---|---|---|---|---|---|
| Host and TLS | Approved DNS names, HTTPS, secure sessions | E002, HSTS W005 and W021 | Deployment check | FAIL | Set hosts and proxy trust. Confirm TLS on every applicable domain before deciding on HSTS subdomains and preload |
| Gateway | Valid isolated provider settings and signed delivery | E005, offline mocks only | Deployment check | FAIL | Stage with test credentials and reconcile exports. Configure live credentials only after approval |
| Push and location | Registered provider, real delivery and lookup | E006 and E007 | Deployment check | FAIL | Configure private Firebase account and geocoding. Test denied, unavailable, approximate and changed GPS, address entry and background push |
| Privacy | Approved operator, support, retention and deletion terms | E008 | Deployment check | FAIL | Complete operator review and verify public pages |
| Bank | Verified beneficiary before manual admin payout | E009, live verification unavailable | Deployment check | FAIL | Connect a vetted verification service. Exercise rejected, uncertain, duplicate and corrected manual settlements in staging |
| Cache and jobs | Shared throttle cache separate from job broker and results | E010 | Deployment check | FAIL | Configure Redis separately, verify queue workers, schedules, alerts and restart behavior |
| Android release | Signed AAB, correct HTTPS origin, real supported devices | Gradle guards inspected. SDK and signing material unavailable | Build and hardware | BLOCKED | Build with approved signing key and API origin. Test release installation and upgrades on mid-range and minimum-version devices |
| Mobile continuity | One session across interruption, app restart and device switch | Widget and API subsets passed. No physical device | Two-device acceptance | BLOCKED | Exercise login, logout, expiry, SMS and Google, deep links, camera, permissions, haptics, navigation, double-back, interrupted gateway and recovery |
| Complete marketplace | Customer, worker and admin see the same live visit, amount and messages | API and widget proof only | Staging and browser | BLOCKED | Repeat online, cash, rejection, cancellation, reschedule, complaint and review journeys. Check photo and ID review, admin edits, analytics, inbox and OS delivery |
| Private data and scale | Restore media and data, monitor failures and capacity, review permissions | Synthetic DB restore and local timing only | Private staging rehearsal | BLOCKED | Rehearse encrypted restore, rollback and monitoring. Measure slow requests, worker polling, large histories, image loading, startup, memory and dropped frames |
| Release quality | Resolve high-severity risks and pass agreed gates | Analyzer info and schema warnings remain | Static checks and release review | FAIL | Resolve or explicitly triage outstanding diagnostics. Re-run migrations, full tests, release checks, pilot audits and builds against the release candidate |

Review the original pricing, settlement and cancellation decisions with the product owner before customer communications. Do not release based only on a green automated test run. Keep test and live providers separate. Pricing, approval of final terms, production data, credentials and launch authorization remain with AIRway.

## How to repeat the checks

For the separate HTTP journey, resolve the app dependencies, make Flutter available on PATH and run `python manage.py test apps.payments.qa_flutter_http --settings=config.test_settings --no-input` in backend with `AIRWAY_TEST_POSTGRES=1` and an isolated database. Django starts a local test server, seeds the order and mocked advance, and invokes `app/test/support/marketplace_http.dart`. Flutter uses its actual login, booking, payment, worker and rating HTTP clients. The test covers two authenticated roles on the host. It does not run installed Android apps or a real payment SDK. Run `python -m unittest -v test_check_play_bundle` from app/tool for the three metadata tests.

Use an isolated environment with the project's dependencies. In backend, point the test settings to a disposable PostgreSQL database, set `AIRWAY_TEST_POSTGRES=1` and run `python manage.py test --settings=config.test_settings --no-input --verbosity=2`. The recorded isolated runs used a wrapper of those settings with a faster test password hasher. Repeat on SQLite with the flag set to 0. Run `python manage.py check`, `python manage.py makemigrations --check --dry-run` and `python manage.py check --deploy` with the respective intended settings. In app, restore locked dependencies, then run `flutter test --no-pub --reporter expanded --concurrency=1` and `flutter analyze --no-pub`. Run the release build on an Android build host using the project's signing and HTTPS configuration.

## Changed files

45 total files, 3076 inserted lines and 574 deleted lines relative to fdd030bd. Includes tests, the full CSV and this report.

| Path | Added | Removed |
|---|---:|---:|
| `app/lib/core/network/auth_api.dart` | 7 | 6 |
| `app/lib/core/network/response_body.dart` | 16 | 0 |
| `app/lib/features/account/data/account_api.dart` | 2 | 1 |
| `app/lib/features/booking/data/booking_api.dart` | 5 | 4 |
| `app/lib/features/booking/presentation/booking_confirmation_screen.dart` | 44 | 52 |
| `app/lib/features/catalog/data/catalog_api.dart` | 2 | 1 |
| `app/lib/features/location/data/location_api.dart` | 2 | 1 |
| `app/lib/features/notification/data/notification_api.dart` | 2 | 1 |
| `app/lib/features/notification/presentation/notification_list_screen.dart` | 3 | 1 |
| `app/lib/features/payment/data/payment_api.dart` | 21 | 14 |
| `app/lib/features/payment/presentation/payment_result_screen.dart` | 294 | 365 |
| `app/lib/features/ratings/data/rating_api.dart` | 2 | 1 |
| `app/lib/features/wallet/data/wallet_api.dart` | 2 | 1 |
| `app/lib/features/worker/data/worker_api.dart` | 11 | 4 |
| `app/lib/features/worker/data/worker_app_api.dart` | 2 | 1 |
| `app/lib/features/worker/presentation/job_offers_screen.dart` | 61 | 23 |
| `app/lib/features/worker/presentation/offer_highlights.dart` | 1 | 1 |
| `app/lib/features/worker/presentation/worker_dashboard_screen.dart` | 2 | 2 |
| `app/test/payment_recovery_test.dart` | 352 | 0 |
| `app/test/support/marketplace_http.dart` | 106 | 0 |
| `app/test/worker_job_alert_test.dart` | 57 | 1 |
| `backend/apps/bookings/serializers.py` | 27 | 18 |
| `backend/apps/catalog/management/commands/audit_play_launch.py` | 8 | 4 |
| `backend/apps/catalog/test_play_launch.py` | 12 | 0 |
| `backend/apps/core/templatetags/airway_console.py` | 13 | 0 |
| `backend/apps/core/test_admin_workspace.py` | 15 | 0 |
| `backend/apps/core/test_release_guard.py` | 20 | 0 |
| `backend/apps/payments/admin.py` | 11 | 12 |
| `backend/apps/payments/management/__init__.py` | 1 | 0 |
| `backend/apps/payments/management/commands/__init__.py` | 1 | 0 |
| `backend/apps/payments/management/commands/reconcile_order.py` | 154 | 0 |
| `backend/apps/payments/qa_flutter_http.py` | 72 | 0 |
| `backend/apps/payments/recovery.py` | 92 | 0 |
| `backend/apps/payments/test_release_journey.py` | 344 | 0 |
| `backend/apps/payments/urls.py` | 2 | 1 |
| `backend/apps/payments/verify_view.py` | 62 | 32 |
| `backend/apps/ratings/public.py` | 25 | 16 |
| `backend/apps/workers/views.py` | 2 | 3 |
| `backend/config/release_guard.py` | 19 | 0 |
| `backend/config/settings.py` | 12 | 3 |
| `backend/config/settings.py.backup` | 4 | 2 |
| `backend/templates/admin/index.html` | 6 | 3 |
| `docs/qa/BASELINE.md` | 26 | 0 |
| `docs/qa/TEST_RESULTS.csv` | 957 | 0 |
| `docs/qa/READINESS.md` | 197 | 0 |
