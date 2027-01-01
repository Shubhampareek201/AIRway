# AIRway Android cloud test

The pilot uses the 30–70 branch and its own Render Postgres database. It does not import laptop records. The internet-facing endpoint is for tests only. Keep automatic deploys disabled. Do not enter real addresses, identification documents, bank details or payment information. The free filesystem is temporary, scheduled booking maintenance pauses during sleep, and the free database expires after 30 days.

## Build on the Windows PC registered for Android sign-in

Use the same Windows account, Android signing key, local Gradle installation and Firebase Android configuration as the working USB build. From the repository root run

```powershell
.\app\tool\Build-CloudTest.ps1
```

The script checks the test API and opens the output folder containing `AIRway-Cloud-Test.apk`. Share this test APK directly with testers. They only need internet access. The local Django server can stay off. This profile build uses the same application ID as the local build. A differently signed APK cannot update an existing installation. Keep the original signing key. Do not upload the test APK to an app store.

Cloud sessions use separate storage keys. The first connection after a period of inactivity can take a minute. Only the read-only health check is retried. If a deployment is replaced, verify its new hostname in Render and rebuild using `-Server https://the-new-service.onrender.com`. Retire old test builds when the server is removed.

## Accounts

For the two test logins use the Email tab. Get each initial password privately from the service's Environment page. Never distribute the admin password.

| Login | Initial password variable |
| --- | --- |
| customer@airway.example | PILOT_CUSTOMER_PASSWORD |
| worker@airway.example | PILOT_WORKER_PASSWORD |
| pilot-admin at /admin/ | PILOT_ADMIN_PASSWORD |

The sample customer has a saved test address and one service in Rawatbhata. Put the sample worker online before accepting jobs. Restarts preserve passwords, accounts and catalogue changes.

## Verified signup

1. On the backend PC run `.\app\tool\Find-CloudFirebase.ps1` to select the existing server credential in Explorer. The script does not upload the file.
2. On the Render service's Environment page add a **Secret File** named `firebase-admin.json` containing the Firebase Admin service-account JSON for the project's Firebase configuration. A previous secret file named `FIREBASE_CREDENTIALS_PATH` is also supported. The contents must be the JSON itself, never a Windows path. Save and deploy. Never put this file in Git, chat or the app. The Android client file `google-services.json` is a different file.
3. Check Google and Phone providers in Firebase and the Android signing fingerprints (SHA-1 and SHA-256). The existing `.\app\tool\Setup-GoogleSignIn.ps1` checks the local Android OAuth configuration. Use the correct signing key for this build.
4. From another network test a new Google signup and a separate Indian phone signup with SMS verification. A new worker must still complete the approval flow. No invite code is required. Without the server file, Firebase operations fail closed. Password logins for the seeded accounts remain available.

Live Razorpay credentials are rejected. Without a test key pair no payment or advance can be completed, so new paid job offers cannot be tested. A working health check only confirms the web service and its database.
