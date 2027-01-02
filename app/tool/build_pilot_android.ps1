# Build only. Uses the installed Flutter SDK and the owner's Firebase Android config.
$ErrorActionPreference = 'Stop'
Push-Location (Join-Path $PSScriptRoot '..')
try {
    if (!(Test-Path 'android/app/google-services.json')) {
        throw 'Download the Android google-services.json for AIRway from the Firebase console into app/android/app first.'
    }
    flutter pub get
    if ($LASTEXITCODE -ne 0) { throw 'Flutter dependency setup failed.' }
    flutter build apk --debug --no-pub --dart-define=AIRWAY_CLOUD_TEST=true --dart-define=AIRWAY_API_BASE_URL=https://airway-pilot-vnnh.onrender.com
    if ($LASTEXITCODE -ne 0) { throw 'APK build failed.' }
    Write-Host 'Install app/build/app/outputs/flutter-apk/app-debug.apk on your test device.'
} finally {
    Pop-Location
}
