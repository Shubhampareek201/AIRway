# AIRway · Android release review

**Decision on 30 December 2026 — hold public rollout.** Prepare a signed test release against isolated staging first. Release testing must use dedicated accounts, separate data and sandbox payments. No credentials, phone numbers, private documents, keystores or service account files belong in Git, screenshots or support messages.

## What the source and tests cover

| Area | Current evidence | Still required before public use |
| --- | --- | --- |
| Entry and identity | Startup retry, phone registration and reset, Google login, password sessions and profile changes | Firebase phone, Google sign-in and sign-out on a Play-installed build. Recheck on a shared phone. |
| Customer | Address selection, coverage, catalogue, schedules, cart, checkout, order statements, cancellations, refunds, credits and referrals | Confirm service list, production prices, tax treatment, cancellation policy, service photographs and contact details. Reconcile actual gateway totals. |
| Dispatch | Approved skill, registered pin, 40 km range, schedule and conflict checks. Offline alerts and online acceptance are separate. | Rawatbhata boundary and disabled cities. Check 39.99 km, 40 km and 40.01 km, leave, reject, four offers 30 minutes apart, expiry, reassignment and customer messaging. |
| Work | Customer and worker views, arrival and completion OTP, optional live tracking, estimates, extras and disputed work | Use two physical phones. Confirm wrong, expired and reused OTP handling. Verify lock, resume, denied permission, stop, leaving the job, cancellation and no-show review. |
| Money | 30% online advance, balance by completed appointment, wallet only on eligible final balances, cash acknowledgement, worker ledger, rewards and withdrawal controls | Test duplicate callbacks, lost connectivity, part cancellation, original-source refunds, cash offset, payout holds and daily reconciliation. Keep inspections on their separate approved-estimate path. |
| Worker payouts | Beneficiary lookup currently supports synthetic data only. Release hides the sample editor. Deployment check airway.E009 remains open. | Choose and integrate a live provider, verify ownership and holder name, confirm changes, prevent duplicate transfers and reconcile payout failures. Never flip the capability flag by itself. |
| Operations | Django admin and control panel, support tickets, notification channels and scheduled tasks | Check staff roles, support staffing, access logs, private media permissions, notification delivery, task retries, database restore and incident response. |
| iOS | Flutter sources are shared. Firebase configuration in this checkout is Android-only. | Supply Apple and Firebase configuration, signing, notification credentials, privacy notices and device tests separately. |

This is a review of implementation and automated coverage. Device and provider results are still outstanding.

## Local update

1. Inspect git status first. Keep local changes to auth_api.dart and bookings/tests.py safe before pulling. The mobile and server authentication changes must ship together.
2. Apply the accounts migration with python manage.py migrate. Run python manage.py check and python manage.py makemigrations --check --dry-run from backend.
3. Restart the Django and Celery processes and reinstall or rebuild the Flutter app. Existing sessions issued without password-change checks can require a fresh login.
4. For an Android USB debug build use app/tool/Run-LocalAndroid.ps1. Release builds intentionally reject USB and LAN URLs.

## Backend deployment

Use a standalone PostgreSQL database and separate Redis databases for broker, results and shared API throttling. Do not copy demo data to production. Use a production WSGI or ASGI server and HTTPS. Serve collected static assets separately. Keep private worker and booking documents behind permission checks. Configure storage, restricted logs, backups, restore drills, monitoring and alerts. The mobile client must never store private provider credentials.

| Settings | Action |
| --- | --- |
| AIRWAY_ENV, DJANGO_DEBUG, DJANGO_SECRET_KEY, DJANGO_ALLOWED_HOSTS | Use production, False, a unique secret and explicit public DNS hostnames. Set AIRWAY_TRUST_HTTPS_PROXY=true only behind a trusted proxy that overwrites client forwarding headers. |
| POSTGRES_DB, POSTGRES_USER, POSTGRES_PASSWORD, DB_HOST, DB_PORT | Use the production database and a restricted account. Check server encryption and network access. |
| CELERY_BROKER_URL, CELERY_RESULT_BACKEND, AIRWAY_CACHE_URL | Configure distinct Redis endpoints or databases. Start Celery workers and a single beat scheduler. Verify periodic tasks in Django admin and observe a full dispatch, expiry and refund cycle. |
| FIREBASE_CREDENTIALS_PATH | Supply a protected service account file. Verify project alignment, token verification, push and SMS delivery. Remove test numbers from the production Firebase project. |
| GEOAPIFY_API_KEY, MAPBOX_ACCESS_TOKEN | Configure lookup, review quota and map tile licensing. Mapbox road routes are optional. |
| RAZORPAY_KEY_ID, RAZORPAY_KEY_SECRET, RAZORPAY_WEBHOOK_SECRET | Use sandbox only in staging. Verify webhook signatures, retries, failed captures, refunds and accounting before enabling live credentials. Keep ORDER_ADVANCE_PERCENTAGE at 30. |
| AIRWAY_DEMO_BANKS | Set False outside local tests. Beneficiary verification still requires implementation. |
| AIRWAY_SUPPORT_EMAIL, AIRWAY_OPERATOR, AIRWAY_OPERATOR_ADDRESS, AIRWAY_RETENTION_NOTICE | Supply monitored contact, actual business details and approved retention periods by record type. Review external account requests, identity verification, provider deletion, backup retention and legal exceptions. |
| AIRWAY_POLICY_APPROVED | Set true only after reviewing in-app and public notices, retention, support and deletion procedures. Change the consent version when notices change. |

After migrations, run **python manage.py audit_play_launch --latitude LAT --longitude LON** with a public test pin in each intended Rawatbhata neighbourhood. The read-only check reports overlapping areas at that point, out-of-city areas, missing finance accounts, demo payout records and incomplete pricing or payout data for covered packages. It does not measure worker availability for a specific time. Run **python manage.py audit_launch_catalogue** and **python manage.py audit_launch_catalogue_images** for catalogue review.

Run **python manage.py check --deploy** with the deployment settings before rollout. This is an offline configuration review. It cannot verify DNS, credentials, production approval or successful money movement. Run collectstatic, migrations and health checks in staging first. Review /privacy/ and /delete-account/ signed out on mobile. Ensure the support mailbox can process a deletion request without reinstalling the app. Review retained records and complete external provider deletion separately.

## Android signing and bundle

1. Confirm the permanent package com.airwayservices.airway and the version code in Play Console. Create an upload key outside source control. Back it up securely. Put storeFile, storePassword, keyAlias and keyPassword in the ignored app/android/key.properties. Resolve storeFile relative to app/android/app or use an absolute path with forward slashes on Windows.
2. Configure Google and phone authentication. Register the appropriate SHA-1 and SHA-256 certificates, including the Play app signing certificate for delivered builds. Download the Android configuration to app/android/app/google-services.json and confirm app/lib/firebase_options.dart points to the same app.
3. Use a clean checkout, JDK with jarsigner, Flutter matching pubspec.yaml, Android SDK 36 or later, Python and an official bundletool JAR. From app, set AIRWAY_API_ORIGIN to the public HTTPS origin without a trailing slash, PLAY_BUILD_NUMBER to a new integer and BUNDLETOOL_JAR to its file path. Then run these PowerShell commands one at a time. Stop on any failure.

~~~powershell
flutter pub get
flutter analyze --no-fatal-infos
flutter test
python -B tool/test_check_play_bundle.py
python -B tool/check_play_bundle.py
flutter build appbundle --release --build-number=$env:PLAY_BUILD_NUMBER --dart-define=AIRWAY_API_BASE_URL=$env:AIRWAY_API_ORIGIN
python -B tool/check_play_bundle.py --bundle build/app/outputs/bundle/release/app-release.aab --bundletool $env:BUNDLETOOL_JAR --min-code $env:PLAY_BUILD_NUMBER
~~~

4. Verify that the actual upload certificate matches Play Console. Inspect generated split APKs, ZIP alignment and native dependencies. Install through Play internal testing on a 16 KB device or emulator and a regular device. Test Android 24 and a recent Android release. Check startup, small-screen English and Hindi layouts, accessibility, maps, permissions, Google login, background notifications, camera and image selection, and payment redirects.
5. Confirm no sensitive content on the lock screen. Review the location foreground service declaration in Play Console. Record a demonstration of the worker starting optional sharing, seeing the ongoing notification and stopping the session. Confirm that collection ends on job completion or exit.

## Play Console handoff

- Verify the developer account, production access and any required closed testing. New personal accounts created after 13 November 2023 need at least 12 opted-in testers continuously for 14 days before applying for production access.
- Supply accurate store details, support contacts, logo, feature graphic, original screenshots, target audience, content rating, ads, financial features, Data safety and all applicable declarations. Reconcile each third-party SDK with its actual data use. Use public URLs for privacy and deletion.
- Provide working review access for customer and worker flows, valid service addresses and steps that work outside Rawatbhata. Use dedicated review accounts and route review data safely. Do not give admin credentials or introduce a universal OTP.
- Review the pre-launch report and crash logs. Use a staged rollout only after all blocking checks pass and the owner approves. Monitor crash rate, login success, assignment delays, payment mismatches, refunds and cash dues. Halt rollout on a material regression and retain the previous working backend path for recovery.

## Official references

[Target SDK](https://support.google.com/googleplay/android-developer/answer/11926878) · [16 KB support](https://developer.android.com/guide/practices/page-sizes) · [Bundletool](https://developer.android.com/tools/bundletool) · [Testing access](https://support.google.com/googleplay/android-developer/answer/14151465) · [User data](https://support.google.com/googleplay/android-developer/answer/10144311) · [Account deletion](https://support.google.com/googleplay/android-developer/answer/13327111) · [Foreground services](https://support.google.com/googleplay/android-developer/answer/13392821) · [Django deployment](https://docs.djangoproject.com/en/6.0/howto/deployment/checklist/)
