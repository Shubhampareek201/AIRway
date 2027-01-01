# AIRway launch baseline · 1 January 2027

Inspected the clean project snapshot matching fdd030bd on feat/airway-30-70-payment-lifecycle before edits. 710 tracked files, 123 Flutter sources and 44 backend test modules. The active projects are app and backend. Root apps and lib contain parallel files outside those runtimes. No tracked environment example was found. Existing instructions live in docs/product, docs/booking and the backend settings. The Flutter README is generic. Earlier handovers are historical.

## Inventory and first verification

Numbers count executed tests by owning Django app, not the number of user journeys.

| Surface | Existing implementation | Baseline evidence and limits |
|---|---|---|
| Identity and address | Accounts, JWT, Firebase identity, profile, recovery, favourites, zones | 85 tests. Device sign-in, GPS permission and token persistence on reinstall require hardware and provider checks. |
| Selection | Catalogue, city visibility, variants, add-ons, questions, coverage | 77 tests. Local catalogue fixtures only. Prices and live availability unverified. |
| Checkout and work | Cart, schedule, dispatch, single and grouped visits, evidence, OTP, inspection, extras, disputes, cancellation and follow-up | 259 booking tests. A continuously authenticated through-payment-to-review exercise needs separate proof. |
| Worker | Application and admin decisions, service pin, capabilities, availability, offers, jobs, documents, earnings, rewards and bank review | 222 tests. Live beneficiary verification is missing. Approval and availability are separate. Repeated related queries in offer cards need measurement. |
| Payment | Advance, appointment balance, approved repair exception, gateway callbacks, COD reconciliation, recovery, refunds | 53 tests. Per-attempt recovery exists. Missing batch comparison of independent gateway records with local captures and refunds. Provider outages and long transactions need staging rehearsal. |
| Money | Wallet reservations and credits, journals, worker settlements | 53 wallet and 26 finance tests. Bank settlement not verified. |
| Communication | Inbox, push and participant ratings | 23 notification and 15 rating tests. OS delivery and terminated process behaviour unverified. |
| Administration | Django admin, Unfold, control dashboard, operator queues, private documents, policy pages | 25 core tests plus domain admin tests. No proof of production permissions or browser behaviour on each target device. |
| Mobile | 16 Flutter test files, shared theme, motion and skeletons, account and role screens | 89 tests passed. Payment result refresh routes home, booking status is used as payment status, timestamps are manufactured, and error text interpolates raw exceptions. No physical-device coverage. |

## Before changes

- PostgreSQL 16.2, Python 3.12, Django 6.0.10, isolated test settings and fast test-only password hashing. 838 tests passed in 33.721 s. Checks and migration drift passed. No user database or payment provider used.
- Flutter 3.50.4, Dart 3.14.4. All 89 tests passed. Analyze exited 1 with 253 informational findings. Debug APK, release AAB and Android debug asset bundle were blocked by the absent Android SDK. Only the Linux test host was visible.
- Production-shaped offline settings with generated secrets and no provider credentials passed ordinary Django checks. Deployment gate failed with seven AIRway errors (hosts, gateway, push, geocoding, policy, banking and cache), 173 schema warnings and two HSTS warnings. A working local build is insufficient for release.
- Preserve approved per-appointment settlement, inspection exception, and same-service-day advance retention. The supplied previous-day 22:00 cutoff and order-wide wording differ from current implementation. Measure both boundaries without changing the policy.
