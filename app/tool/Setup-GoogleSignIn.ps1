# From the AIRway root (Windows PowerShell):
#   .\app\tool\Setup-GoogleSignIn.ps1          # Inspect the local debug build
#   .\app\tool\Setup-GoogleSignIn.ps1 -Apply   # Register SHA-1 and refresh Android config
[CmdletBinding()]
param([switch]$Apply)

$ErrorActionPreference = 'Stop'
$app = Split-Path -Parent $PSScriptRoot
$android = Join-Path $app 'android'
$target = Join-Path $android 'app\google-services.json'
$settings = Get-Content -LiteralPath (Join-Path $app 'firebase.json') -Raw | ConvertFrom-Json
$project = $settings.flutter.platforms.android.default
$projectId = $project.projectId
$appId = $project.appId
$gradle = Get-Content -LiteralPath (Join-Path $android 'app\build.gradle.kts') -Raw
$package = [regex]::Match($gradle, '(?m)^\s*applicationId\s*=\s*"([^"]+)"').Groups[1].Value

# Only operate on the Android app registered for this checkout.
if ($projectId -ne 'airway-acdaf' -or $appId -ne '1:480345435150:android:bc15e5a95cef4a3e85a05f' -or
    $package -cne 'com.airwayservices.airway') {
    throw 'Unexpected Firebase project, app ID or Android package. Review the project configuration.'
}
$settingsUrl = "https://console.firebase.google.com/project/$projectId/settings/general"
$authUrl = "https://console.firebase.google.com/project/$projectId/authentication/providers"

function Get-AirwayDebugFingerprint {
    $wrapper = Join-Path $android 'gradlew.bat'
    if (!(Test-Path -LiteralPath $wrapper)) {
        throw 'Gradle wrapper missing. Use the Windows checkout that built the installed debug app.'
    }
    # Gradle knows the actual signing key even when ANDROID_USER_HOME is customized.
    $oldJava = $env:JAVA_HOME
    $studio = Join-Path $env:ProgramFiles 'Android\Android Studio\jbr'
    try {
        if (!$oldJava -and (Test-Path -LiteralPath (Join-Path $studio 'bin\java.exe'))) {
            $env:JAVA_HOME = $studio
        }
        $report = & $wrapper -p $android --console=plain -q :app:signingReport
        if ($LASTEXITCODE -ne 0) { throw 'Could not read the Gradle signing report.' }
    } finally {
        $env:JAVA_HOME = $oldJava
    }
    $debugVariant = $false
    foreach ($line in $report) {
        if ($line -match '^\s*Variant:\s*(\S+)') { $debugVariant = $Matches[1] -eq 'debug' }
        if ($debugVariant -and $line -match '^\s*SHA1:\s*((?:[0-9A-F]{2}:){19}[0-9A-F]{2})\s*$') {
            return $Matches[1].ToUpperInvariant()
        }
    }
    throw 'No SHA-1 found for the app debug variant. Check the signing report on the original build PC.'
}

function Get-AirwayOAuthStatus([string]$Path) {
    $config = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    $clients = @($config.client | Where-Object {
        $_.client_info.android_client_info.package_name -ceq $package -and
        $_.client_info.mobilesdk_app_id -eq $appId
    })
    if ($config.project_info.project_id -ne $projectId -or $clients.Count -ne 1) {
        throw "The JSON does not match $projectId and $package. Download the correct Android file from $settingsUrl"
    }
    $oauth = $clients[0].oauth_client
    $androidClients = @($oauth | Where-Object {
        $_.client_type -eq 1 -and $_.android_info.package_name -ceq $package -and
        ($_.android_info.certificate_hash -replace ':', '') -eq $hex
    })
    $webClients = @($oauth | Where-Object { $_.client_type -eq 3 -and $_.client_id })
    [pscustomobject]@{ AndroidMatch = $androidClients.Count -gt 0; WebClient = $webClients.Count -gt 0 }
}

$sha1 = Get-AirwayDebugFingerprint
$hex = $sha1.Replace(':', '')
Write-Host "Project: $projectId    Package: $package"
Write-Host "Debug SHA-1: $sha1"
if (Test-Path -LiteralPath (Join-Path $android 'app\src\debug\google-services.json')) {
    throw 'A debug-specific google-services.json overrides the app file. Review that override first.'
}
if (Test-Path -LiteralPath $target) {
    $local = Get-AirwayOAuthStatus $target
    Write-Host "Local Android OAuth client matches this SHA-1: $($local.AndroidMatch)"
    Write-Host "Local Web OAuth client present: $($local.WebClient)"
} else {
    Write-Warning 'Local google-services.json is missing.'
}
Write-Host "Android fingerprints: $settingsUrl"
Write-Host "Google sign-in provider: $authUrl"
if (!$Apply) { return }

$cli = Get-Command firebase.cmd, firebase.exe -CommandType Application -ErrorAction SilentlyContinue |
    Select-Object -First 1
if (!$cli) {
    throw 'Firebase CLI unavailable. Add the SHA-1 in Firebase console, enable Google sign-in and download google-services.json to android\app.'
}
$firebase = $cli.Source
$common = @('--project', $projectId, '--non-interactive')
$list = & $firebase apps:android:sha:list $appId @common --json
if ($LASTEXITCODE -ne 0) { throw 'Cannot read Firebase fingerprints. Check firebase login and project access.' }
$reply = ($list -join [Environment]::NewLine) | ConvertFrom-Json
if ($reply.status -ne 'success' -or $reply.result -isnot [array]) {
    throw 'Could not confirm the registered fingerprints.'
}
$registered = @($reply.result | ForEach-Object { $_.shaHash -replace ':', '' })
if ($registered -notcontains $hex) {
    & $firebase apps:android:sha:create $appId $sha1 @common
    if ($LASTEXITCODE -ne 0) { throw 'Firebase did not register this SHA-1. Check the message above.' }
    Write-Host 'Registered the debug SHA-1.'
} else {
    Write-Host 'This debug SHA-1 is already registered.'
}

$temp = Join-Path ([IO.Path]::GetTempPath()) ("airway-" + [guid]::NewGuid() + ".json")
try {
    & $firebase apps:sdkconfig ANDROID $appId @common --out $temp | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not download Android configuration.' }
    $fresh = Get-AirwayOAuthStatus $temp
    if (!$fresh.WebClient -or !$fresh.AndroidMatch) {
        throw "OAuth clients are not ready yet. Enable Google at $authUrl and check the fingerprint at $settingsUrl before retrying. Local file unchanged."
    }
    if (Test-Path -LiteralPath $target) {
        if ((Get-FileHash -LiteralPath $target).Hash -eq (Get-FileHash -LiteralPath $temp).Hash) {
            Write-Host 'Local configuration is current. Check the Google provider and any AIRWAY_GOOGLE_WEB_CLIENT_ID override.'
            return
        }
        $backup = "$target.$([guid]::NewGuid()).backup"
        Copy-Item -LiteralPath $target -Destination $backup
        Write-Host "Previous configuration saved at $backup"
    }
    Copy-Item -LiteralPath $temp -Destination $target -Force
    Write-Host 'Updated Android configuration. Rebuild the app before the next login attempt.'
} finally {
    if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force }
}
