# Windows PowerShell, from the AIRway root, with Django running on port 8000:
#   .\app\tool\Run-LocalAndroid.ps1
#   .\app\tool\Run-LocalAndroid.ps1 -DeviceId <serial>
# Run again after reconnecting the phone. No LAN IP, firewall or database change needed.
[CmdletBinding()]
param(
    [string]$DeviceId
)

$ErrorActionPreference = 'Stop'
$app = Split-Path -Parent $PSScriptRoot
$api = 'http://127.0.0.1:8000'

function Find-AirwayAdb {
    $command = Get-Command adb.exe -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($command) { return $command.Source }

    $properties = Join-Path $app 'android\local.properties'
    $projectSdk = $null
    if (Test-Path -LiteralPath $properties) {
        $line = Get-Content -LiteralPath $properties |
            Where-Object { $_ -match '^sdk\.dir=' } | Select-Object -First 1
        if ($line) {
            $projectSdk = $line.Substring(8).Trim().Replace('\\', '\').Replace('\:', ':')
        }
    }
    $defaultSdk = Join-Path $env:LOCALAPPDATA 'Android\Sdk'
    foreach ($root in @($projectSdk, $env:ANDROID_HOME, $env:ANDROID_SDK_ROOT, $defaultSdk)) {
        if (!$root) { continue }
        $path = Join-Path $root 'platform-tools\adb.exe'
        if (Test-Path -LiteralPath $path -PathType Leaf) { return $path }
    }
    throw 'adb.exe not found. Install Android SDK Platform-Tools or set ANDROID_HOME.'
}

# A request without credentials normally returns 401. This checks the HTTP
# listener and host configuration, not the signed-in session or the database.
try {
    $response = Invoke-WebRequest -UseBasicParsing -Uri "$api/api/v1/auth/me/" -TimeoutSec 6 -MaximumRedirection 0
    $status = [int]$response.StatusCode
} catch {
    if (!$_.Exception.Response) {
        throw "Cannot reach Django at $api. Keep manage.py runserver 0.0.0.0:8000 running in another terminal."
    }
    $status = [int]$_.Exception.Response.StatusCode
}
if ($status -eq 400) {
    throw 'Django returned HTTP 400. Check DJANGO_ALLOWED_HOSTS includes 127.0.0.1 and restart Django.'
}
if ($status -notin @(200, 401, 403)) {
    throw "Django returned HTTP $status. Check the backend terminal before starting Flutter."
}
Write-Host "Django responded on $api (HTTP $status, no login supplied)."

$adb = Find-AirwayAdb
$rows = & $adb devices
if ($LASTEXITCODE -ne 0) { throw 'Could not list devices with adb.' }
$online = @(
    foreach ($row in $rows) {
        if ($row -match '^(\S+)\s+device\s*$') { $Matches[1] }
    }
)
if ($DeviceId) {
    if ($online -cnotcontains $DeviceId) { throw 'Selected device is not connected or authorized. Check adb devices.' }
} elseif ($online.Count -eq 1) {
    $DeviceId = $online[0]
} elseif ($online.Count -eq 0) {
    throw 'No authorized Android device. Connect USB, enable USB debugging, unlock the phone and accept the debugging prompt.'
} else {
    throw "Multiple devices connected. Run this script with -DeviceId and one of these IDs: $($online -join ', ')"
}

# Install the mapping on the same device that Flutter targets.
& $adb -s $DeviceId reverse tcp:8000 tcp:8000
if ($LASTEXITCODE -ne 0) { throw 'USB port forwarding failed. Reconnect the phone and try again.' }
Write-Host "Android port 8000 now forwards to Django. Starting AIRway on $DeviceId."
Push-Location -LiteralPath $app
try {
    & flutter run --debug -d $DeviceId "--dart-define=AIRWAY_API_BASE_URL=$api"
    if ($LASTEXITCODE -ne 0) { throw 'Flutter stopped with an error. See the Flutter output above.' }
} finally {
    Pop-Location
}
