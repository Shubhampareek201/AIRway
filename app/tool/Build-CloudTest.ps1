# Build the test APK on the PC registered for Firebase Android sign-in.
[CmdletBinding()]
param(
    [ValidatePattern('^https://[a-z0-9-]+\.onrender\.com$')]
    [string]$Server = 'https://airway-pilot-vnnh.onrender.com'
)
$ErrorActionPreference = 'Stop'
$app = Split-Path -Parent $PSScriptRoot
Push-Location $app
try {
    $configPath = Join-Path $app 'android\app\google-services.json'
    if (!(Test-Path -LiteralPath $configPath -PathType Leaf)) {
        throw 'Download google-services.json for the AIRway Android app from Firebase and put it in app\android\app.'
    }
    $firebase = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $clients = @($firebase.client | Where-Object {
        $_.client_info.android_client_info.package_name -ceq 'com.airwayservices.airway'
    })
    if ($firebase.project_info.project_id -ne 'airway-acdaf' -or $clients.Count -ne 1) {
        throw 'Wrong Firebase project or Android application. Check google-services.json.'
    }
    Write-Host 'Checking AIRway. The test server may take a minute to wake up.'
    $ready = $false
    for ($attempt = 0; $attempt -lt 5; $attempt++) {
        try {
            $health = Invoke-RestMethod -Uri "$Server/healthz/" -TimeoutSec 25 -MaximumRedirection 0
            if ($health.service -ceq 'airway-pilot' -and $health.ready -eq $true) {
                $ready = $true
                break
            }
        } catch {
            Write-Verbose 'The server did not respond yet.'
        }
        Start-Sleep -Seconds 3
    }
    if (!$ready) { throw 'AIRway test API is not ready. Check Render before building.' }
    flutter build apk --profile "--dart-define=AIRWAY_API_BASE_URL=$Server" '--dart-define=AIRWAY_CLOUD_TEST=true'
    if ($LASTEXITCODE -ne 0) { throw 'Flutter could not build the test app.' }
    $output = Join-Path $app 'build\app\outputs\flutter-apk'
    $file = Join-Path $output 'AIRway-Cloud-Test.apk'
    Copy-Item -LiteralPath (Join-Path $output 'app-profile.apk') -Destination $file -Force
    Write-Host "Test APK ready at $file"
    Write-Host 'Use internet on the phone. No USB connection or local Django process is required.'
    Invoke-Item -LiteralPath $output
} finally {
    Pop-Location
}
