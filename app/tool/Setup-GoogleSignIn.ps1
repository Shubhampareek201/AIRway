# From the AIRway root (Windows PowerShell):
#   .\app\tool\Setup-GoogleSignIn.ps1          # Inspect the local debug build
#   .\app\tool\Setup-GoogleSignIn.ps1 -CheckFirebase  # Compare the download without changing anything
#   .\app\tool\Setup-GoogleSignIn.ps1 -Apply   # Register SHA-1 and refresh Android config
[CmdletBinding(DefaultParameterSetName='Check')]
param(
    [Parameter(ParameterSetName='Check')][switch]$CheckFirebase,
    [Parameter(ParameterSetName='Apply')][switch]$Apply
)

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
$clientsUrl = "https://console.cloud.google.com/auth/clients?project=$projectId"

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
        $_.client_type -eq 1 -and $_.client_id -and $_.android_info.package_name -ceq $package
    })
    $matching = @($androidClients | Where-Object {
        ($_.android_info.certificate_hash -replace ':', '') -eq $hex
    })
    $webClients = @($oauth | Where-Object { $_.client_type -eq 3 -and $_.client_id })
    [pscustomobject]@{
        AndroidClients = $androidClients.Count
        AndroidMatch = $matching.Count -gt 0
        WebClient = $webClients.Count -gt 0
    }
}

function Show-AirwayOAuthStatus([string]$Source, $Status) {
    Write-Host "$Source Android OAuth clients for this package: $($Status.AndroidClients)"
    Write-Host "$Source Android OAuth client matches this SHA-1: $($Status.AndroidMatch)"
    Write-Host "$Source Web OAuth client present: $($Status.WebClient)"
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
    Show-AirwayOAuthStatus 'Local' $local
} else {
    Write-Warning 'Local google-services.json is missing.'
}
Write-Host "Android fingerprints: $settingsUrl"
Write-Host "Google sign-in provider: $authUrl"
if (!$Apply -and !$CheckFirebase) { return }

$cli = Get-Command firebase.cmd, firebase.exe -CommandType Application -ErrorAction SilentlyContinue |
    Select-Object -First 1
if (!$cli) {
    throw 'Firebase CLI unavailable. Check the SHA-1 and Google provider in the Firebase console.'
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
if ($registered -notcontains $hex -and !$Apply) {
    Write-Warning 'This debug SHA-1 is missing in Firebase. Use -Apply to register it.'
} elseif ($registered -notcontains $hex) {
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
    Show-AirwayOAuthStatus 'Firebase' $fresh

    if (!$fresh.WebClient) {
        Write-Warning "No Web OAuth client in the download. Check Google under Sign-in method at $authUrl"
        Write-Host 'If disabled, enable Google, choose the project support email and save.'
        Write-Host "If already enabled, check for a Web application client at $clientsUrl"
    }
    if (!$fresh.AndroidMatch) {
        Write-Warning "The download contains no Android OAuth client matching $package and $sha1."
        Write-Host "Check the Android client for that exact package and SHA-1 at $clientsUrl"
    }
    if (!$Apply) {
        Write-Host 'Read-only comparison complete. Firebase and local files unchanged.'
        return
    }
    if (!$fresh.WebClient) {
        Write-Warning 'Local file unchanged. Rerun with -Apply after the Google provider is configured.'
        exit 1
    }
    # Google Services generates default_web_client_id from the Web client.
    # The Android package and SHA-1 are verified remotely by Google Play Services.
    if (!$fresh.AndroidMatch) {
        Write-Warning 'Web configuration is available, but Android sign-in still needs verification in Google Cloud.'
    }
    if (Test-Path -LiteralPath $target) {
        if ((Get-FileHash -LiteralPath $target).Hash -eq (Get-FileHash -LiteralPath $temp).Hash) {
            Write-Host 'Local file matches Firebase.'
            if ($fresh.AndroidMatch) {
                Write-Host 'If error 10 persists, check any AIRWAY_GOOGLE_WEB_CLIENT_ID override and the signing key of the installed APK.'
            }
            return
        }
        $backup = "$target.$([guid]::NewGuid()).backup"
        Copy-Item -LiteralPath $target -Destination $backup
        Write-Host "Previous configuration saved at $backup"
    }
    Copy-Item -LiteralPath $temp -Destination $target -Force
    Write-Host 'Updated Android configuration. A new build is needed for the change to take effect.'
} finally {
    if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force }
}
